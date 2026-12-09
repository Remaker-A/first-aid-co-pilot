import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// L1 of the paraphrase-recovery stack: score the utterance against the closed set
/// of answers the coach's *current question* admits.
///
/// Loaded from `knowledge/stage_answers.json`; the reference implementation the
/// thresholds were measured against is `scripts/parity/l1Scorer.mjs`.
///
/// ## Why a stage-scoped scorer instead of more regex
///
/// The fast table is one flat list of 21 rules evaluated in declaration order,
/// every rule scoring 0.9, so `rule_index` is the only discriminator. That makes it
/// *dangerous to extend*: every new alternative can steal an utterance from a rule
/// below it, and two of those collisions have already shipped as live bugs
/// (`ask_emergency_call` versus `emergency_called`, and the ROSC pair versus
/// `patient_responsive`). Adding the twenty colloquial forms of 「没有反应」 to that
/// list means twenty new chances to reorder something load-bearing.
///
/// Scoping by stage removes the collision class entirely. At S3 the coach has just
/// asked one specific question and the answer space is four items; a candidate
/// scored only against those four cannot steal anything from S7. It also lets the
/// risk tiers differ, which a single 0.85 floor cannot express: a false
/// `ask_can_stop` costs one extra correct safety sentence, a false
/// `no_normal_breathing` costs chest compressions on a breathing patient.
///
/// ## Ordering contract
///
/// `answers` is a JSON array and its order is load-bearing: it breaks score ties,
/// and it is authored so the clinically safer intent is scored first. At S3
/// `normal_breathing` precedes both absent readings, and `agonal_breathing`
/// precedes `no_normal_breathing` -- the same ordering rationale
/// `BreathingNluClassifier` documents for its rule chain.
public struct StageAnswerScorer: Sendable {

    public struct Scoring: Sendable, Equatable {
        public let bigramWeight: Double
        public let unigramWeight: Double
        /// An anti-phrase at or above this **vetoes** the intent outright. Not a
        /// penalty: 「他有没有呼吸？」 must not be able to out-score its way past
        /// the polarity check.
        public let antiVetoThreshold: Double
        public let minTextChars: Int
        public let maxTextChars: Int

        static let fallback = Scoring(
            bigramWeight: 0.7, unigramWeight: 0.3,
            antiVetoThreshold: 0.8, minTextChars: 2, maxTextChars: 60
        )
    }

    /// One candidate answer with its evidence, for the log and for tests.
    public struct Candidate: Equatable, Sendable {
        public let intent: Intent
        /// Position in the stage's `answers` array. The tie-break.
        public let index: Int
        public let score: Double
        /// The phrase that produced `score`, nil when nothing matched.
        public let matchedPhrase: String?
        /// Set when an anti-phrase vetoed this intent.
        public let vetoedBy: String?

        public var isVetoed: Bool { vetoedBy != nil }
    }

    /// The adopted answer.
    public struct Match: Equatable, Sendable {
        public let intent: Intent
        public let score: Double
        public let threshold: Double
        public let riskClass: String
        public let matchedPhrase: String?
    }

    struct Answer {
        let intent: Intent
        let phrases: [String]
        let antiPhrases: [String]
    }

    private let scoring: Scoring
    private let answersByStage: [String: [Answer]]
    private let overridableByStage: [String: Set<Intent>]

    public static let shared = StageAnswerScorer()

    public init() {
        self.init(raw: Self.loadRaw())
    }

    init(raw: JSONValue?) {
        guard let raw, raw.objectValue != nil else {
            self.scoring = .fallback
            self.answersByStage = [:]
            self.overridableByStage = [:]
            return
        }

        let rawScoring = raw["scoring"] ?? .object([:])
        self.scoring = Scoring(
            bigramWeight: rawScoring["bigram_weight"]?.doubleValue ?? Scoring.fallback.bigramWeight,
            unigramWeight: rawScoring["unigram_weight"]?.doubleValue ?? Scoring.fallback.unigramWeight,
            antiVetoThreshold: rawScoring["anti_veto_threshold"]?.doubleValue
                ?? Scoring.fallback.antiVetoThreshold,
            minTextChars: rawScoring["min_text_chars"]?.intValue ?? Scoring.fallback.minTextChars,
            maxTextChars: rawScoring["max_text_chars"]?.intValue ?? Scoring.fallback.maxTextChars
        )

        var table: [String: [Answer]] = [:]
        var overridable: [String: Set<Intent>] = [:]
        for (stage, stageConfig) in raw["stages"]?.objectValue ?? [:] {
            let declared = (stageConfig["overridable_intents"]?.arrayValue ?? [])
                .compactMap(\.stringValue)
                .map(Intent.init(_:))
            if !declared.isEmpty { overridable[stage] = Set(declared) }

            let answers: [Answer] = (stageConfig["answers"]?.arrayValue ?? []).compactMap { entry in
                guard let name = entry["intent"]?.stringValue, !name.isEmpty else { return nil }
                let phrases = (entry["phrases"]?.arrayValue ?? []).compactMap(\.stringValue)
                guard !phrases.isEmpty else { return nil }
                return Answer(
                    intent: Intent(name),
                    phrases: phrases,
                    antiPhrases: (entry["anti_phrases"]?.arrayValue ?? []).compactMap(\.stringValue)
                )
            }
            if !answers.isEmpty { table[stage] = answers }
        }
        self.answersByStage = table
        self.overridableByStage = overridable
    }

    public var isAvailable: Bool { !answersByStage.isEmpty }

    /// The stages the table covers. `MONITOR_*` are here but absent from
    /// `nlu_slots.json` -- see `stage_answers.json`'s `truth_source_exceptions`.
    public var coveredStages: Set<String> { Set(answersByStage.keys) }

    /// Every intent this stage's question admits, regardless of score. Read by
    /// `IntentResolver.isPlausible(_:at:)` to spot an answer to a question the
    /// stage never asked.
    public func answerIntents(stage: AgentStage) -> Set<Intent> {
        Set((answersByStage[stage.rawValue] ?? []).map(\.intent))
    }

    /// Intents this stage declares are **not final answers**, so the scorer may
    /// re-decide them. Today only `S6_CPR_READY` declares any.
    ///
    /// Ported from `READINESS_FAST_PATH_OVERRIDABLE_INTENTS` in
    /// `src/voice/service.js`, which neither mobile platform had: that list lives in
    /// the Node *service*, not in `intentResolver.js`, so the conformance corpus
    /// never covered it and both ports silently lost it. The consequence at S6 is
    /// specific and bad -- 「那我按了啊」 lands on `compressions_reported` and
    /// 「手叠好了」 on `step_done`, neither of which writes `cpr_state.started`, so
    /// `stateMachine.js`'s S6 -> S7 test never passes. The coach re-emits the same
    /// line, the throttle blanks it as a repeat, and the rescuer hears nothing.
    public func overridableIntents(stage: AgentStage) -> Set<Intent> {
        overridableByStage[stage.rawValue] ?? []
    }

    // MARK: - Scoring

    /// Every candidate for `stage`, in authored order, with vetoes applied and no
    /// thresholds. Exposed for tests and for the `--sweep` threshold search.
    public func candidates(transcript: String, stage: AgentStage) -> [Candidate] {
        guard let answers = answersByStage[stage.rawValue] else { return [] }
        let folded = Self.fold(transcript)
        guard folded.count >= scoring.minTextChars, folded.count <= scoring.maxTextChars else {
            return []
        }

        return answers.enumerated().map { index, answer in
            let anti = best(answer.antiPhrases, in: folded)
            if anti.score >= scoring.antiVetoThreshold {
                return Candidate(
                    intent: answer.intent, index: index, score: 0,
                    matchedPhrase: nil, vetoedBy: anti.phrase
                )
            }
            let hit = best(answer.phrases, in: folded)
            return Candidate(
                intent: answer.intent, index: index, score: hit.score,
                matchedPhrase: hit.phrase, vetoedBy: nil
            )
        }
    }

    /// The winner: highest score clearing its own risk-tier threshold, ties broken
    /// by authored order. Returns nil when nothing clears, which is the common case
    /// and is not an error -- L3 then asks the rescuer again rather than guessing.
    public func resolve(
        transcript: String,
        stage: AgentStage,
        guardsFired: [String] = [],
        hedged: Bool = false,
        risk: IntentRiskClasses = .shared
    ) -> Match? {
        guard risk.isAvailable else { return nil }
        var winner: Match?
        var winnerIndex = Int.max

        for candidate in candidates(transcript: transcript, stage: stage) where !candidate.isVetoed {
            guard let spec = risk.spec(for: candidate.intent) else { continue }
            guard candidate.score >= spec.threshold else { continue }
            guard
                risk.refusal(for: candidate.intent, guardsFired: guardsFired, hedged: hedged) == nil
            else { continue }

            let better = winner.map { candidate.score > $0.score } ?? true
            let tie = winner.map { candidate.score == $0.score && candidate.index < winnerIndex } ?? false
            if better || tie {
                winner = Match(
                    intent: candidate.intent,
                    score: candidate.score,
                    threshold: spec.threshold,
                    riskClass: spec.name,
                    matchedPhrase: candidate.matchedPhrase
                )
                winnerIndex = candidate.index
            }
        }
        return winner
    }

    private func best(_ phrases: [String], in foldedText: [Character]) -> (score: Double, phrase: String?) {
        var bestScore = 0.0
        var bestPhrase: String?
        for phrase in phrases {
            let value = coverage(of: phrase, in: foldedText)
            if value > bestScore {
                bestScore = value
                bestPhrase = phrase
            }
        }
        return (bestScore, bestPhrase)
    }

    /// How much of `phrase` is present in the text, in [0, 1].
    ///
    /// The denominator is the **phrase's** n-gram set, not the text's: the question
    /// is "does this known answer appear in what they said", so a two-character
    /// answer buried in a long sentence still scores 1.0.
    ///
    /// Bigrams carry word order; unigrams give partial credit for reordering, which
    /// is what makes 「一点反应都没有」 reach 0.767 against the phrase 「没有反应」 --
    /// over the 0.70 `fact_funnel` bar and under the 0.78 `fact_critical` one, which
    /// is exactly the intended asymmetry.
    func coverage(of phrase: String, in foldedText: [Character]) -> Double {
        let p = Self.fold(phrase)
        guard !p.isEmpty else { return 0 }

        let phraseUnigrams = Set(p)
        let unigramCoverage = phraseUnigrams.isEmpty
            ? 0
            : Double(phraseUnigrams.intersection(Set(foldedText)).count) / Double(phraseUnigrams.count)

        // A one-character phrase has no bigrams, so the bigram term has nothing to
        // say about it -- the score is its unigram coverage and nothing else.
        //
        // The first draft credited it `bigramCoverage = 1`, which gave every
        // single-character phrase a floor of 0.7 *whether or not the character was
        // present*. That is how 「嗯，打了打了」 resolved to `continue_cpr` at S5: the
        // phrase 「行」 scored 0.7 against a text containing no 行, cleared the 0.60
        // `fact_gated` bar, and beat every real candidate.
        let phraseBigrams = Self.bigrams(p)
        guard !phraseBigrams.isEmpty else { return unigramCoverage }

        let bigramCoverage = Double(phraseBigrams.intersection(Self.bigrams(foldedText)).count)
            / Double(phraseBigrams.count)
        return scoring.bigramWeight * bigramCoverage + scoring.unigramWeight * unigramCoverage
    }

    // MARK: - Folding

    /// Comparison form: lowercased, whitespace and punctuation dropped.
    ///
    /// Lowercasing serves exactly one family -- the AED phrases are authored
    /// lowercase and the recogniser emits "AED". Dropping punctuation matters
    /// because a bigram spanning a comma (「好了，我」) is not a bigram of any phrase.
    static func fold(_ text: String) -> [Character] {
        text.lowercased().unicodeScalars.compactMap { scalar in
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { return nil }
            if CharacterSet.punctuationCharacters.contains(scalar) { return nil }
            if CharacterSet.symbols.contains(scalar) { return nil }
            return Character(scalar)
        }
    }

    static func bigrams(_ characters: [Character]) -> Set<String> {
        guard characters.count >= 2 else { return [] }
        var out = Set<String>()
        for index in 0..<(characters.count - 1) {
            out.insert(String(characters[index...(index + 1)]))
        }
        return out
    }

    // MARK: - Loading

    static func loadRaw() -> JSONValue? {
        let bundle = KnowledgeBaseLoader.resourceBundle
        let url = bundle.url(
            forResource: "stage_answers", withExtension: "json", subdirectory: "knowledge"
        ) ?? bundle.url(forResource: "stage_answers", withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
