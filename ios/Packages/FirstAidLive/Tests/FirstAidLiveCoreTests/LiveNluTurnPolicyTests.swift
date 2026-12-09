import Testing
import Foundation
import FirstAidDomain
import FirstAidRouting
@testable import FirstAidLiveCore

/// The on-device path only exists when the resolver is allowed to escalate.
private let nluOn = IntentResolver.Options(intentNluEnabled: true)

/// Pins the two rules that decide whether an on-device Gemma label may stand in
/// for a deterministic answer.
///
/// The `ResolvedIntent` values are produced by the real `IntentResolver` rather
/// than hand-built, so a change to what "escalated" means shows up here rather
/// than being papered over by a fixture that agrees with the old definition.
@Suite("Live NLU turn policy")
struct LiveNluTurnPolicyTests {

    private func resolve(
        _ text: String,
        stage: AgentStage = .s3CheckBreathing,
        options: IntentResolver.Options = nluOn
    ) -> ResolvedIntent {
        IntentResolver.resolve(transcript: text, stage: stage, options: options)
    }

    // MARK: shouldResolveInBackground

    @Test("A hedged breathing claim arms the background pass")
    func hedgedClaimEscalates() {
        // The substring trap: this contains 「没有呼吸」 but is a statement of
        // uncertainty, so the resolver commits `clarify_breathing` and asks for
        // the model. Note the intent is NOT nil here -- which is exactly why the
        // policy keys off `escalated` rather than a nil check.
        let resolved = resolve("我看不太清他有没有呼吸")
        #expect(resolved.escalated)
        #expect(resolved.intent == .clarifyBreathing)
        #expect(LiveNluTurnPolicy.shouldResolveInBackground(resolved))
    }

    @Test("An unrecognised utterance arms the background pass")
    func regexMissEscalates() {
        let resolved = resolve("他现在这个样子我也说不好")
        #expect(resolved.escalationReason == .regexMiss)
        #expect(LiveNluTurnPolicy.shouldResolveInBackground(resolved))
    }

    @Test("A confident deterministic answer does not arm the background pass")
    func confidentAnswerDoesNotEscalate() {
        let resolved = resolve("他没有呼吸了")
        #expect(!resolved.escalated)
        #expect(!LiveNluTurnPolicy.shouldResolveInBackground(resolved))
    }

    @Test("With the NLU flag off nothing ever escalates")
    func flagOffNeverEscalates() {
        let resolved = resolve("我看不太清他有没有呼吸", options: IntentResolver.Options())
        #expect(resolved.escalationReason == .nluDisabled)
        #expect(!LiveNluTurnPolicy.shouldResolveInBackground(resolved))
    }

    // MARK: correction

    @Test("A cached label corrects a turn the resolver did not trust")
    func cachedLabelCorrectsEscalatingTurn() {
        let resolved = resolve("我看不太清他有没有呼吸")
        let correction = LiveNluTurnPolicy.correction(
            for: resolved, cachedLabel: "no_normal_breathing"
        )
        #expect(correction == .noNormalBreathing)
    }

    @Test("A cached label never overrides a confident deterministic answer")
    func cachedLabelCannotOverrideConfidentTurn() {
        let resolved = resolve("他有正常呼吸")
        #expect(!resolved.escalated)
        // Dies if the `shouldResolveInBackground` guard is dropped from
        // `correction` -- the model would then be able to flip a confident
        // rescuer statement.
        #expect(LiveNluTurnPolicy.correction(for: resolved, cachedLabel: "no_normal_breathing") == nil)
    }

    @Test("No cached label means no correction")
    func noLabelNoCorrection() {
        let resolved = resolve("我看不太清他有没有呼吸")
        #expect(LiveNluTurnPolicy.correction(for: resolved, cachedLabel: nil) == nil)
    }

    /// The trap this whole function exists for.
    ///
    /// `EdgeNluPolicy` allows all six spellings, but `SessionReducer`'s switch
    /// has arms for only three of them. Without normalisation the granular
    /// labels fall through to `default` and write no fact — a correct model
    /// answer that silently does nothing. Delete the `IntentAliases.normalize`
    /// call in `LiveNluTurnPolicy.correction` and the first two cases here go
    /// red.
    @Test(
        "Every allowed NLU label normalises onto an intent the reducer handles",
        arguments: [
            ("normal_breathing_absent", Intent.noNormalBreathing),
            ("normal_breathing_present", Intent.normalBreathing),
            ("no_normal_breathing", Intent.noNormalBreathing),
            ("normal_breathing", Intent.normalBreathing),
            ("agonal_breathing", Intent.agonalBreathing),
        ]
    )
    func labelsNormaliseToReducerIntents(label: String, expected: Intent) {
        let resolved = resolve("我看不太清他有没有呼吸")
        #expect(LiveNluTurnPolicy.correction(for: resolved, cachedLabel: label) == expected)
    }
}

// MARK: - L4

/// Which turns are allowed to *wait* for the model rather than only arming the
/// background pass.
///
/// The whole point of this predicate is that it is strictly narrower than
/// `shouldResolveInBackground`. A blocking call is defensible only when there is
/// no answer being delayed, and "escalated" is not that condition.
@Suite("Live NLU turn policy — synchronous eligibility (L4)")
struct LiveNluTurnPolicySyncTests {

    private func resolve(
        _ text: String,
        stage: AgentStage = .s3CheckBreathing,
        options: IntentResolver.Options = nluOn
    ) -> ResolvedIntent {
        IntentResolver.resolve(transcript: text, stage: stage, options: options)
    }

    @Test("S1 S2 S3 S5 and S6 may wait, while S7 and S8 never do")
    func stageEligibilityMatchesLiveRiskPolicy() {
        #expect(LiveNluTurnPolicy.syncEligibleStages == [
            .s1SceneSafe, .s2CheckResponse, .s3CheckBreathing,
            .s5CallEmergency, .s6CprReady,
        ])
        #expect(!LiveNluTurnPolicy.syncEligibleStages.contains(.s7CprLoop))
        #expect(!LiveNluTurnPolicy.syncEligibleStages.contains(.s8Assistance))
    }

    @Test("Demo and ordinary builds use fixed synchronous deadlines")
    func buildDeadlines() {
        #expect(LiveNluTurnPolicy.synchronousDeadlineMs(isGemmaDemo: false) == 700)
        #expect(LiveNluTurnPolicy.synchronousDeadlineMs(isGemmaDemo: true) == 1_200)
    }

    @Test("A total miss at S3 may wait for the model")
    func missAtS3WaitsSynchronously() {
        let resolved = resolve("他现在这个样子我也说不好")
        #expect(resolved.intent == nil)
        #expect(LiveNluTurnPolicy.shouldResolveSynchronously(resolved, stage: .s3CheckBreathing, thermalState: .nominal))
    }

    /// The case that separates this predicate from `shouldResolveInBackground`,
    /// and the reason it cannot just forward to it.
    ///
    /// 「我看不太清他有没有呼吸」 escalates *while carrying* `clarify_breathing` —
    /// a real answer that already moves the conversation on (the coach asks the
    /// narrower question). Waiting 700 ms to maybe replace it would delay a
    /// decision that has been made. Drop the `resolved.intent == nil` guard in
    /// `shouldResolveSynchronously` and this goes red.
    @Test("A hedged claim already has an answer, so it does not wait")
    func hedgedClaimDoesNotWait() {
        let resolved = resolve("我看不太清他有没有呼吸")
        #expect(resolved.escalated)
        #expect(resolved.intent == .clarifyBreathing)
        #expect(LiveNluTurnPolicy.shouldResolveInBackground(resolved))
        #expect(!LiveNluTurnPolicy.shouldResolveSynchronously(resolved, stage: .s3CheckBreathing, thermalState: .nominal))
    }

    @Test("A confident deterministic answer never waits")
    func confidentAnswerDoesNotWait() {
        let resolved = resolve("他没有呼吸了")
        #expect(!LiveNluTurnPolicy.shouldResolveSynchronously(resolved, stage: .s3CheckBreathing, thermalState: .nominal))
    }

    /// `NluSystemPrompt` describes breathing and nothing else, so at any other
    /// stage the deadline would be spent to have the model emit breathing labels
    /// that `EdgeNluPolicy` then rejects. The miss is identical; only the stage
    /// differs.
    ///
    /// Enumerated from `allCases` rather than hand-listed, so widening
    /// `syncEligibleStages` without widening `NluSystemPrompt` shows up here
    /// instead of being silently permitted.
    @Test(
        "A miss outside a policied stage falls straight through to L3",
        arguments: AgentStage.allCases.filter {
            !LiveNluTurnPolicy.syncEligibleStages.contains($0)
        }
    )
    func missOutsidePoliciedStageDoesNotWait(stage: AgentStage) {
        let resolved = resolve("他现在这个样子我也说不好", stage: stage)
        #expect(resolved.intent == nil)
        #expect(!LiveNluTurnPolicy.shouldResolveSynchronously(resolved, stage: stage, thermalState: .nominal))
    }

    @Test("With the NLU flag off no turn ever waits")
    func flagOffNeverWaits() {
        let resolved = resolve("他现在这个样子我也说不好", options: IntentResolver.Options())
        #expect(resolved.intent == nil)
        #expect(!LiveNluTurnPolicy.shouldResolveSynchronously(resolved, stage: .s3CheckBreathing, thermalState: .nominal))
    }

    /// The measurement, turned into a rule.
    ///
    /// The same four utterances generated in 410/417/1096/2055 ms on a cool iPhone 15
    /// Pro and 3583/826/1878/480 ms once the phone hit `.critical` — so above `.fair`
    /// the 700 ms wait mostly buys a silence, not an answer. `.fair` still waits:
    /// Phase 0.5's full four-seam load run sat at `.fair` and met every p95 gate, so
    /// treating it as throttled would switch the feature off under normal load.
    @Test(
        "A blocking wait is skipped once the phone is thermally throttled",
        arguments: [
            (ProcessInfo.ThermalState.nominal, true),
            (.fair, true),
            (.serious, false),
            (.critical, false),
        ]
    )
    func thermalStateGatesTheWait(state: ProcessInfo.ThermalState, expected: Bool) {
        let resolved = resolve("他现在这个样子我也说不好")
        #expect(resolved.intent == nil)
        #expect(
            LiveNluTurnPolicy.shouldResolveSynchronously(
                resolved, stage: .s3CheckBreathing, thermalState: state
            ) == expected
        )
    }

    /// The device finding this exists for, verbatim.
    ///
    /// 「胸口那块我盯着看了半天」 has no polarity in it — "I stared at his chest for a
    /// while" — and the on-device model answered `normal_breathing` (measured, iPhone
    /// 15 Pro, warm model). At S3 that writes "breathing is normal" and routes away
    /// from compressions. Delete the refusal set and this goes red.
    @Test(
        "An answer in the stop-compressions direction is never committed",
        arguments: ["normal_breathing", "normal_breathing_present", "signs_of_life", "patient_recovered"]
    )
    func unsafeDirectionIsRefused(label: String) {
        #expect(LiveNluTurnPolicy.syncCommittableIntent(Intent(label)) == nil)
    }

    /// The other direction is committed, and that asymmetry is the point: 「易开难停」.
    /// A false `no_normal_breathing` costs compressions on someone who is breathing,
    /// which the protocol accepts; a false `normal_breathing` costs a resuscitation.
    @Test(
        "An answer toward compressions is committed, alias-normalised",
        arguments: [
            ("no_normal_breathing", Intent.noNormalBreathing),
            ("normal_breathing_absent", Intent.noNormalBreathing),
            ("breathing_absent", Intent.noNormalBreathing),
            ("agonal_breathing", Intent.agonalBreathing),
        ]
    )
    func safeDirectionIsCommitted(label: String, expected: Intent) {
        #expect(LiveNluTurnPolicy.syncCommittableIntent(Intent(label)) == expected)
    }

    @Test("No answer is not an answer")
    func nilStaysNil() {
        #expect(LiveNluTurnPolicy.syncCommittableIntent(nil) == nil)
        #expect(LiveNluTurnPolicy.syncCommittableIntent(Intent("")) == nil)
    }

    /// A structural invariant rather than a case: waiting is a *subset* of arming.
    /// If a stage were ever added to `syncEligibleStages` that the background path
    /// would not have run, the sync call would be spending budget on a pass the
    /// asynchronous path never authorised.
    @Test("Synchronous eligibility implies background eligibility")
    func syncIsASubsetOfBackground() {
        let samples = [
            "他现在这个样子我也说不好",   // total miss
            "我看不太清他有没有呼吸",     // hedged, escalating, has an intent
            "他没有呼吸了",              // confident
            "他在喘气",                  // confident, other polarity
        ]
        for stage in LiveNluTurnPolicy.syncEligibleStages {
            for text in samples {
                let resolved = resolve(text, stage: stage)
                if LiveNluTurnPolicy.shouldResolveSynchronously(resolved, stage: stage, thermalState: .nominal) {
                    #expect(
                        LiveNluTurnPolicy.shouldResolveInBackground(resolved),
                        "\(stage.rawValue) / \(text)"
                    )
                }
            }
        }
    }
}
