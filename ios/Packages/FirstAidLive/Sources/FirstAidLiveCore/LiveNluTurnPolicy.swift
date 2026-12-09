import Foundation
import FirstAidDomain
import FirstAidRouting

/// The two decisions a transcript turn makes about the on-device NLU pass.
///
/// Extracted from `LiveSessionViewModel` so they can be tested on macOS in
/// seconds: `FirstAidLiveUI` is `#if os(iOS)` and needs a simulator, while this
/// is pure. Same split of responsibility as `LiveSession` versus the view model.
public enum LiveNluTurnPolicy {

    /// Whether this turn should arm a background resolution.
    ///
    /// `escalated` is the resolver's own judgement that it wanted the model:
    /// it is true for `regex_miss`, `regex_ambiguous`, `regex_low_confidence`,
    /// `uncertain_breathing_claim` and `uncertain_or_contrastive_text`, and
    /// false for every confident and fast-path answer. Using it rather than a
    /// hand-rolled `intent == nil` test keeps one definition of "the
    /// deterministic layer did not commit" -- and `intent == nil` would be
    /// wrong anyway, since a hedged breathing claim escalates *while* carrying
    /// `clarify_breathing`.
    ///
    /// Note it is only ever true when `IntentResolver.Options.intentNluEnabled`
    /// is set, so this doubles as the feature switch.
    public static func shouldResolveInBackground(_ resolved: ResolvedIntent) -> Bool {
        resolved.escalated
    }

    /// The intent a cached on-device label may contribute to this turn, or nil
    /// to keep the deterministic answer.
    ///
    /// Two rules, both load-bearing:
    ///
    /// 1. **Only on an escalating turn.** A confident regex, flow fast-path or
    ///    phonetic answer is never overridden by the model. This is one of the
    ///    three gates that make a 0.7-confidence edge label safe to promote to
    ///    the reducer's 0.75 floor (the others being the `S3_CHECK_BREATHING`
    ///    stage gate and the guard's closed label set).
    /// 2. **Always alias-normalised.** `EdgeNluPolicy` allows
    ///    `normal_breathing_absent`, and `SessionReducer.reduceUserIntent` has
    ///    no arm for that spelling -- it falls through to `default` and writes
    ///    no fact. `IntentAliases` folds it onto `no_normal_breathing`, which is
    ///    the arm that exists. Skipping this step turns a correct model answer
    ///    into a silent no-op.
    public static func correction(
        for resolved: ResolvedIntent, cachedLabel: String?
    ) -> Intent? {
        guard shouldResolveInBackground(resolved) else { return nil }
        guard let cachedLabel else { return nil }
        return IntentAliases.normalize(Intent(cachedLabel))
    }

    /// Whether this turn should *wait* for the model instead of only arming the
    /// background pass (L4).
    ///
    /// Strictly narrower than `shouldResolveInBackground`, and the two extra
    /// conditions are what make a blocking call defensible at all:
    ///
    /// 1. **The turn produced no intent.** `escalated` alone is too wide -- a hedged
    ///    breathing claim escalates while carrying `clarify_breathing`, and that is
    ///    a real answer that already moves the conversation. Waiting on it would
    ///    delay a decision that has been made. Here there is nothing to delay: the
    ///    alternative outcome is L3 asking the rescuer to repeat themselves.
    /// 2. **The stage has a baked NLU policy.** Today that is `S3_CHECK_BREATHING`
    ///    only. `EdgeNluPolicy` is just a label whitelist -- the semantics live in
    ///    `NluSystemPrompt`, which is byte-aligned with Android and describes
    ///    breathing and nothing else. Waiting at S2 would spend the deadline to have
    ///    the model emit breathing labels that the whitelist then rejects.
    /// 3. **The device is not thermally throttled.** Measured on an iPhone 15 Pro:
    ///    the same four utterances generated in 410/417/1096/2055 ms on a cool phone
    ///    and 3583/826/1878/480 ms once `thermalState` reached `.critical`. At that
    ///    point the wait mostly buys nothing but a 700 ms silence before the L3
    ///    question — so above `.fair` the turn skips the wait, asks immediately, and
    ///    leaves the background pass to correct the next identical turn. The OS is
    ///    asking every subsystem to back off; blocking the coach's reply on a 2.4 GB
    ///    model is the wrong way to answer that.
    ///
    /// The stage is passed in rather than read from the resolution because the turn
    /// must be judged against the question that was *on screen*, which a committed
    /// event may already have moved. `thermalState` is a parameter rather than a read
    /// of `ProcessInfo` for the same reason the stage is: a policy that samples global
    /// state cannot be tested against the states that matter.
    public static func shouldResolveSynchronously(
        _ resolved: ResolvedIntent,
        stage: AgentStage,
        thermalState: ProcessInfo.ThermalState
    ) -> Bool {
        guard shouldResolveInBackground(resolved) else { return false }
        guard resolved.intent == nil else { return false }
        guard !isThermallyThrottled(thermalState) else { return false }
        return syncEligibleStages.contains(stage)
    }

    /// `.serious` and `.critical`. `.fair` still waits: Phase 0.5 measured a full
    /// four-seam load run at `.fair` and every seam met its p95 gate, so treating
    /// `.fair` as throttled would disable the feature under normal load.
    public static func isThermallyThrottled(_ state: ProcessInfo.ThermalState) -> Bool {
        switch state {
        case .nominal, .fair: return false
        case .serious, .critical: return true
        @unknown default: return true
        }
    }

    public static func synchronousDeadlineMs(isGemmaDemo: Bool) -> Int {
        isGemmaDemo ? 1_200 : 700
    }

    /// Filters what a synchronous pass is allowed to commit, returning nil for an
    /// answer that must be thrown away in favour of asking the rescuer again.
    ///
    /// ## Why the sync path is asymmetric
    ///
    /// Measured on device (iPhone 15 Pro, warm model), four S3 utterances no regex
    /// covers. One of them was 「胸口那块我盯着看了半天」 -- "I stared at his chest for
    /// a while", a sentence with **no polarity in it at all** -- and the model
    /// answered `normal_breathing`. At S3 that is not a mild error: it writes
    /// "breathing is normal", which routes away from compressions.
    ///
    /// So the sync path commits only in the direction the protocol is already
    /// biased: 「易开难停」 -- easy to start CPR, hard to stop it. `no_normal_breathing`
    /// and `agonal_breathing` lead *toward* compressions and a false positive costs
    /// chest compressions on someone who is breathing, which the protocol accepts.
    /// `normal_breathing` leads *away*, and a false positive costs a resuscitation.
    /// A model guess is good enough for the first and not the second.
    ///
    /// This is deliberately narrower than `EdgeNluPolicy`, which whitelists all six
    /// breathing spellings including the present ones. That table governs the
    /// pre-existing **asynchronous** correction path, which is byte-aligned with
    /// Android; it has the same hazard and tightening it is a three-platform change,
    /// not an iOS one. Noted in docs/iOS_Voice_Robustness_Plan.md rather than fixed
    /// here.
    ///
    /// Refusing is cheap: the caller falls through to the L3 clarification, which
    /// asks the one question that resolves the polarity out loud.
    public static func syncCommittableIntent(_ intent: Intent?) -> Intent? {
        guard let normalized = IntentAliases.normalize(intent) else { return nil }
        return syncRefusedIntents.contains(normalized) ? nil : normalized
    }

    /// Answers a synchronous model pass may not commit — see
    /// `syncCommittableIntent`. Every one of these moves the protocol *away* from
    /// compressions.
    ///
    /// Listed post-normalisation: `normal_breathing_present` folds onto
    /// `normal_breathing`, so naming the granular spellings here would be redundant.
    /// `signs_of_life` and `patient_recovered` are not in `EdgeNluPolicy` today and
    /// are named anyway — widening that whitelist should not silently widen what a
    /// blocking model call may write.
    public static let syncRefusedIntents: Set<Intent> = [
        .normalBreathing, .signsOfLife, .patientRecovered,
    ]

    /// Stages where a synchronous wait is allowed. Mirrors `EdgeNluPolicy.byStage`,
    /// which lives in `GemmaRunnerCore` and cannot be imported here -- this package
    /// depends on `FirstAidCore` only. `GemmaNluAugmentor.resolveNow` re-checks the
    /// real table and returns nil for a stage it does not cover, so this list being
    /// too wide costs a wasted call, never a wrong answer.
    public static let syncEligibleStages: Set<AgentStage> = [
        .s1SceneSafe,
        .s2CheckResponse,
        .s3CheckBreathing,
        .s5CallEmergency,
        .s6CprReady,
    ]
}
