import Foundation
import Testing
@testable import GemmaRunnerCore

/// `GemmaNLUEngine` — the concrete `LiveNluResolver` that ports the Android
/// `EdgeGemmaAgent.resolveIntent` gate order over `PriorityScheduler` +
/// `InferenceRunner`, with the iOS-only gap #1 prompt-token guard inserted
/// between prompt-build and enqueue.
///
/// Every test pins one gate in the documented order. The prompt-too-long test
/// is mutation-first: it asserts the runner is **never called** when the prompt
/// overflows the KV-cache budget — if the guard were removed, the runner would
/// be called and the assertion would break.
@Suite("Gemma NLU engine")
struct GemmaNLUEngineTests {

    // The closed set S3 carries, reused for prompt building / guard matching.
    private let s3Stage = "S3_CHECK_BREATHING"

    /// A transcript the routers missed — the kind Gemma is meant to resolve.
    private let ambiguousBreathing = "他没有呼吸了"

    /// Flags with NLU on (master + per-feature), the posture Phase 4 enables
    /// under `--nlu`. Every "should resolve" test uses these.
    private var nluOn: EdgeGemmaFeatureFlags {
        EdgeGemmaFeatureFlags(enabled: true, nluEnabled: true)
    }

    private func runner(_ results: [EdgeInferenceResult]) -> RecordingRunner {
        RecordingRunner(results: results)
    }

    private var acceptedLabel: [EdgeInferenceResult] {
        [EdgeInferenceResult(ok: true, text: "no_normal_breathing")]
    }

    // MARK: Gate 1 — master + per-feature switch (default off)

    @Test("A disabled engine is inert and never reaches the runner")
    func resolveIntentReturnsNilAndSkipsRunnerWhenDisabled() async {
        let r = runner(acceptedLabel)
        let engine = GemmaNLUEngine(runner: r, flags: .DISABLED)

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: ambiguousBreathing, stage: s3Stage)
        )

        #expect(resolution.resolution == nil, "a default-off engine is inert")
        let calls = await r.calls
        #expect(calls.isEmpty, "disabled engine must never reach the runner")
    }

    // MARK: Gate 2 — trim + reject empty

    @Test("A blank transcript never reaches the runner")
    func resolveIntentReturnsNilForBlankTranscript() async {
        let r = runner(acceptedLabel)
        let engine = GemmaNLUEngine(runner: r, flags: nluOn)

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: "   \n  ", stage: s3Stage)
        )

        #expect(resolution.resolution == nil)
        let calls = await r.calls
        #expect(calls.isEmpty, "blank transcript must never reach the runner")
    }

    /// Pins that trim happens BEFORE the empty check: a transcript that is
    /// non-empty once trimmed resolves normally. If the empty-check ran before
    /// trim, a whitespace-only transcript would wrongly pass.
    /// `resolveIntentReturnsNilForBlankTranscript` pins the negative; this pins
    /// the positive.
    @Test("Whitespace is trimmed before resolving")
    func resolveIntentTrimsWhitespaceBeforeResolving() async {
        let engine = GemmaNLUEngine(runner: runner(acceptedLabel), flags: nluOn)

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: "  \(ambiguousBreathing)  ", stage: s3Stage)
        )

        #expect(resolution.resolution?.intent == "no_normal_breathing")
    }

    // MARK: Gate 3 — stage gate

    @Test("An unpolicied stage never reaches the runner")
    func resolveIntentReturnsNilAndSkipsRunnerForStageWithoutPolicy() async {
        let r = runner(acceptedLabel)
        let engine = GemmaNLUEngine(runner: r, flags: nluOn)

        // S4 participates through open question answering, not stage NLU.
        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: ambiguousBreathing, stage: "S4_CONFIRM_ARREST")
        )

        #expect(resolution.resolution == nil)
        let calls = await r.calls
        #expect(calls.isEmpty, "out-of-stage must never reach the runner")
    }

    @Test("A nil stage never reaches the runner")
    func resolveIntentReturnsNilForNilStage() async {
        let r = runner(acceptedLabel)
        let engine = GemmaNLUEngine(runner: r, flags: nluOn)

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: ambiguousBreathing, stage: nil)
        )

        #expect(resolution.resolution == nil)
        let calls = await r.calls
        #expect(calls.isEmpty)
    }

    // MARK: Gate 5 — GAP #1: prompt-token guard (mutation-first)

    /// The load-bearing gap #1 fix: a prompt over the KV-cache budget
    /// (`EngineBudget.nluPromptTokenBudget = 512`) would overflow the cache
    /// and can SIGSEGV the native LiteRT-LM library instead of failing cleanly.
    /// The engine MUST refuse it before enqueue, so the runner is never called.
    ///
    /// **Mutation:** if the `PromptTokenGuard.isTooLong` check were removed, the
    /// over-long prompt would be enqueued and `runner.run` would be called —
    /// `calls.isEmpty` would break. This test proves the guard is present and is
    /// placed before enqueue (not inside the runner).
    @Test("An over-budget prompt is refused before the runner is called")
    func resolveIntentReturnsNilAndSkipsRunnerWhenPromptTooLong() async throws {
        let r = runner(acceptedLabel)
        let engine = GemmaNLUEngine(runner: r, flags: nluOn)

        // A CJK-heavy transcript: each CJK char costs ~1.2 tokens, so 400 chars
        // alone (~480 tokens + ~286 baseline ≈ ~766) blows the 512 NLU budget.
        // U+4ED6 (他) is in the recognized CJK range.
        let longTranscript = String(repeating: "他", count: 400)

        // Precondition: document that this prompt genuinely overflows the NLU
        // budget. If the guard constants ever change such that this no longer
        // overflows, the test must be updated — a silent pass here would hide a
        // removed guard. (Pinned dynamically, not to a hardcoded count, so it
        // stays correct if the baseline prompt text changes.)
        let prompt = SeamPromptBuilder.nluPrompt(
            stage: s3Stage, transcript: longTranscript,
            allowedIntents: try #require(EdgeNluPolicy.forStage(s3Stage)).allowedIntents
        )
        #expect(
            PromptTokenGuard.estimateTokenCount(prompt) > EngineBudget.nluPromptTokenBudget,
            "test transcript must overflow the NLU prompt budget for the guard to be exercised"
        )

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: longTranscript, stage: s3Stage)
        )

        #expect(resolution.resolution == nil)
        let calls = await r.calls
        #expect(
            calls.isEmpty,
            "an over-budget prompt must be refused before the runner is called (gap #1)"
        )
    }

    /// Pins the architectural reason the NLU seam has its own token budget
    /// (`nluPromptTokenBudget = 512`) instead of the shared
    /// `livePromptTokenBudget = 256`.
    ///
    /// The NLU baseline prompt — the byte-for-byte-parity system prompt + the
    /// 6-label candidate block + structure, with an EMPTY transcript — already
    /// exceeds the shared 256 budget. So if the engine used the shared budget,
    /// EVERY NLU turn would be rejected by gate 5 and the feature would be dead.
    /// Android never observed this because its live NLU uses a tiny
    /// regex/TFLite resolver (`LiveCprCoachScreen.kt:424-431`), not the Gemma
    /// driver; the Gemma slim-label NLU path is vestigial on Android. iOS owns
    /// the guard threshold for the NLU seam and gives it a budget the baseline
    /// prompt fits, while keeping the shared 256 pin untouched for the
    /// sentence-length seams Android actually runs.
    ///
    /// This is a pure data assertion (no engine call) so it fails fast and
    /// clearly if the prompt text or budget constants drift.
    @Test("The NLU baseline prompt overflows the shared budget but fits the NLU one")
    func nluBaselinePromptExceedsSharedBudgetButFitsNluBudget() throws {
        let allowed = try #require(EdgeNluPolicy.forStage(s3Stage)).allowedIntents
        let baselinePrompt = SeamPromptBuilder.nluPrompt(
            stage: s3Stage, transcript: "", allowedIntents: allowed
        )
        let baselineTokens = PromptTokenGuard.estimateTokenCount(baselinePrompt)

        // The latent Android bug: the baseline prompt overflows the shared
        // budget that Android's OnDeviceGemmaDriver would apply (256).
        // A single literal, not a `+` concatenation: `#expect`'s second parameter
        // is `Comment?`, which is only `ExpressibleByStringLiteral` — a
        // concatenation expression is not a literal and does not convert.
        #expect(
            baselineTokens > EngineBudget.livePromptTokenBudget,
            """
            the NLU baseline prompt must overflow the shared 256 budget — if it \
            no longer does, the NLU seam may no longer need its own budget
            """
        )

        // The fix: the NLU-seam-specific budget accommodates the baseline...
        #expect(
            baselineTokens <= EngineBudget.nluPromptTokenBudget,
            """
            the NLU baseline prompt must fit the NLU budget — if it no longer \
            does, nluDecodeTokenReserve must shrink
            """
        )

        // ...and still leaves room for a real (coordinator-capped, ≤60-char)
        // transcript. A 60-CJK-char transcript is the worst-case real input.
        let worstCaseRealPrompt = SeamPromptBuilder.nluPrompt(
            stage: s3Stage, transcript: String(repeating: "他", count: 60),
            allowedIntents: allowed
        )
        #expect(
            PromptTokenGuard.estimateTokenCount(worstCaseRealPrompt)
                <= EngineBudget.nluPromptTokenBudget,
            "a worst-case 60-CJK-char transcript must fit the NLU budget"
        )
    }

    // MARK: Gate 7 — guard ok + non-empty text

    @Test("A failed generation is a skip")
    func resolveIntentReturnsNilWhenGenerationFails() async {
        let engine = GemmaNLUEngine(
            runner: runner([EdgeInferenceResult(ok: false, error: "timeout")]), flags: nluOn
        )

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: ambiguousBreathing, stage: s3Stage)
        )

        #expect(resolution.resolution == nil, "a failed generation (ok=false) is a skip")
    }

    @Test("An empty generation is a skip")
    func resolveIntentReturnsNilWhenTextIsEmpty() async {
        let engine = GemmaNLUEngine(
            runner: runner([EdgeInferenceResult(ok: true, text: "")]), flags: nluOn
        )

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: ambiguousBreathing, stage: s3Stage)
        )

        #expect(resolution.resolution == nil, "an empty generation (ok=true, text='') is a skip")
    }

    // MARK: Gate 8/9 — NluResponseGuard rejection

    @Test("A red-line output never becomes a resolution")
    func resolveIntentReturnsNilWhenGuardRejectsRedLine() async {
        // The red-line is unconditional: the parser may never declare arrest.
        // Checked on the RAW text, before cleaning.
        let engine = GemmaNLUEngine(
            runner: runner([EdgeInferenceResult(ok: true, text: "suspected_cardiac_arrest")]),
            flags: nluOn
        )

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: ambiguousBreathing, stage: s3Stage)
        )

        #expect(resolution.resolution == nil, "a red-line output must never become a resolution")
    }

    @Test("An out-of-set label is rejected")
    func resolveIntentReturnsNilWhenGuardRejectsUnmatchedLabel() async {
        let engine = GemmaNLUEngine(
            runner: runner([EdgeInferenceResult(ok: true, text: "cardiac_arrest")]), flags: nluOn
        )

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: ambiguousBreathing, stage: s3Stage)
        )

        #expect(resolution.resolution == nil, "a label outside the stage's closed set is rejected")
    }

    // MARK: Gate 10 — success

    @Test("An accepted label resolves at the 0.7 hint confidence")
    func resolveIntentReturnsResolutionOnAcceptedLabel() async {
        let engine = GemmaNLUEngine(
            runner: runner([EdgeInferenceResult(ok: true, text: "no_normal_breathing", latencyMs: 120)]),
            flags: nluOn
        )

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: ambiguousBreathing, stage: s3Stage)
        )

        #expect(resolution.resolution?.intent == "no_normal_breathing")
        // The 0.7 cache-hint confidence (NLU_LABEL_CONFIDENCE), NOT the 0.75
        // strong floor — that is SessionReducer.userConfidence's job, applied
        // when the caller re-injects this as a .gemmaNlu event with
        // confidence: nil. Pin the counterintuitive split here.
        #expect(abs((resolution.resolution?.confidence ?? -1) - 0.7) < 1e-9)
        #expect(!(resolution.resolution?.needsClarification ?? true))
    }

    @Test("A clarify label resolves but is flagged")
    func resolveIntentReturnsClarifyResolution() async {
        // A clarify match is accepted but flagged: it must NOT be cached as a
        // hard hint (NluCoordinator.toFastIntentMatch drops it). The engine
        // still returns it so the caller can observe the model asked for a re-ask.
        let engine = GemmaNLUEngine(
            runner: runner([EdgeInferenceResult(ok: true, text: "clarify_breathing")]), flags: nluOn
        )

        let resolution = await engine.resolveIntent(
            LiveNluRequest(transcript: "他好像有点喘", stage: s3Stage)
        )

        #expect(resolution.resolution?.intent == "clarify_breathing")
        #expect(abs(resolution.resolution?.confidence ?? -1) < 1e-9)
        #expect(resolution.resolution?.needsClarification ?? false)
    }

    /// The engine passes the seam's timeout through to the scheduler/runner.
    /// Pins that `flags.nluTimeoutMs` (default 1500ms = SeamCatalog.generateBudgetMs)
    /// is the budget handed down, matching Android's `flags.nluTimeoutMs`.
    @Test("The configured NLU timeout is handed to the runner")
    func resolveIntentPassesNluTimeoutToRunner() async {
        let r = runner(acceptedLabel)
        let engine = GemmaNLUEngine(
            runner: r,
            flags: EdgeGemmaFeatureFlags(enabled: true, nluEnabled: true, nluTimeoutMs: 1234)
        )

        _ = await engine.resolveIntent(
            LiveNluRequest(transcript: ambiguousBreathing, stage: s3Stage)
        )

        let calls = await r.calls
        #expect(calls.count == 1)
        #expect(calls.first?.timeoutMs == 1234)
        #expect(calls.first?.seam == .resolveIntent)
    }

    // MARK: Prewarm

    @Test("Prewarm forwards its timeout to the runner")
    func prewarmForwardsToRunner() async {
        let r = runner([])
        let engine = GemmaNLUEngine(runner: r, flags: nluOn)

        await engine.prewarm(timeoutMs: 12345)

        let prewarms = await r.prewarmCalls
        #expect(prewarms == [12345])
    }

    @Test("Prewarm defaults to the engine budget timeout")
    func prewarmDefaultsToEngineBudgetPrewarmTimeout() async {
        let r = runner([])
        let engine = GemmaNLUEngine(runner: r, flags: nluOn)

        await engine.prewarm()

        let prewarms = await r.prewarmCalls
        #expect(prewarms == [EngineBudget.prewarmTimeoutMs])
    }
}

// MARK: - RecordingRunner

/// A mock `InferenceRunner` that returns canned results in sequence and
/// records every call. Used to drive `GemmaNLUEngine` on macOS with no model.
///
/// An actor (hence `Sendable`) so the engine — also an actor — can call it
/// across isolation boundaries. Shared with `GemmaProactivePolisherTests`, which
/// is why it is not `private`.
actor RecordingRunner: InferenceRunner {
    private(set) var calls: [(prompt: String, seam: SeamKind, timeoutMs: Int)] = []
    private(set) var prewarmCalls: [Int] = []
    private let results: [EdgeInferenceResult]
    private var index = 0

    init(results: [EdgeInferenceResult]) {
        self.results = results
    }

    func run(prompt: String, seam: SeamKind, timeoutMs: Int) async throws -> EdgeInferenceResult {
        calls.append((prompt, seam, timeoutMs))
        let i = index
        index += 1
        return i < results.count
            ? results[i]
            : EdgeInferenceResult(ok: false, error: "no_mock_result")
    }

    func prewarm(timeoutMs: Int) async {
        prewarmCalls.append(timeoutMs)
    }
}
