import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// The safety-guard layer between the fast regex table and the state machine.
///
/// Port of `src/voice/intentResolver.js`. The Gemma escalation branch is
/// deliberately not ported: it awaits a local model runtime, which is platform
/// code. Everything up to that boundary is here, and the decision of *whether* to
/// escalate (`shouldEscalate`) is ported in full, since that decision is itself a
/// safety property -- it is what keeps a hedged breathing claim from being taken
/// as a CPR trigger.
public enum IntentResolver {

    // MARK: - Configuration

    /// Which paraphrase-recovery layers are live (`docs/iOS_Voice_Robustness_Plan.md`).
    ///
    /// **Every switch defaults to off, and that is a hard requirement rather than
    /// caution.** The 73 `intent_routing` conformance cases are generated from
    /// `src/voice/intentResolver.js`, which has none of these layers; a default-on
    /// switch would turn the corpus red and the corpus is the only thing pinning this
    /// port to the JS truth source. The app target opts in
    /// (`ParaphraseRecovery.enabled`), which doubles as the on-device A/B switch.
    ///
    /// Four switches rather than one because the changes point in opposite
    /// directions: `guardsEnabled` **narrows** what gets committed (it refuses
    /// questions and conditionals that today become clinical facts) while the other
    /// three **widen** recall. Shipping the narrowing half alone must be possible.
    public struct ParaphraseRecovery: Sendable, Equatable {
        /// L0 rewrites: re-run the regex table on the normalised transcript.
        public var normalizationEnabled: Bool
        /// L0 guards: refuse a fact the utterance did not actually assert.
        public var guardsEnabled: Bool
        /// L2: consult `BreathingNluClassifier` at S3 on a regex miss.
        public var breathingNluEnabled: Bool
        /// L1: score the utterance against the stage's closed answer set.
        public var stageAnswersEnabled: Bool

        public init(
            normalizationEnabled: Bool = false,
            guardsEnabled: Bool = false,
            breathingNluEnabled: Bool = false,
            stageAnswersEnabled: Bool = false
        ) {
            self.normalizationEnabled = normalizationEnabled
            self.guardsEnabled = guardsEnabled
            self.breathingNluEnabled = breathingNluEnabled
            self.stageAnswersEnabled = stageAnswersEnabled
        }

        /// Today's behaviour, byte for byte. The default.
        public static let disabled = ParaphraseRecovery()

        public static let enabled = ParaphraseRecovery(
            normalizationEnabled: true,
            guardsEnabled: true,
            breathingNluEnabled: true,
            stageAnswersEnabled: true
        )

        /// Competition build posture: retain text normalization, assertion
        /// guards and the narrow breathing classifier, but leave fuzzy stage
        /// paraphrases to the auditable Gemma stage policy. This is what makes
        /// the fixed showcase wording prove an actual model pass instead of a
        /// recently expanded synonym table.
        public static let gemmaDemo = ParaphraseRecovery(
            normalizationEnabled: true,
            guardsEnabled: true,
            breathingNluEnabled: true,
            stageAnswersEnabled: false
        )

        var isAnyEnabled: Bool {
            normalizationEnabled || guardsEnabled || breathingNluEnabled || stageAnswersEnabled
        }
    }

    public struct Options: Sendable {
        /// Mirrors the `INTENT_NLU` env flag. When false the resolver never
        /// escalates and reports `source == .regex`.
        public var intentNluEnabled: Bool
        /// Defer to a background NLU pass instead of blocking the turn.
        public var cacheOnlyInference: Bool
        /// Below this the regex answer is not trusted on its own.
        public var regexConfidenceFloor: Double
        /// Stages where the model is permitted to run at all. Sourced from
        /// `nlu_slots.json` so the prompt, validator, and gate share one config.
        public var nluEligibleStages: Set<AgentStage>
        /// Stages where the phonetic net may fire (`phonetic_intents.json`).
        public var phoneticStages: Set<AgentStage>?
        /// The paraphrase-recovery stack. `.disabled` unless the caller says otherwise.
        public var paraphraseRecovery: ParaphraseRecovery

        public static let defaultRegexConfidenceFloor = 0.85

        public init(
            intentNluEnabled: Bool = false,
            cacheOnlyInference: Bool = false,
            regexConfidenceFloor: Double = Options.defaultRegexConfidenceFloor,
            nluEligibleStages: Set<AgentStage>? = nil,
            phoneticStages: Set<AgentStage>? = nil,
            paraphraseRecovery: ParaphraseRecovery = .disabled
        ) {
            self.intentNluEnabled = intentNluEnabled
            self.cacheOnlyInference = cacheOnlyInference
            // `positiveNumber` in the JS rejects zero and negatives and clamps to 1,
            // falling through to the 0.85 default -- not to zero, which would make
            // every regex answer confident.
            self.regexConfidenceFloor = regexConfidenceFloor > 0
                ? min(1, regexConfidenceFloor)
                : Options.defaultRegexConfidenceFloor
            self.nluEligibleStages = nluEligibleStages ?? IntentResolver.defaultNluEligibleStages
            self.phoneticStages = phoneticStages
            self.paraphraseRecovery = paraphraseRecovery
        }
    }

    /// Stages with `enabled != false` in `nlu_slots.json`, read once.
    ///
    /// `getNluStageConfig` synthesises `{ enabled: false }` for a stage with no
    /// entry, so a stage missing from the file is ineligible -- fail closed.
    public static let defaultNluEligibleStages: Set<AgentStage> = {
        let knowledge = KnowledgeBaseLoader.shared
        return Set(AgentStage.allCases.filter { stage in
            guard let config = knowledge.nluStageConfig(stage: stage) else { return false }
            return config["enabled"]?.boolValue != false
        })
    }()

    // MARK: - Guards

    static let uncertainty = RegexRule.compile(RoutingPatternSource.uncertainty, ignoreCase: true)
    static let contrastiveNegation = RegexRule.compile(
        RoutingPatternSource.contrastiveNegation, ignoreCase: true
    )
    /// Polar-question detector. Not case-insensitive in the JS, and it does not
    /// matter -- every alternative is CJK.
    static let polarQuestion = RegexRule.compile(
        RoutingPatternSource.polarQuestion, ignoreCase: false
    )
    static let clearUnresponsive = RegexRule.compile(
        RoutingPatternSource.clearUnresponsive, ignoreCase: true
    )
    static let clearNoBreathing = RegexRule.compile(
        RoutingPatternSource.clearNoBreathing, ignoreCase: true
    )

    /// The one intent the polar-question guard may downgrade.
    ///
    /// Only `no_normal_breathing` is on this list, and the omission of
    /// `agonal_breathing` is deliberate rather than an oversight. "\u{6709}\u{6CA1}\u{6709}\u{547C}\u{5438}"
    /// (does he have breathing?) contains "\u{6CA1}\u{6709}\u{547C}\u{5438}" (no breathing)
    /// as a substring, so a question can masquerade as an assertion of absence.
    /// Agonal breathing has no such trap -- it is reported through concrete
    /// observations like "\u{5076}\u{5C14}\u{5598}\u{4E00}\u{4E0B}" -- and downgrading it
    /// would delay CPR on a textbook arrest presentation.
    public static let highRiskBreathingIntents: Set<Intent> = [.noNormalBreathing]

    /// Stages where the readiness fast path is consulted.
    static let cprControlStages: Set<AgentStage> = [
        .s5CallEmergency, .s6CprReady, .s7CprLoop, .s8Assistance,
        .monitorResponse, .monitorBreathing,
    ]

    // MARK: - Public API

    /// Port of `resolveUserIntent`, minus the model call.
    ///
    /// The order of the three fast paths matters. The flow fast path runs first and
    /// is never escalated: at S6 "\u{51C6}\u{5907}\u{597D}\u{4E86}" must flip S6 -> S7 with
    /// zero model wait. The phonetic net runs only on a regex miss with no flow
    /// hit, so it can never override a confident regex intent. The uncertainty
    /// downgrade applies last, and only to the classification result.
    public static func resolve(
        transcript: String,
        stage: AgentStage = .s0Init,
        options: Options = Options(),
        classification providedClassification: IntentClassification? = nil
    ) -> ResolvedIntent {
        let text = transcript.jsTrimmed
        let rawClassification: IntentClassification = FastIntentClassifier.isResponseCheckQuestion(text)
            ? .none
            : (providedClassification ?? FastIntentClassifier.classify(text))
        let classification = normalize(rawClassification)

        // `continue_cpr` is re-examined because the readiness phrasings are a
        // superset of the rule's: the rule catches "\u{5F00}\u{59CB}\u{5427}", the fast
        // path also catches "\u{6211}\u{4EEC}\u{597D}\u{4E86}", and the S5/S6 short-ack form.
        let flowIntent: Intent? = (classification.intent == nil
            || classification.intent == .init("continue_cpr"))
            ? flowProgressIntent(text: text, stage: stage)
            : nil

        let phoneticMatch: PhoneticIntentMatcher.Match? = (classification.intent == nil && flowIntent == nil)
            ? PhoneticIntentMatcher.shared.resolve(transcript: text, stage: stage, allowedStages: options.phoneticStages)
            : nil

        let uncertainBreathing = flowIntent == nil
            && isUncertainBreathingClaim(text: text, intent: classification.intent)

        // The raw intent is only meaningful when the classification survives to the
        // end: a flow or phonetic hit replaces it outright.
        var rawIntent: Intent?
        var effectiveIntent: Intent?
        if let flowIntent {
            rawIntent = flowIntent
            effectiveIntent = flowIntent
        } else if let phoneticMatch {
            rawIntent = phoneticMatch.intent
            effectiveIntent = phoneticMatch.intent
        } else if uncertainBreathing {
            rawIntent = .clarifyBreathing
            effectiveIntent = .clarifyBreathing
        } else {
            rawIntent = rawClassification.intent
            effectiveIntent = classification.intent
        }

        var baseConfidence: Double = if flowIntent != nil {
            0.9
        } else if let phoneticMatch {
            phoneticMatch.score
        } else {
            classification.score
        }

        var source: IntentSource = if flowIntent != nil {
            .ruleFlowFastPath
        } else if phoneticMatch != nil {
            .phoneticFuzzy
        } else if options.intentNluEnabled {
            .stt
        } else {
            .regex
        }

        // The paraphrase-recovery stack. `overrideReason` is nil whenever it changed
        // nothing, which is what leaves the escalation path below byte-identical to
        // the JS for every conformance case.
        var overrideReason: EscalationReason?
        var recovery: RecoveryTrace?
        var recoveryClarification: Bool?
        if options.paraphraseRecovery.isAnyEnabled {
            let outcome = recover(
                text: text,
                stage: stage,
                options: options,
                intent: effectiveIntent,
                rawIntent: rawIntent,
                confidence: baseConfidence
            )
            if let changed = outcome.change {
                effectiveIntent = changed.intent
                rawIntent = changed.rawIntent
                baseConfidence = changed.confidence
                source = changed.source
                overrideReason = changed.reason
                recoveryClarification = changed.needsClarification
            }
            recovery = outcome.trace
        }

        let slots = slotsFromIntent(effectiveIntent, confidence: baseConfidence)
        // A recovered turn states its own answer: L1 committing `ask_next_step` for a
        // question the guard refused is not a turn that still needs clarifying, while
        // the refusal fallback is one even though it carries `clarify_breathing`.
        let needsClarification = recoveryClarification
            ?? (uncertainBreathing || effectiveIntent == nil)

        func result(
            escalated: Bool,
            reason: EscalationReason?,
            fallback: NluFallbackReason? = nil
        ) -> ResolvedIntent {
            ResolvedIntent(
                intent: IntentAliases.normalize(effectiveIntent),
                rawIntent: rawIntent,
                slots: slots,
                confidence: clampConfidence(baseConfidence),
                source: source,
                needsClarification: needsClarification,
                escalated: escalated,
                classification: classification,
                rawClassification: rawClassification,
                escalationReason: reason,
                fallbackReason: fallback,
                recovery: recovery
            )
        }

        if let overrideReason {
            return result(escalated: false, reason: overrideReason)
        }
        if flowIntent != nil {
            return result(escalated: false, reason: .flowFastPath)
        }
        if phoneticMatch != nil {
            return result(escalated: false, reason: .phoneticFuzzyFastPath)
        }

        let escalation = shouldEscalate(
            transcript: text, stage: stage, classification: classification, options: options
        )
        guard escalation.escalate else {
            return result(escalated: false, reason: escalation.reason)
        }

        // Past this point the JS would call the model. This package has no runtime
        // by construction, so the two reachable outcomes are the deferral and the
        // unavailable-runtime fallback -- both of which return the regex answer.
        return result(
            escalated: true,
            reason: escalation.reason,
            fallback: options.cacheOnlyInference ? .cacheMissDeferred : .runtimeUnavailable
        )
    }

    /// Port of `shouldEscalateToNlu`.
    ///
    /// The gate order is itself the contract. `uncertain_breathing_claim` is tested
    /// before the regex-miss and confidence checks so a hedged CPR trigger reaches
    /// the model even when the regex was nominally confident about it.
    public static func shouldEscalate(
        transcript: String,
        stage: AgentStage = .s0Init,
        classification: IntentClassification? = nil,
        options: Options = Options()
    ) -> EscalationDecision {
        let text = transcript.jsTrimmed
        if FastIntentClassifier.isResponseCheckQuestion(text) {
            return EscalationDecision(escalate: false, reason: .responseCheckQuestion)
        }

        let normalized = normalize(classification ?? FastIntentClassifier.classify(text))

        if !options.intentNluEnabled {
            return EscalationDecision(escalate: false, reason: .nluDisabled)
        }
        if !options.nluEligibleStages.contains(stage) {
            return EscalationDecision(escalate: false, reason: .stageFastPath)
        }
        if text.isEmpty {
            return EscalationDecision(escalate: false, reason: .emptyTranscript)
        }
        if isUncertainBreathingClaim(text: text, intent: normalized.intent) {
            return EscalationDecision(escalate: true, reason: .uncertainBreathingClaim)
        }
        guard let intent = normalized.intent else {
            return EscalationDecision(escalate: true, reason: .regexMiss)
        }
        if isAmbiguous(normalized), !isClearNegatedObservation(text: text, intent: intent) {
            return EscalationDecision(escalate: true, reason: .regexAmbiguous)
        }
        if normalized.score < options.regexConfidenceFloor {
            return EscalationDecision(escalate: true, reason: .regexLowConfidence)
        }
        if uncertainty.matches(text) || contrastiveNegation.matches(text) {
            return EscalationDecision(escalate: true, reason: .uncertainOrContrastiveText)
        }
        return EscalationDecision(escalate: false, reason: .regexConfident)
    }

    /// Port of `isUncertainBreathingClaim`.
    ///
    /// Guards the substring trap: "\u{6211}\u{770B}\u{4E0D}\u{592A}\u{6E05}\u{695A}\u{4ED6}\u{6709}\u{6CA1}\u{6709}\u{547C}\u{5438}"
    /// ("I can't quite see whether he's breathing") contains "\u{6CA1}\u{6709}\u{547C}\u{5438}"
    /// and would otherwise become a confident CPR trigger. The intent is checked
    /// **after** alias normalisation, so the granular `breathing_absent` and
    /// `normal_breathing_absent` are covered by the single canonical entry.
    public static func isUncertainBreathingClaim(text: String, intent: Intent?) -> Bool {
        guard let normalized = IntentAliases.normalize(intent),
              highRiskBreathingIntents.contains(normalized) else { return false }
        return uncertainty.matches(text)
            || polarQuestion.matches(text)
            || contrastiveNegation.matches(text)
    }

    /// Port of `isAmbiguousClassification`.
    ///
    /// Two different intents within 0.05 of each other means the regex table did
    /// not really decide. Because every rule scores 0.9 the margin is always
    /// exactly 0, so in practice **any** two-intent collision is ambiguous --
    /// "\u{8981}\u{4E0D}\u{8981}\u{6253}120" among them. That is why the rule ordering
    /// still has to be right: the escalation only fires when the NLU is enabled,
    /// and `intent` is already committed by then.
    public static func isAmbiguous(_ classification: IntentClassification) -> Bool {
        let candidates = classification.candidates
        guard candidates.count >= 2 else { return false }
        let best = candidates[0]
        let next = candidates[1]
        // `Math.abs(a - b) <= 0.05` in binary floating point: 0.9 - 0.85 is
        // 0.050000000000000044 and does NOT satisfy it, while 0.35 - 0.3 is
        // 0.04999999999999999 and does. Swift Doubles reproduce both, so the
        // comparison is written the same way rather than nudged to a tolerance.
        return best.intent != next.intent && abs(best.score - next.score) <= 0.05
    }

    /// Port of `isClearNegatedObservation`: an unambiguous negation is allowed to
    /// win a tie without going to the model.
    static func isClearNegatedObservation(text: String, intent: Intent) -> Bool {
        if FastIntentClassifier.isResponseCheckQuestion(text) { return false }
        if intent == .patientUnresponsive { return clearUnresponsive.matches(text) }
        if intent == .noNormalBreathing { return clearNoBreathing.matches(text) }
        return false
    }

    /// Port of `slotsFromIntent`. Applied to the normalised intent, so the granular
    /// breathing names produce the same slots as their canonical forms.
    ///
    /// Note `agonal_breathing` writes **two** slots: agonal breathing is not normal
    /// breathing, and the reducer needs both facts to fire the CPR start rule.
    public static func slotsFromIntent(_ intent: Intent?, confidence: Double) -> [String: IntentSlot] {
        let score = clampConfidence(confidence)
        guard let normalized = IntentAliases.normalize(intent) else { return [:] }
        switch normalized {
        case .init("scene_safe"):
            return ["scene_safe": IntentSlot(value: .known(true), confidence: score)]
        case .init("scene_unsafe"):
            return ["scene_safe": IntentSlot(value: .known(false), confidence: score)]
        case .patientUnresponsive:
            return ["responsive": IntentSlot(value: .known(false), confidence: score)]
        case .patientResponsive:
            return ["responsive": IntentSlot(value: .known(true), confidence: score)]
        case .normalBreathing:
            return ["normal_breathing": IntentSlot(value: .known(true), confidence: score)]
        case .noNormalBreathing:
            return ["normal_breathing": IntentSlot(value: .known(false), confidence: score)]
        case .agonalBreathing:
            return [
                "agonal_breathing": IntentSlot(value: .known(true), confidence: score),
                "normal_breathing": IntentSlot(value: .known(false), confidence: score),
            ]
        default:
            return [:]
        }
    }

    // MARK: - Normalisation

    /// Port of `normalizeClassification`: aliases the top intent and every
    /// candidate, and clamps scores into [0, 1].
    public static func normalize(_ classification: IntentClassification) -> IntentClassification {
        IntentClassification(
            intent: IntentAliases.normalize(classification.intent),
            score: clampConfidence(classification.score),
            candidates: classification.candidates.map { candidate in
                IntentCandidate(
                    intent: IntentAliases.normalize(candidate.intent) ?? candidate.intent,
                    score: clampConfidence(candidate.score),
                    ruleIndex: candidate.ruleIndex
                )
            }
        )
    }

    static func clampConfidence(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }
}
