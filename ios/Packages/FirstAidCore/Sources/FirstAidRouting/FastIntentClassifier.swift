import Foundation
import FirstAidDomain

/// One rule's vote, mirroring an entry in the `candidates` array that
/// `classifyIntent` returns.
public struct IntentCandidate: Equatable, Sendable, Codable {
    public let intent: Intent
    public let score: Double
    /// Position in the rule table. Serialised as `rule_index`, and load-bearing:
    /// it is the tie-break that decides ordering-sensitive collisions.
    public let ruleIndex: Int

    public init(intent: Intent, score: Double, ruleIndex: Int) {
        self.intent = intent
        self.score = score
        self.ruleIndex = ruleIndex
    }

    enum CodingKeys: String, CodingKey {
        case intent
        case score
        case ruleIndex = "rule_index"
    }
}

/// The result of the fast regex pass: `{ intent, score, candidates }`.
public struct IntentClassification: Equatable, Sendable {
    /// nil where the JS returns `null` -- no rule matched, or the transcript was
    /// suppressed as a response-check question.
    public let intent: Intent?
    public let score: Double
    public let candidates: [IntentCandidate]

    public static let none = IntentClassification(intent: nil, score: 0, candidates: [])

    public init(intent: Intent?, score: Double, candidates: [IntentCandidate]) {
        self.intent = intent
        self.score = score
        self.candidates = candidates
    }
}

/// The ordered regex table from `src/voice/stt.js`, and `classifyIntent`.
///
/// Only the pure classification half of that module is ported. The sherpa-onnx
/// subprocess machinery around it (`transcribeInput`, `resolveSttPlan`,
/// `buildSttInvocation`) is platform code and has no place in a dependency-free
/// package.
public enum FastIntentClassifier {

    /// Every rule scores 0.9.
    ///
    /// `normalizeIntentRuleScore` in stt.js reads `rule.score`, which no rule in the
    /// table actually sets, so every rule falls through to the 0.9 default. Keeping
    /// the constant rather than a per-rule field documents that the score is uniform
    /// -- which is exactly why `rule_index` is the only real discriminator, and why
    /// the declaration order below is a safety property.
    static let defaultRuleScore = 0.9

    /// The rule table, in evaluation order.
    ///
    /// **Order is a safety property, not a formatting choice.** Every rule carries
    /// the same score, so `classifyIntent`'s sort is stable only through the
    /// `rule_index` tie-break, and the first entry that matches wins any collision.
    /// Two positions here have been live bugs in the Kotlin port:
    ///
    /// - `askEmergencyCall` **before** `emergencyCalled`. "\u{8981}\u{4E0D}\u{8981}\u{6253}120"
    ///   (should we call 120?) matches both. If `emergency_called` won, a question
    ///   would be recorded as a placed call and the state machine would advance
    ///   S5 -> S6 with nobody having dialled.
    /// - `patientRecovered` / `signsOfLife` **after** the responsive and breathing
    ///   rules. They own only genuinely new ROSC wording; shared phrases such as
    ///   "\u{9192}\u{4E86}" and "\u{6709}\u{53CD}\u{5E94}\u{4E86}" must still resolve to
    ///   `patient_responsive`.
    ///
    /// The coach-feedback rules sit last for the same reason: `compressionsReported`
    /// must not steal `continue_cpr` phrasings, and `stepDone` must not claim
    /// "\u{51C6}\u{5907}\u{597D}\u{4E86}" -- which is what its negative lookbehind is for.
    static let rules: [RegexRule] = [
        RegexRule(.init("scene_unsafe"), RoutingPatternSource.sceneUnsafe),
        RegexRule(.init("scene_safe"), RoutingPatternSource.sceneSafe),
        RegexRule(.patientUnresponsive, RoutingPatternSource.patientUnresponsive),
        RegexRule(.patientResponsive, RoutingPatternSource.patientResponsive),
        RegexRule(.agonalBreathing, RoutingPatternSource.agonalBreathing),
        RegexRule(.noNormalBreathing, RoutingPatternSource.noNormalBreathing),
        RegexRule(.normalBreathing, RoutingPatternSource.normalBreathing),
        RegexRule(.patientRecovered, RoutingPatternSource.patientRecovered, ignoreCase: false),
        RegexRule(.signsOfLife, RoutingPatternSource.signsOfLife, ignoreCase: false),
        RegexRule(.init("ask_cpr_quality"), RoutingPatternSource.askCprQuality),
        RegexRule(.init("ask_can_stop"), RoutingPatternSource.askCanStop),
        RegexRule(.aedAvailable, RoutingPatternSource.aedAvailable),
        RegexRule(.init("ask_aed_cpr_alternation"), RoutingPatternSource.askAedCprAlternation),
        RegexRule(.askAedHelp, RoutingPatternSource.askAedHelp),
        RegexRule(.askNextStep, RoutingPatternSource.askNextStep),
        RegexRule(.askEmergencyCall, RoutingPatternSource.askEmergencyCall),
        RegexRule(.emergencyCalled, RoutingPatternSource.emergencyCalled),
        RegexRule(.init("continue_cpr"), RoutingPatternSource.continueCpr),
        RegexRule(.paramedicsArrived, RoutingPatternSource.paramedicsArrived),
        RegexRule(.compressionsReported, RoutingPatternSource.compressionsReported, ignoreCase: false),
        RegexRule(.stepDone, RoutingPatternSource.stepDone, ignoreCase: false),
    ]

    static let responseCheckQuestion = RegexRule.compile(
        RoutingPatternSource.responseCheckQuestion, ignoreCase: true
    )
    static let paramedicsSubject = RegexRule.compile(
        RoutingPatternSource.paramedicsSubject, ignoreCase: true
    )
    static let paramedicsNegated = RegexRule.compile(
        RoutingPatternSource.paramedicsNegatedOrHypothetical, ignoreCase: true
    )

    /// Port of `classifyIntent`.
    ///
    /// Collects every matching rule, drops `paramedics_arrived` when the arrival is
    /// negated or hypothetical, then sorts by score descending and `rule_index`
    /// ascending. Because all scores are equal, that sort reduces to "lowest
    /// rule_index wins", which is why the rule table's order is the real contract.
    public static func classify(_ transcript: String) -> IntentClassification {
        let text = transcript.jsTrimmed
        guard !text.isEmpty else { return .none }
        guard !isResponseCheckQuestion(text) else { return .none }

        var candidates: [IntentCandidate] = []
        for (index, rule) in rules.enumerated() where rule.regex.matches(text) {
            candidates.append(
                IntentCandidate(intent: rule.intent, score: defaultRuleScore, ruleIndex: index)
            )
        }

        // "\u{6551}\u{62A4}\u{8F66}\u{8FD8}\u{6CA1}\u{5230}" (the ambulance has NOT arrived yet)
        // matches the paramedics rule on the subject alone. Filtering the candidate out
        // rather than suppressing the whole classification is deliberate: another rule
        // in the same utterance may still legitimately win.
        let ranked = isParamedicsArrivalNegatedOrHypothetical(text)
            ? candidates.filter { $0.intent != .paramedicsArrived }
            : candidates

        // Already ordered by rule_index from the loop, and every score is equal, so
        // the JS comparator is a no-op over this array. Sorting anyway keeps the
        // behaviour correct if a rule ever does set a non-default score.
        let sorted = ranked.sorted { left, right in
            if left.score != right.score { return left.score > right.score }
            return left.ruleIndex < right.ruleIndex
        }

        guard let best = sorted.first else {
            return IntentClassification(intent: nil, score: 0, candidates: sorted)
        }
        return IntentClassification(intent: best.intent, score: best.score, candidates: sorted)
    }

    /// Port of `inferIntent`.
    public static func inferIntent(_ transcript: String) -> Intent? {
        classify(transcript).intent
    }

    /// Port of `isResponseCheckQuestion`.
    ///
    /// The coach asking "\u{6709}\u{6CA1}\u{6709}\u{53CD}\u{5E94}" is the agent's own
    /// prompt echoed back through the microphone, not the rescuer reporting a fact.
    /// Treating it as `patient_unresponsive` would let the app answer its own question.
    public static func isResponseCheckQuestion(_ transcript: String) -> Bool {
        responseCheckQuestion.matches(transcript.jsTrimmed)
    }

    /// Port of `isParamedicsArrivalNegatedOrHypothetical`.
    ///
    /// Two gates over the whitespace-stripped text: an EMS subject must be present,
    /// and the phrasing must be a negation ("\u{8FD8}\u{6CA1}\u{5230}"), a
    /// before-arrival hypothetical ("\u{5230}\u{4E4B}\u{524D}"), or an en-route
    /// report ("\u{5728}\u{8DEF}\u{4E0A}").
    ///
    /// Note the JS does **not** lowercase here even though the negation pattern is
    /// case-insensitive and the Kotlin port calls `.lowercase()` first. The
    /// difference is unobservable: both patterns are already case-insensitive and
    /// the Latin alternatives are the only case-bearing content.
    public static func isParamedicsArrivalNegatedOrHypothetical(_ text: String) -> Bool {
        let compact = text.jsTrimmed.whitespaceStripped
        guard paramedicsSubject.matches(compact) else { return false }
        return paramedicsNegated.matches(compact)
    }
}
