import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// A breathing-only NLU resolution: `{ intent, confidence, needsClarification }`.
public struct BreathingNluResolution: Equatable, Sendable {
    public let intent: Intent
    public let confidence: Double
    public let needsClarification: Bool

    /// The alias-normalised intent. `normal_breathing_absent` and
    /// `normal_breathing_present` are legal wire values here -- `nlu_slots.json`
    /// lists both under `S3_CHECK_BREATHING` -- so the granular form is preserved in
    /// `intent` and the folded form exposed separately.
    public var normalizedIntent: Intent {
        IntentAliases.normalize(intent) ?? intent
    }
}

/// Rule-based breathing NLU for `S3_CHECK_BREATHING`.
///
/// Ported from `RuleBasedBreathingNluClassifier` in `EdgeTinyNluResolver.kt`, which
/// is its only specification -- there is no JavaScript implementation. The sibling
/// `TfliteBreathingNluClassifier` is intentionally not ported: that model was never
/// generated and the shipping Android app runs the rule version.
///
/// **The seven rules are evaluated in order, first match wins, and the order is a
/// safety property.** Two positions in particular:
///
/// - `absentNormal` **before** `presentNormal`. "\u{6CA1}\u{6B63}\u{5E38}\u{547C}\u{5438}"
///   (no normal breathing) contains "\u{6B63}\u{5E38}\u{547C}\u{5438}" (normal breathing)
///   as a substring. Backwards, the app reads "no normal breathing" as "has normal
///   breathing", concludes the patient is fine, and **CPR never starts**.
///   `EdgeTinyNluResolverTest.negatedNormalBreathingIsNoNormalBreathingNotNormal`
///   is the regression test for exactly this.
/// - `question` **before every statement**. "\u{6709}\u{547C}\u{5438}\u{5417}" (is he
///   breathing?) must be a request for clarification, not an assertion that he is.
public struct BreathingNluClassifier: Sendable {

    /// One rule: a pattern plus the resolution it produces.
    struct Rule: Sendable {
        let regex: NSRegularExpression
        let intent: Intent
        let confidence: Double
        let needsClarification: Bool
        /// The question rule matches against the whitespace-stripped text; the rest
        /// match the trimmed text. Faithful to the Kotlin, which only builds
        /// `compact` for `BREATHING_QUESTION_PATTERN`.
        let usesCompactText: Bool
    }

    /// The rule chain. Reordering this changes medical behaviour -- see the type
    /// documentation before touching it.
    static let rules: [Rule] = [
        Rule(
            regex: RegexRule.compile(RoutingPatternSource.breathingQuestionPattern, ignoreCase: true),
            intent: .clarifyBreathing, confidence: 0.42, needsClarification: true,
            usesCompactText: true
        ),
        // Ahead of the absent rules: agonal breathing is a *specific* finding that
        // also reads as abnormal. "\u{53EA}\u{662F}\u{5076}\u{5C14}\u{5598}\u{4E00}\u{4E0B}"
        // must not be flattened into a generic no_normal_breathing, because the
        // handover report and the coaching script differ.
        Rule(
            regex: RegexRule.compile(RoutingPatternSource.agonalPattern, ignoreCase: true),
            intent: .agonalBreathing, confidence: 0.91, needsClarification: false,
            usesCompactText: false
        ),
        Rule(
            regex: RegexRule.compile(RoutingPatternSource.absentNormalPattern, ignoreCase: true),
            intent: .noNormalBreathing, confidence: 0.88, needsClarification: false,
            usesCompactText: false
        ),
        Rule(
            regex: RegexRule.compile(RoutingPatternSource.absentMovementPattern, ignoreCase: true),
            intent: .normalBreathingAbsent, confidence: 0.86, needsClarification: false,
            usesCompactText: false
        ),
        Rule(
            regex: RegexRule.compile(RoutingPatternSource.presentNormalPattern, ignoreCase: true),
            intent: .normalBreathing, confidence: 0.88, needsClarification: false,
            usesCompactText: false
        ),
        Rule(
            regex: RegexRule.compile(RoutingPatternSource.presentMovementPattern, ignoreCase: true),
            intent: .normalBreathingPresent, confidence: 0.84, needsClarification: false,
            usesCompactText: false
        ),
        // Last: an uncertainty marker is only a clarification signal once no
        // concrete observation has been recognised.
        Rule(
            regex: RegexRule.compile(RoutingPatternSource.uncertainPattern, ignoreCase: true),
            intent: .clarifyBreathing, confidence: 0.45, needsClarification: true,
            usesCompactText: false
        ),
    ]

    public init() {}

    /// Port of `RuleBasedBreathingNluClassifier.classify`. Stage-agnostic; use
    /// `resolve(transcript:stage:)` for the gated entry point.
    public func classify(_ transcript: String) -> BreathingNluResolution? {
        let text = transcript.jsTrimmed
        guard !text.isEmpty else { return nil }
        let compact = text.whitespaceStripped

        for rule in Self.rules where rule.regex.matches(rule.usesCompactText ? compact : text) {
            return BreathingNluResolution(
                intent: rule.intent,
                confidence: rule.confidence,
                needsClarification: rule.needsClarification
            )
        }
        return nil
    }

    /// Port of `EdgeTinyNluResolver.resolveIntent`: the stage policy gate wrapped
    /// around the classifier.
    ///
    /// A stage with no baked policy declines outright, and a classified intent
    /// outside the stage's allow list is dropped. That second check is what makes
    /// `suspected_cardiac_arrest` unreachable from this path: the arrest decision
    /// belongs to the state machine's CPR start rule, which weighs responsiveness
    /// and breathing together. An NLU that could name it would be diagnosing.
    public func resolve(
        transcript: String,
        stage: AgentStage,
        knowledge: KnowledgeBase = KnowledgeBaseLoader.shared
    ) -> BreathingNluResolution? {
        let allowed = Self.allowedIntents(stage: stage, knowledge: knowledge)
        guard !allowed.isEmpty else { return nil }
        guard let resolution = classify(transcript) else { return nil }
        let intent = resolution.intent.rawValue.jsTrimmed
        guard !intent.isEmpty, allowed.contains(intent) else { return nil }
        return resolution
    }

    /// The stage policy.
    ///
    /// `EdgeNluPolicy` in EdgeGemmaAgent.kt hardcodes the S3 table; the same list is
    /// in `knowledge/nlu_slots.json`, which is already loaded here, so this reads
    /// the knowledge base instead of duplicating the constant. Deliberately narrower
    /// than the Kotlin in one respect: Kotlin bakes in *only* S3, while the
    /// knowledge file also has entries for S1/S2/S4-S8. Restricting to the breathing
    /// vocabulary keeps the classifier from answering at a stage where its patterns
    /// were never validated.
    static func allowedIntents(stage: AgentStage, knowledge: KnowledgeBase) -> Set<String> {
        guard stage == .s3CheckBreathing else { return [] }
        return Set(knowledge.nluAllowedIntents(stage: stage))
    }
}
