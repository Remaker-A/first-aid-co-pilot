import Foundation
import FirstAidDomain

/// One observation slot: a value that may be resolved or explicitly unknown,
/// plus the confidence that produced it.
///
/// `Tristate` rather than `Bool?` because `src/engine/sessionReducer.js` treats a
/// slot present-but-null differently from a slot that was never mentioned: null
/// must not overwrite an already-confirmed boolean. A slot absent from
/// `ResolvedIntent.slots` is the `.absent` third state; the value inside a present
/// slot is only ever `.known` or `.unknown`.
public struct IntentSlot: Equatable, Sendable {
    public let value: Tristate<Bool>
    public let confidence: Double

    public init(value: Tristate<Bool>, confidence: Double) {
        self.value = value
        self.confidence = confidence
    }
}

/// Where a resolution came from. Mirrors the `source` string in the JS result.
public enum IntentSource: String, Equatable, Sendable {
    /// The stage-aware readiness fast path (S5-S8 "\u{51C6}\u{5907}\u{597D}\u{4E86}" -> continue_cpr).
    case ruleFlowFastPath = "rule_flow_fast_path"
    /// The pinyin safety net rescued a misheard closed-set question.
    case phoneticFuzzy = "phonetic_fuzzy"
    /// Regex result, with the NLU enabled -- the caller may still escalate.
    case stt
    /// Regex result, NLU disabled.
    case regex
    /// On-device Gemma NLU resolved this turn asynchronously (feature E). The
    /// rawValue is what `SessionReducer.userConfidence`/`patientConfidence`
    /// compare to apply the `0.75` strong floor for an unscored fact.
    case gemmaNlu = "gemma_nlu"

    // MARK: Paraphrase recovery (docs/iOS_Voice_Robustness_Plan.md)
    //
    // All four are unreachable unless `Options.paraphraseRecovery` is switched on,
    // which is what keeps the 73 `intent_routing` conformance cases -- generated
    // from the JS oracle, which has none of these layers -- green.

    /// The regex table matched only after `TranscriptNormalizer` rewrote the
    /// transcript. Scored below a raw hit so a raw hit always wins.
    case normalizedRegex = "normalized_regex"
    /// `BreathingNluClassifier` resolved it at `S3_CHECK_BREATHING`.
    case breathingNlu = "breathing_nlu"
    /// `StageAnswerScorer` matched the stage's closed answer set.
    case stageAnswer = "stage_answer"
    /// A non-assertive guard refused the candidate the layers above produced. The
    /// turn carries the stage's clarification intent, or none.
    case nonassertiveGuard = "nonassertive_guard"
}

/// Why the resolver did or did not hand the turn to the local model.
///
/// Carried on every result, including the ones that never escalate: the reason a
/// turn stayed deterministic is as auditable as the reason it did not.
public enum EscalationReason: String, Equatable, Sendable {
    case flowFastPath = "flow_fast_path"
    case phoneticFuzzyFastPath = "phonetic_fuzzy_fast_path"
    case responseCheckQuestion = "response_check_question"
    case nluDisabled = "nlu_disabled"
    case stageFastPath = "stage_fast_path"
    case emptyTranscript = "empty_transcript"
    case uncertainBreathingClaim = "uncertain_breathing_claim"
    case regexMiss = "regex_miss"
    case regexAmbiguous = "regex_ambiguous"
    case regexLowConfidence = "regex_low_confidence"
    case uncertainOrContrastiveText = "uncertain_or_contrastive_text"
    case regexConfident = "regex_confident"

    // MARK: Paraphrase recovery. Unreachable with `paraphraseRecovery` disabled.

    case normalizedRegexFastPath = "normalized_regex_fast_path"
    case breathingNluFastPath = "breathing_nlu_fast_path"
    case stageAnswerFastPath = "stage_answer_fast_path"
    /// The utterance read like a question, a condition, a self-correction, a
    /// negated action, or a report about someone else -- so the fact it appeared
    /// to assert was refused.
    case nonassertiveGuard = "nonassertive_guard"
}

/// What the paraphrase-recovery layers did, for the live diagnostic log and for
/// tests. Nil on every turn that never consulted them.
///
/// It exists because these layers are otherwise invisible: a turn that resolved
/// through a rewrite looks identical to one that matched the raw table, and a turn
/// the guards refused looks identical to one nothing matched. Both distinctions are
/// exactly what you need on a device to answer "why did it not react to that".
public struct RecoveryTrace: Equatable, Sendable {
    /// Names of the non-assertive guards that fired, in a stable order.
    public let guardsFired: [String]
    /// An uncertainty marker from `nlu_slots.json` was present.
    public let hedged: Bool
    /// The rewritten form, when it differs from the original. Never the user's
    /// words of record -- it is only ever fed to the classifier.
    public let normalizedTranscript: String?
    /// Ids of the rewrite rules that changed something.
    public let rewritesApplied: [String]
    /// The intent a guard refused, when one was refused. Keeping it is what lets
    /// the log say 「听成了『没有呼吸』，但那是个疑问句」 instead of going quiet.
    public let refusedIntent: Intent?
    public let refusal: IntentRiskClasses.Refusal?
    /// `StageAnswerScorer`'s score and the phrase that produced it.
    public let stageAnswerScore: Double?
    public let stageAnswerPhrase: String?

    public init(
        guardsFired: [String] = [],
        hedged: Bool = false,
        normalizedTranscript: String? = nil,
        rewritesApplied: [String] = [],
        refusedIntent: Intent? = nil,
        refusal: IntentRiskClasses.Refusal? = nil,
        stageAnswerScore: Double? = nil,
        stageAnswerPhrase: String? = nil
    ) {
        self.guardsFired = guardsFired
        self.hedged = hedged
        self.normalizedTranscript = normalizedTranscript
        self.rewritesApplied = rewritesApplied
        self.refusedIntent = refusedIntent
        self.refusal = refusal
        self.stageAnswerScore = stageAnswerScore
        self.stageAnswerPhrase = stageAnswerPhrase
    }
}

/// Why an escalation that was authorised did not actually reach the model.
public enum NluFallbackReason: String, Equatable, Sendable {
    /// `nluInferenceMode == .cacheOnly` and the cache missed: answer now, correct
    /// on a later turn.
    case cacheMissDeferred = "nlu_cache_miss_deferred"
    /// No local model is wired up. Always the outcome in this package, which has
    /// no runtime by construction.
    case runtimeUnavailable = "nlu_runtime_unavailable"
    /// The on-device model is wired but the per-minute call budget was exhausted
    /// (`NluCoordinator.beginResolve` returned nil). The turn stays
    /// deterministic; the transcript is not re-resolved until the budget window
    /// slides.
    case budgetExceeded = "nlu_budget_exceeded"
    /// The model ran but errored (engine not prewarmed, generation failed, or the
    /// hard timeout fired and the call was cancelled).
    case runtimeFailed = "nlu_runtime_failed"
    /// `PromptTokenGuard` rejected the prompt as longer than the live token
    /// budget, so the model was never called.
    case promptTooLong = "nlu_prompt_too_long"
    /// The model produced text but `NluResponseGuard` rejected it (empty, an
    /// out-of-set label, or the `suspected_cardiac_arrest` red-line).
    case invalid = "nlu_invalid"
}

/// The escalation decision from `shouldEscalateToNlu`.
public struct EscalationDecision: Equatable, Sendable {
    public let escalate: Bool
    public let reason: EscalationReason
}

/// A fully resolved turn.
///
/// Both spellings of the intent are exposed on purpose. `intent` is normalised
/// through `INTENT_ALIASES` and is what conformance comparisons and the reducer
/// consume; `rawIntent` is what the rule or model actually said. The granular
/// names (`normal_breathing_absent`, `breathing_absent`) are legal wire values, so
/// collapsing them at the boundary would destroy information an audit needs while
/// leaving the reducer's view unchanged.
public struct ResolvedIntent: Equatable, Sendable {
    public let intent: Intent?
    public let rawIntent: Intent?
    public let slots: [String: IntentSlot]
    public let confidence: Double
    public let source: IntentSource
    public let needsClarification: Bool
    public let escalated: Bool
    /// Normalised: intent and every candidate run through the alias table.
    public let classification: IntentClassification
    /// Exactly what `FastIntentClassifier.classify` returned, aliases unapplied.
    public let rawClassification: IntentClassification
    public let escalationReason: EscalationReason?
    public let fallbackReason: NluFallbackReason?
    /// What the paraphrase-recovery layers did. Nil unless
    /// `Options.paraphraseRecovery` enabled at least one of them.
    public let recovery: RecoveryTrace?

    /// Memberwise initializer. `IntentResolver.resolve` is the only internal
    /// producer (via its private `result()` helper); this `public init` exists so
    /// the app-target orchestration layer can construct a cached `.gemmaNlu`
    /// resolution to inject as a next-turn hint, since `IntentResolver.resolve`
    /// only ever emits the four original sources.
    ///
    /// `recovery` is last and defaulted so adding it did not break the existing
    /// call sites in the app target.
    public init(
        intent: Intent?,
        rawIntent: Intent?,
        slots: [String: IntentSlot],
        confidence: Double,
        source: IntentSource,
        needsClarification: Bool,
        escalated: Bool,
        classification: IntentClassification,
        rawClassification: IntentClassification,
        escalationReason: EscalationReason?,
        fallbackReason: NluFallbackReason?,
        recovery: RecoveryTrace? = nil
    ) {
        self.intent = intent
        self.rawIntent = rawIntent
        self.slots = slots
        self.confidence = confidence
        self.source = source
        self.needsClarification = needsClarification
        self.escalated = escalated
        self.classification = classification
        self.rawClassification = rawClassification
        self.escalationReason = escalationReason
        self.fallbackReason = fallbackReason
        self.recovery = recovery
    }
}
