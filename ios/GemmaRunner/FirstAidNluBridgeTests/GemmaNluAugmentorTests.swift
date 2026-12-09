import Testing
import Foundation
import FirstAidDomain
import FirstAidLiveCore
import GemmaRunnerCore
@testable import FirstAidNluBridge

// MARK: - Fakes

/// A `LiveNluResolver` that answers from a script and records what it was asked,
/// so the coordinator's throttling is observable without a model.
private actor ScriptedResolver: LiveNluResolver {
    private let answers: [String: LiveNluEngineResult]
    private(set) var calls: [LiveNluRequest] = []

    init(answers: [String: LiveNluEngineResult] = [:]) {
        self.answers = answers
    }

    func resolveIntent(_ request: LiveNluRequest) async -> LiveNluEngineResult {
        calls.append(request)
        return answers[request.transcript]
            ?? LiveNluEngineResult(outcome: .noMatch, reason: "no_scripted_answer")
    }

    var callCount: Int { calls.count }
    var firstTranscript: String? { calls.first?.transcript }
}

/// A clock the test moves by hand, so TTL expiry is steered rather than slept for.
private final class SteppedClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var millis: Int64

    init(_ millis: Int64) { self.millis = millis }

    func nowMs() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return millis
    }

    func nowISO8601() -> String { ISO8601Millis.string(fromEpochMs: nowMs()) }

    func advance(_ delta: Int64) {
        lock.lock()
        millis += delta
        lock.unlock()
    }
}

/// Records every settled background pass.
///
/// `noteDeterministicMiss` is fire-and-forget by design, so a test has to wait
/// for the pass rather than being handed it. The handler is installed at
/// construction — before any `noteDeterministicMiss` call — because installing
/// it afterwards would race the very `Task` it is meant to observe.
@MainActor
private final class OutcomeRecorder {
    private(set) var outcomes: [(transcript: String, outcome: GemmaNluAugmentor.ResolveOutcome)] = []

    var last: GemmaNluAugmentor.ResolveOutcome? { outcomes.last?.outcome }

    func install(on augmentor: GemmaNluAugmentor) {
        augmentor.onResolution = { [weak self] transcript, outcome in
            self?.outcomes.append((transcript, outcome))
        }
    }

    /// Poll until `target` passes have settled, or give up.
    func wait(forAtLeast target: Int, timeoutMs: Int = 3_000) async {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while outcomes.count < target, Date() < deadline {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}

/// A resolver that takes a fixed wall-clock time to answer, so a caller-owned
/// deadline can be raced against it.
///
/// Real time rather than the stepped clock on purpose: `resolveNow`'s timeout is a
/// `Task.sleep`, and the whole property under test is that it fires independently
/// of anything the model or the clock does.
private actor SlowResolver: LiveNluResolver {
    private let delayMs: Int
    private let answer: LiveNluEngineResult
    private(set) var started = 0
    private(set) var finished = 0

    init(delayMs: Int, answer: LiveNluEngineResult) {
        self.delayMs = delayMs
        self.answer = answer
    }

    func resolveIntent(_ request: LiveNluRequest) async -> LiveNluEngineResult {
        started += 1
        try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
        finished += 1
        return answer
    }

    var startCount: Int { started }
    var finishCount: Int { finished }
}

private let epochMs: Int64 = 1_767_225_600_000

private func label(_ intent: String, clarify: Bool = false) -> LiveNluEngineResult {
    LiveNluEngineResult(
        resolution: LiveNluResolution(
            intent: intent,
            confidence: clarify ? 0.0 : NluResponseGuard.nluLabelConfidence,
            needsClarification: clarify
        ),
        outcome: .accepted,
        latencyMs: 100
    )
}

@MainActor
private extension GemmaNluAugmentor {
    func cachedIntentLabel(for transcript: String, stage: AgentStage) -> String? {
        cachedCandidate(for: transcript, stage: stage)?.intent.rawValue
    }
}

@MainActor
private func makeAugmentor(
    answers: [String: LiveNluEngineResult] = [:],
    clock: SteppedClock = SteppedClock(epochMs),
    maxCallsPerMinute: Int = NluCoordinator.defaultMaxCallsPerMinute
) -> (GemmaNluAugmentor, ScriptedResolver, OutcomeRecorder) {
    let resolver = ScriptedResolver(answers: answers)
    let augmentor = GemmaNluAugmentor(
        resolver: resolver, clock: clock, maxCallsPerMinute: maxCallsPerMinute
    )
    let recorder = OutcomeRecorder()
    recorder.install(on: augmentor)
    return (augmentor, resolver, recorder)
}

// MARK: - Tests

@Suite("GemmaNluAugmentor — ack now, correct later")
struct GemmaNluAugmentorTests {

    @MainActor
    @Test("A resolved label is served as a hint on the next identical turn")
    func resolvedLabelBecomesNextTurnHint() async {
        let transcript = "我看不太清他有没有呼吸"
        let (augmentor, _, recorder) = makeAugmentor(
            answers: [transcript: label("no_normal_breathing")]
        )

        // Turn 1: nothing cached — the hot path gets no correction.
        #expect(augmentor.cachedIntentLabel(for: transcript, stage: .s3CheckBreathing) == nil)

        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 1)
        #expect(recorder.last == .resolved("no_normal_breathing"))

        // Turn 2: the same utterance now carries the model's label.
        #expect(
            augmentor.cachedIntentLabel(for: transcript, stage: .s3CheckBreathing)
                == "no_normal_breathing"
        )
    }

    @MainActor
    @Test("A clarify resolution is cached with clarify disposition")
    func clarifyIsCachedAsClarification() async {
        let transcript = "有呼吸吗"
        let (augmentor, _, recorder) = makeAugmentor(
            answers: [transcript: label("clarify_breathing", clarify: true)]
        )

        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 1)
        #expect(recorder.last == .resolved("clarify_breathing"))
        #expect(
            augmentor.cachedCandidate(for: transcript, stage: .s3CheckBreathing)?.disposition
                == .clarify
        )
    }

    @MainActor
    @Test("A hint resolved at S3 is not served outside a policied stage")
    func hintIsStageGatedOnRead() async {
        let transcript = "他没有呼吸了"
        let (augmentor, _, recorder) = makeAugmentor(
            answers: [transcript: label("no_normal_breathing")]
        )

        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 1)
        #expect(recorder.last == .resolved("no_normal_breathing"))

        // Dies if the read-side `EdgeNluPolicy.forStage` guard is removed — the
        // deliberate divergence from Android's stage-agnostic LRU.
        #expect(augmentor.cachedIntentLabel(for: transcript, stage: .s3CheckBreathing) != nil)
        #expect(augmentor.cachedIntentLabel(for: transcript, stage: .s7CprLoop) == nil)
        #expect(augmentor.cachedIntentLabel(for: transcript, stage: .s2CheckResponse) == nil)
    }

    @MainActor
    @Test("No resolve pass is started outside a policied stage")
    func missIsStageGatedOnWrite() async {
        let transcript = "他没有呼吸了"
        let (augmentor, resolver, _) = makeAugmentor(
            answers: [transcript: label("no_normal_breathing")]
        )

        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s4SuspectedArrest)
        // Give an (incorrectly) spawned task room to run before asserting absence.
        try? await Task.sleep(nanoseconds: 80_000_000)
        #expect(await resolver.callCount == 0)
    }

    @MainActor
    @Test("A hint expires with the coordinator's TTL")
    func hintExpires() async {
        let transcript = "他没有呼吸了"
        let clock = SteppedClock(epochMs)
        let (augmentor, _, recorder) = makeAugmentor(
            answers: [transcript: label("no_normal_breathing")], clock: clock
        )

        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 1)
        #expect(augmentor.cachedIntentLabel(for: transcript, stage: .s3CheckBreathing) != nil)

        // Exactly at the TTL still serves; one millisecond past it does not.
        clock.advance(NluCoordinator.defaultCacheTtlMs)
        #expect(augmentor.cachedIntentLabel(for: transcript, stage: .s3CheckBreathing) != nil)
        clock.advance(1)
        #expect(augmentor.cachedIntentLabel(for: transcript, stage: .s3CheckBreathing) == nil)
    }

    @MainActor
    @Test("A fresh cache entry suppresses re-resolution of the same utterance")
    func freshEntrySuppressesRerun() async {
        let transcript = "他没有呼吸了"
        let (augmentor, resolver, recorder) = makeAugmentor(
            answers: [transcript: label("no_normal_breathing")]
        )

        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 1)
        #expect(await resolver.callCount == 1)

        // Android re-arms on every deterministic miss and lets the coordinator
        // decline; that is what this pins.
        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 2)
        #expect(recorder.last == .throttled)
        #expect(await resolver.callCount == 1)
    }

    @MainActor
    @Test("The per-minute budget bounds how many passes start")
    func perMinuteBudgetIsEnforced() async {
        // Every transcript is distinct, so neither the cache nor in-flight
        // de-duplication can be what stops the extra calls — only the budget.
        var answers: [String: LiveNluEngineResult] = [:]
        for index in 0..<8 { answers["呼吸描述第\(index)句"] = label("no_normal_breathing") }
        let (augmentor, resolver, recorder) = makeAugmentor(
            answers: answers, maxCallsPerMinute: 3
        )

        for index in 0..<8 {
            augmentor.noteDeterministicMiss(transcript: "呼吸描述第\(index)句", stage: .s3CheckBreathing)
        }
        await recorder.wait(forAtLeast: 8)
        #expect(await resolver.callCount == 3)
    }

    @MainActor
    @Test("Transcripts outside the 2…60 character bounds are never resolved")
    func transcriptBoundsAreEnforced() async {
        let (augmentor, resolver, _) = makeAugmentor()

        augmentor.noteDeterministicMiss(transcript: "啊", stage: .s3CheckBreathing)
        augmentor.noteDeterministicMiss(
            transcript: String(repeating: "呼", count: 61), stage: .s3CheckBreathing
        )
        try? await Task.sleep(nanoseconds: 80_000_000)
        #expect(await resolver.callCount == 0)
    }

    @MainActor
    @Test("The mirror and the coordinator key on the same trimmed transcript")
    func mirrorKeysMatchCoordinatorKeys() async {
        let padded = "  他没有呼吸了  "
        let trimmed = "他没有呼吸了"
        let (augmentor, resolver, recorder) = makeAugmentor(
            answers: [trimmed: label("no_normal_breathing")]
        )

        augmentor.noteDeterministicMiss(transcript: padded, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 1)
        #expect(recorder.last == .resolved("no_normal_breathing"))

        // Dies if the mirror keys on the raw transcript while the coordinator
        // keys on the trimmed one — the hint would be written under one key and
        // looked up under another, and no turn would ever be corrected.
        #expect(augmentor.cachedIntentLabel(for: padded, stage: .s3CheckBreathing) == "no_normal_breathing")
        #expect(augmentor.cachedIntentLabel(for: trimmed, stage: .s3CheckBreathing) == "no_normal_breathing")
        #expect(await resolver.firstTranscript == trimmed)
    }

    @MainActor
    @Test("A model decline is cached so the same utterance is not retried")
    func declineIsCachedAsConfidentMiss() async {
        let transcript = "他现在这个样子我也说不好"
        let (augmentor, resolver, recorder) = makeAugmentor()  // no scripted answer -> nil

        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 1)
        #expect(recorder.last == .declined)
        #expect(await resolver.callCount == 1)

        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 2)
        #expect(recorder.last == .throttled)
        #expect(await resolver.callCount == 1)
    }
}

// MARK: - L4: resolve this turn

/// The synchronous path, which exists because "ack now, correct later" has a hole:
/// the correction only lands if the rescuer repeats the *same words*, and someone
/// who was not understood rephrases instead. The cached label then sits under a key
/// that never comes back.
@Suite("GemmaNluAugmentor — resolveNow (L4)")
struct GemmaNluAugmentorResolveNowTests {

    @MainActor
    @Test("A model answer inside the deadline resolves this turn")
    func fastAnswerResolvesThisTurn() async {
        let transcript = "他张着嘴倒吸了一口"
        let (augmentor, _, _) = makeAugmentor(
            answers: [transcript: label("agonal_breathing")]
        )

        let intent = await augmentor.resolveNow(
            transcript: transcript, stage: .s3CheckBreathing, deadlineMs: 700
        )
        #expect(intent?.intent == .agonalBreathing)
    }

    /// The deadline belongs to the caller, not to the model. `flags.nluTimeoutMs`
    /// bounds generation, but a scheduler queued behind another seam or a stalled
    /// native call are outside it -- so the wait has to be enforced from here.
    @MainActor
    @Test("A slow model loses the race and the turn is not blocked")
    func slowModelTimesOut() async {
        let resolver = SlowResolver(delayMs: 5_000, answer: label("no_normal_breathing"))
        let augmentor = GemmaNluAugmentor(resolver: resolver, clock: SteppedClock(epochMs))

        let startedAt = Date()
        let intent = await augmentor.resolveNow(
            transcript: "他好像不太对劲", stage: .s3CheckBreathing, deadlineMs: 150
        )
        let elapsedMs = Date().timeIntervalSince(startedAt) * 1000

        #expect(intent == nil)
        // The bound that matters: it returned on *our* schedule, nowhere near the
        // model's 5s. Generous upper bound so a loaded CI machine does not flake.
        #expect(elapsedMs < 2_000, "等了 \(Int(elapsedMs))ms")
        #expect(await resolver.finishCount == 0, "模型此时应该还在跑")
    }

    /// A timed-out generation is not wasted: it keeps running and its result lands
    /// in the same cache the next turn reads. The old asynchronous path, reached by
    /// losing a race.
    @MainActor
    @Test("A timed-out generation still corrects the next turn")
    func timedOutGenerationStillCaches() async {
        let transcript = "他喉咙里咕噜咕噜的"
        let resolver = SlowResolver(delayMs: 120, answer: label("agonal_breathing"))
        let augmentor = GemmaNluAugmentor(resolver: resolver, clock: SteppedClock(epochMs))
        let recorder = OutcomeRecorder()
        recorder.install(on: augmentor)

        #expect(await augmentor.resolveNow(
            transcript: transcript, stage: .s3CheckBreathing, deadlineMs: 20
        ) == nil)

        await recorder.wait(forAtLeast: 1)
        #expect(recorder.last == .resolved("agonal_breathing"))
        #expect(
            augmentor.cachedIntentLabel(for: transcript, stage: .s3CheckBreathing)
                == "agonal_breathing"
        )
    }

    /// A fresh cache entry answers with no model call at all -- the common case for
    /// a rescuer repeating themselves, and why the cache is checked before the
    /// budget rather than after.
    @MainActor
    @Test("A cached label answers without spending a model call")
    func cachedLabelSkipsTheModel() async {
        let transcript = "我看不出来他喘没喘"
        let (augmentor, resolver, recorder) = makeAugmentor(
            answers: [transcript: label("no_normal_breathing")]
        )

        augmentor.noteDeterministicMiss(transcript: transcript, stage: .s3CheckBreathing)
        await recorder.wait(forAtLeast: 1)
        #expect(await resolver.callCount == 1)

        let intent = await augmentor.resolveNow(
            transcript: transcript, stage: .s3CheckBreathing, deadlineMs: 700
        )
        #expect(intent?.intent == .noNormalBreathing)
        #expect(await resolver.callCount == 1, "缓存命中不该再调模型")
    }

    /// S4 and S9 are deliberately absent from the stage-NLU policy.
    @MainActor
    @Test("A stage with no baked policy declines without calling the model")
    func unpoliciedStageDeclinesImmediately() async {
        let transcript = "他一点反应都没有"
        let (augmentor, resolver, _) = makeAugmentor(
            answers: [transcript: label("patient_unresponsive")]
        )

        for stage in [AgentStage.s4SuspectedArrest, .s9Handover, .monitorResponse] {
            #expect(await augmentor.resolveNow(
                transcript: transcript, stage: stage, deadlineMs: 700
            ) == nil, "\(stage.rawValue)")
        }
        #expect(await resolver.callCount == 0)
    }

    /// Labels removed from the audited stage policy are rejected even if a fake
    /// resolver returns one.
    @MainActor
    @Test("A legacy granular label outside the policy is rejected")
    func legacyGranularLabelIsRejected() async {
        let transcript = "胸口一点都不动"
        let (augmentor, _, _) = makeAugmentor(
            answers: [transcript: label("normal_breathing_absent")]
        )

        #expect(await augmentor.resolveNow(
            transcript: transcript, stage: .s3CheckBreathing, deadlineMs: 700
        ) == nil)
    }

    /// A clarify reading is returned as a candidate so the live layer can route it
    /// to L3 without writing a fact.
    @MainActor
    @Test("A clarification reading is typed for L3 rather than direct write-back")
    func clarifyReadingIsTypedForL3() async {
        let transcript = "我说不好他这算不算喘气"
        let (augmentor, _, _) = makeAugmentor(
            answers: [transcript: label("clarify_breathing", clarify: true)]
        )

        let candidate = await augmentor.resolveNow(
            transcript: transcript, stage: .s3CheckBreathing, deadlineMs: 700
        )
        #expect(candidate?.intent == .clarifyBreathing)
        #expect(candidate?.disposition == .clarify)
    }

    /// A cancelled caller must not strand the coordinator's in-flight slot.
    ///
    /// `NluCoordinator.inFlight` has no expiry, and `beginResolve` refuses anything in
    /// it, so a bookkeeping path that returns early on cancellation makes that exact
    /// utterance permanently unresolvable for the rest of the session. Put a
    /// `guard !Task.isCancelled else { return nil }` back in front of
    /// `completeResolve` and both expectations below go red: nothing is cached, and
    /// the retry is refused as still-in-flight.
    @MainActor
    @Test("A cancelled synchronous call still records its outcome")
    func cancelledCallDoesNotStrandTheSlot() async {
        let transcript = "他这个喘法我形容不好"
        let (augmentor, resolver, _) = makeAugmentor(
            answers: [transcript: label("agonal_breathing")]
        )

        // Cancelled before the race settles. `work` and the deadline are unstructured
        // Tasks, which do not inherit cancellation, so the generation still completes --
        // only the *caller* has stopped listening.
        let handle = Task {
            await augmentor.resolveNow(
                transcript: transcript, stage: .s3CheckBreathing, deadlineMs: 700
            )
        }
        handle.cancel()
        #expect(await handle.value == nil, "取消的调用不该把事实写回这一轮")

        #expect(
            augmentor.cachedIntentLabel(for: transcript, stage: .s3CheckBreathing)
                == "agonal_breathing"
        )
        // And the slot is genuinely free: a second attempt is served from cache rather
        // than refused as in-flight.
        #expect(await augmentor.resolveNow(
            transcript: transcript, stage: .s3CheckBreathing, deadlineMs: 700
        )?.intent == .agonalBreathing)
        #expect(await resolver.callCount == 1)
    }

    /// The sync path spends from the same per-minute window as the background one,
    /// so it cannot double-spend the shared driver.
    @MainActor
    @Test("Synchronous calls draw on the shared per-minute budget")
    func syncSharesTheBudget() async {
        let (augmentor, resolver, _) = makeAugmentor(maxCallsPerMinute: 2)

        for index in 0..<4 {
            _ = await augmentor.resolveNow(
                transcript: "第\(index)种说不清的情况", stage: .s3CheckBreathing, deadlineMs: 700
            )
        }
        #expect(await resolver.callCount == 2)
    }
}
