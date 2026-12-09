import Testing
import Foundation
import FirstAidDomain
import FirstAidKnowledge
@testable import FirstAidRouting

/// Mutation checks for the paraphrase-recovery tables.
///
/// The project rule is that a test is not trusted until it has been shown to fail
/// against the pre-fix code. For the four defects the corpus probe exposed, that
/// proof lives here as *permanent* tests rather than as a hand-run experiment:
/// each one rebuilds the layer from an inline table carrying the original bug and
/// asserts the bug is visible. If someone re-introduces the bug in
/// `knowledge/*.json`, the positive test next door goes red -- and if someone
/// "fixes" that by weakening the positive test, these stay green and the pair stops
/// agreeing, which is the signal.
///
/// Every table here is a minimal stub, not a copy of the shipped one: the point is
/// to isolate one rule, and a copy would rot the first time the real table changed.
@Suite("Paraphrase recovery mutation checks")
struct ParaphraseRecoveryMutationTests {

    // MARK: - L0: the concessive lookahead

    /// The bug: a bare wh-word alternation. 「怎么喊都没用」 and 「咋叫都不吭声」 are
    /// concessive ("no matter how I call") and are *positive* examples in the S2
    /// answer set, so a guard that fires on them refuses the most typical
    /// unresponsive report there is.
    @Test("without the concessive lookahead the guard eats S2's own answers")
    func concessiveLookaheadIsLoadBearing() {
        let broken = TranscriptNormalizer(
            raw: Self.normalizerTable(interrogative: "(怎么|怎样|咋|如何)"),
            hedgeMarkers: []
        )
        let fixed = TranscriptNormalizer(
            raw: Self.normalizerTable(interrogative: "(怎么|怎样|咋|如何)(?!.{0,4}[都也])"),
            hedgeMarkers: []
        )
        for text in ["怎么喊都没用", "咋叫都不吭声", "怎么弄都醒不了", "他怎么也不醒"] {
            #expect(broken.evaluateGuards(text) == ["interrogative"], "\(text)")
            #expect(fixed.evaluateGuards(text).isEmpty, "\(text)")
        }
        // Both must still catch a real question, or the lookahead would be buying
        // recall by disabling the guard.
        #expect(broken.evaluateGuards("怎么按压") == ["interrogative"])
        #expect(fixed.evaluateGuards("怎么按压") == ["interrogative"])
    }

    /// The bug: a bare `(还没|尚未|还未)`. 「火还没灭」 asserts *danger*, and refusing it
    /// discards the warning a rescuer most needs heard.
    @Test("without the action verb the negated-action guard eats S1's warnings")
    func negatedActionVerbListIsLoadBearing() {
        let broken = TranscriptNormalizer(
            raw: Self.normalizerTable(negatedAction: "(还没|尚未|还未)"), hedgeMarkers: []
        )
        let fixed = TranscriptNormalizer(
            raw: Self.normalizerTable(negatedAction: "(还没|尚未|还未)\\s*(打|拿|到|准备)"),
            hedgeMarkers: []
        )
        for text in ["火还没灭", "水还没断电，先别动他"] {
            #expect(broken.evaluateGuards(text) == ["negated_action"], "\(text)")
            #expect(fixed.evaluateGuards(text).isEmpty, "\(text)")
        }
        for text in ["我还没准备好", "救护车还没到", "AED还没拿到"] {
            #expect(broken.evaluateGuards(text) == ["negated_action"], "\(text)")
            #expect(fixed.evaluateGuards(text) == ["negated_action"], "\(text)")
        }
    }

    // MARK: - The clarification risk class

    /// The bug: `clarify_*` in a guard-blocked class. The reasoning is circular --
    /// a guard fires *because* the utterance was uncertain, and refusing "I am
    /// uncertain" on those grounds leaves nothing but silence. It is also the
    /// fallback target when a guard refuses something else, so it has to stay
    /// reachable.
    @Test("a guard-blocked clarification class produces silence")
    func clarificationMustBeGuardExempt() {
        let broken = IntentRiskClasses(raw: Self.riskTable(clarificationBlocked: true))
        let fixed = IntentRiskClasses(raw: Self.riskTable(clarificationBlocked: false))
        let guards = ["interrogative", "conditional"]

        #expect(broken.refusal(for: .clarifyBreathing, guardsFired: guards, hedged: true)
            == .guardFired("interrogative"))
        #expect(fixed.refusal(for: .clarifyBreathing, guardsFired: guards, hedged: true) == nil)

        // The critical fact stays blocked in both, so the exemption is scoped to
        // clarification and is not a hole in the guard.
        #expect(broken.refusal(for: .noNormalBreathing, guardsFired: guards, hedged: false) != nil)
        #expect(fixed.refusal(for: .noNormalBreathing, guardsFired: guards, hedged: false) != nil)
    }

    // MARK: - L1: single-character phrase scoring

    /// The bug: crediting the absent bigram term with 1.0, which floors every
    /// one-character phrase at `bigramWeight` (0.7) whether or not the character is
    /// present. Measured consequence: 「打了」 scored 0.7 for `continue_cpr` at S5 via
    /// the phrase 「行」, clearing the 0.60 `fact_gated` bar.
    @Test("a one-character phrase must not score without its character")
    func singleCharacterPhraseHasNoFreeFloor() {
        let scorer = StageAnswerScorer(raw: Self.answerTable())
        let absent = StageAnswerScorer.fold("打了")

        #expect(scorer.coverage(of: "行", in: absent) == 0)
        // What the bug produced, recomputed from the weights so this stays honest if
        // the weights ever change.
        let buggy = 0.7 * 1.0 + 0.3 * 0.0
        #expect(buggy >= 0.6, "前提：0.7 的白送分确实能过 fact_gated 的 0.60")
        #expect(scorer.coverage(of: "行", in: absent) < 0.6)
        // And it still scores when the character IS present, so the fix is not just
        // "disable single-character phrases".
        #expect(scorer.coverage(of: "行", in: StageAnswerScorer.fold("行，可以")) == 1.0)
    }

    // MARK: - L1: the S6 overridable set

    /// The bug: no `overridable_intents`, so `compressions_reported` and `step_done`
    /// count as final answers at the S6 confirmation gate. Neither writes
    /// `cpr_state.started`, which is the only thing `stateMachine.js` accepts for
    /// S6 -> S7, so the session sticks at S6 and the re-emitted line gets blanked as
    /// a repeat. Ported from `READINESS_FAST_PATH_OVERRIDABLE_INTENTS` in
    /// `src/voice/service.js`.
    @Test("without the overridable set S6 treats a dead end as a final answer")
    func s6OverridableSetIsLoadBearing() {
        let without = StageAnswerScorer(raw: Self.answerTable(s6Overridable: []))
        let with = StageAnswerScorer(
            raw: Self.answerTable(s6Overridable: ["compressions_reported", "step_done"])
        )
        #expect(without.overridableIntents(stage: .s6CprReady).isEmpty)
        #expect(with.overridableIntents(stage: .s6CprReady)
            == [Intent("compressions_reported"), Intent("step_done")])

        // `isPlausible` is what the resolver consults, so assert through it.
        for intent in [Intent("compressions_reported"), Intent("step_done")] {
            #expect(
                IntentResolver.isPlausible(intent, at: .s6CprReady, scorer: without),
                "\(intent) 在没有 overridable 表时应被当成最终答案（这就是 bug）"
            )
            #expect(
                !IntentResolver.isPlausible(intent, at: .s6CprReady, scorer: with),
                "\(intent) 有 overridable 表时应交给 L1 改判"
            )
        }
        // `continue_cpr` is deliberately not in the list -- it is the target, and
        // marking it overridable would let the scorer re-decide a correct answer.
        #expect(IntentResolver.isPlausible(Intent("continue_cpr"), at: .s6CprReady, scorer: with))
    }

    // MARK: - Stub tables

    static func normalizerTable(
        interrogative: String = "[吗么嘛]$",
        negatedAction: String = "(忘了)"
    ) -> JSONValue {
        .object([
            "fillers": .array([]),
            "rewrites": .array([]),
            "nonassertive_guards": .object([
                "interrogative": .object(["patterns": .array([.string(interrogative)])]),
                "negated_action": .object(["patterns": .array([.string(negatedAction)])]),
            ]),
        ])
    }

    static func riskTable(clarificationBlocked: Bool) -> JSONValue {
        .object([
            "class_order": .array([.string("fact_critical"), .string("clarification")]),
            "default_class": .string("clarification"),
            "classes": .object([
                "fact_critical": .object([
                    "threshold": .double(0.78),
                    "requires_not_hedged": .bool(true),
                    "blocked_by_nonassertive_guards": .bool(true),
                    "intents": .array([.string("no_normal_breathing")]),
                ]),
                "clarification": .object([
                    "threshold": .double(0.6),
                    "requires_not_hedged": .bool(false),
                    "blocked_by_nonassertive_guards": .bool(clarificationBlocked),
                    "intents": .array([.string("clarify_breathing")]),
                ]),
            ]),
        ])
    }

    static func answerTable(s6Overridable: [String] = []) -> JSONValue {
        var s6: [String: JSONValue] = [
            "answers": .array([
                .object([
                    "intent": .string("continue_cpr"),
                    "phrases": .array([.string("行"), .string("那我按了")]),
                ]),
            ]),
        ]
        if !s6Overridable.isEmpty {
            s6["overridable_intents"] = .array(s6Overridable.map { .string($0) })
        }
        return .object([
            "scoring": .object([
                "bigram_weight": .double(0.7),
                "unigram_weight": .double(0.3),
                "anti_veto_threshold": .double(0.8),
                "min_text_chars": .int(2),
                "max_text_chars": .int(60),
            ]),
            "stages": .object([
                "S5_CALL_EMERGENCY": .object([
                    "answers": .array([
                        .object([
                            "intent": .string("continue_cpr"),
                            "phrases": .array([.string("行")]),
                        ]),
                    ]),
                ]),
                "S6_CPR_READY": .object(s6),
            ]),
        ])
    }
}
