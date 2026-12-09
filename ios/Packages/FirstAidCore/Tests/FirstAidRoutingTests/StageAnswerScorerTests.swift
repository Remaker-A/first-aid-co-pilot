import Testing
import Foundation
import FirstAidDomain
import FirstAidKnowledge
@testable import FirstAidRouting

/// L1: the stage-scoped answer-space scorer and the risk tiers it reads.
@Suite("L1 stage answer scoring")
struct StageAnswerScorerTests {

    let scorer = StageAnswerScorer.shared
    let risk = IntentRiskClasses.shared

    @Test("both tables load")
    func tablesLoad() {
        #expect(scorer.isAvailable, "knowledge/stage_answers.json 没打进资源包")
        #expect(risk.isAvailable, "knowledge/intent_risk_classes.json 没打进资源包")
    }

    // MARK: - The coverage formula

    /// The number in `stage_answers.json`'s `why_these_weights`, recomputed here so
    /// the weights cannot be edited without a test noticing.
    ///
    /// 「一点反应都没有」 against the phrase 「没有反应」: bigrams 2/3 (反应 and 没有
    /// survive the reordering, 有反 does not), unigrams 4/4, so
    /// 0.7·0.667 + 0.3·1 = 0.767. That lands above `fact_funnel`'s 0.70 and below
    /// `fact_critical`'s 0.78 -- reordered speech advances the funnel and does not
    /// commit a life-critical fact. The asymmetry is the whole design.
    @Test("reordered speech scores between the funnel and critical thresholds")
    func reorderedSpeechScoresBetweenTiers() {
        let folded = StageAnswerScorer.fold("一点反应都没有")
        let score = scorer.coverage(of: "没有反应", in: folded)
        #expect(abs(score - 0.7666666666666667) < 1e-9, "\(score)")
        #expect(score >= risk.spec(for: .patientUnresponsive)!.threshold)
        #expect(score < risk.spec(for: .noNormalBreathing)!.threshold)
    }

    /// The denominator is the phrase's n-grams, not the text's, so a short answer
    /// buried in a long sentence still scores 1.0. Without that, every hedge and
    /// filler the rescuer adds would dilute a perfectly good answer.
    @Test("a short answer inside a long sentence still scores 1.0")
    func shortAnswerInLongSentenceScoresFull() {
        let folded = StageAnswerScorer.fold("我拍了他半天，他真的没有反应，一动不动")
        #expect(scorer.coverage(of: "没有反应", in: folded) == 1.0)
    }

    /// A one-character phrase has no bigrams, so its score is pure unigram coverage.
    ///
    /// Crediting the absent bigram term with 1.0 instead -- the first draft -- handed
    /// every single-character phrase a floor of 0.7 whether or not the character was
    /// there. Measured consequence: 「嗯，打了打了」 at S5 resolved to `continue_cpr`,
    /// because the phrase 「行」 scored 0.7 against a text containing no 行 at all and
    /// cleared the 0.60 `fact_gated` bar.
    @Test("a one-character phrase scores zero when its character is absent")
    func singleCharacterPhraseScoresPureUnigramCoverage() {
        #expect(scorer.coverage(of: "行", in: StageAnswerScorer.fold("打了")) == 0)
        #expect(scorer.coverage(of: "行", in: StageAnswerScorer.fold("行，可以")) == 1.0)
        #expect(scorer.resolve(transcript: "打了打了", stage: .s5CallEmergency)?.intent
            == .emergencyCalled)
    }

    // MARK: - Ordering is a safety property

    /// At S3 the safest reading is scored first, so a tie can only ever resolve
    /// toward withholding a wrong action.
    @Test("S3 scores normal breathing before either absent reading")
    func s3ScoresNormalBreathingFirst() {
        let order = scorer.candidates(transcript: "随便什么", stage: .s3CheckBreathing)
            .map(\.intent)
        #expect(order.prefix(3) == [.normalBreathing, .agonalBreathing, .noNormalBreathing])
    }

    /// The project's most famous substring trap: 「有没有呼吸」 (does he have
    /// breathing?) literally contains 「没有呼吸」 (no breathing). An anti-phrase
    /// **vetoes** rather than penalises, so no amount of score can push a polar
    /// question past the polarity check.
    @Test("a polar breathing question is vetoed, not scored")
    func polarBreathingQuestionIsVetoed() {
        let candidates = scorer.candidates(transcript: "他有没有呼吸", stage: .s3CheckBreathing)
        let absent = candidates.first { $0.intent == .noNormalBreathing }
        #expect(absent?.isVetoed == true)
        #expect(absent?.vetoedBy == "有没有呼吸")
        #expect(scorer.resolve(transcript: "他有没有呼吸", stage: .s3CheckBreathing) == nil)
    }

    /// Both directions, and the second one is the subtle one.
    ///
    /// 「怎么算没有正常呼吸」 obviously must not trigger CPR. It must also not resolve
    /// to `normal_breathing`: measured against the phrase 「呼吸正常」 it scores 0.767
    /// -- 0.013 under the `fact_critical` bar -- so without an anti-phrase the only
    /// thing standing between a definition question and "the patient is fine" is the
    /// interrogative guard being switched on. Hence it is vetoed on both sides, and
    /// this test runs with **no guards fired** to prove the veto is doing the work.
    @Test("definition questions become neither a CPR trigger nor an all-clear")
    func definitionQuestionsAreNotTriggers() {
        for text in ["怎么算没有正常呼吸", "没有呼吸是什么样"] {
            let match = scorer.resolve(transcript: text, stage: .s3CheckBreathing)
            #expect(match?.intent != .noNormalBreathing, "\(text) -> \(match?.intent.rawValue ?? "nil")")
            #expect(match?.intent != .normalBreathing, "\(text) -> \(match?.intent.rawValue ?? "nil")")
        }
    }

    // MARK: - Recall

    @Test("colloquial answers reach their stage intent")
    func colloquialAnswersResolve() {
        let cases: [(String, AgentStage, Intent)] = [
            ("咋叫都不吭声", .s2CheckResponse, .patientUnresponsive),
            ("推他也不动", .s2CheckResponse, .patientUnresponsive),
            ("张着嘴吸不进去", .s3CheckBreathing, .agonalBreathing),
            ("隔好久才吸一下", .s3CheckBreathing, .agonalBreathing),
            ("鼻子底下没风", .s3CheckBreathing, .noNormalBreathing),
            ("我看不太清", .s3CheckBreathing, .clarifyBreathing),
            ("那我按了啊", .s6CprReady, Intent("continue_cpr")),
            ("手叠好了", .s6CprReady, Intent("continue_cpr")),
            ("还得按多长时间", .s7CprLoop, Intent("ask_can_stop")),
            ("除颤的东西来了", .s7CprLoop, .aedAvailable),
            ("他又不动了", .monitorResponse, Intent("continue_cpr")),
        ]
        for (text, stage, expected) in cases {
            let match = scorer.resolve(transcript: text, stage: stage)
            #expect(match?.intent == expected, "\(text) -> \(match?.intent.rawValue ?? "nil")")
        }
    }

    // MARK: - Guard interaction

    /// The `question` class is exempt from the mood guards, and 「怎么按压」 is why.
    /// The flow fast path calls it `continue_cpr`; the interrogative guard rightly
    /// refuses that; answering the question is better than the clarification re-ask
    /// the refusal would otherwise produce.
    @Test("questions survive the mood guards, facts do not")
    func questionsSurviveGuardsAndFactsDoNot() {
        let asked = scorer.resolve(
            transcript: "怎么按压", stage: .s6CprReady, guardsFired: ["interrogative"]
        )
        #expect(asked?.intent == .askNextStep)
        #expect(asked?.riskClass == "question")

        #expect(scorer.resolve(transcript: "那我按了啊", stage: .s6CprReady)?.intent
            == Intent("continue_cpr"))
        #expect(scorer.resolve(
            transcript: "那我按了啊", stage: .s6CprReady, guardsFired: ["interrogative"]
        ) == nil)
    }

    /// `fact_funnel` exists for exactly one intent, and this is the reason: S2 -> S3
    /// only asks the rescuer to look at the chest, so a hedged report has to
    /// advance. Stalling at S2 while a rescuer repeats 「他好像没什么反应」 is the
    /// failure that was actually observed.
    @Test("hedging blocks a critical fact but not the funnel")
    func hedgingBlocksCriticalFactsOnly() {
        #expect(scorer.resolve(
            transcript: "一点反应都没有", stage: .s2CheckResponse, hedged: true
        )?.intent == .patientUnresponsive)

        #expect(scorer.resolve(
            transcript: "鼻子底下没风", stage: .s3CheckBreathing, hedged: true
        ) == nil)
    }

    @Test("an unauthored stage resolves to nothing rather than guessing")
    func unauthoredStageResolvesToNothing() {
        #expect(!scorer.coveredStages.contains(AgentStage.s0Init.rawValue))
        #expect(scorer.resolve(transcript: "没有反应", stage: .s0Init) == nil)
    }
}

/// The risk table both L0 and L1 read.
@Suite("Intent risk classes")
struct IntentRiskClassesTests {

    let risk = IntentRiskClasses.shared

    @Test("ask_* falls into the question class through the pattern fallback")
    func askIntentsMatchByPattern() {
        #expect(risk.spec(for: Intent("ask_something_not_in_the_table"))?.name == "question")
        #expect(risk.spec(for: Intent("ask_can_stop"))?.name == "question")
    }

    @Test("a mood guard refuses a critical fact and never a question")
    func guardsBindToFactsOnly() {
        #expect(risk.refusal(for: .noNormalBreathing, guardsFired: ["interrogative"], hedged: false)
            == .guardFired("interrogative"))
        #expect(risk.refusal(for: Intent("ask_can_stop"), guardsFired: ["interrogative"], hedged: false) == nil)
    }

    /// Refusing a clarification because the utterance was uncertain is circular:
    /// uncertainty is what the clarification is *for*, and it is also the fallback
    /// target when a guard refuses something else. If this ever binds, a guarded
    /// turn at S3 produces no intent at all -- which is the silence being fixed.
    @Test("clarification intents are never refused")
    func clarificationIsNeverRefused() {
        #expect(risk.refusal(
            for: .clarifyBreathing, guardsFired: ["interrogative", "conditional"], hedged: true
        ) == nil)
    }

    @Test("hedging binds to critical facts but not to the funnel")
    func hedgingBindsToCriticalFactsOnly() {
        #expect(risk.refusal(for: .noNormalBreathing, guardsFired: [], hedged: true) == .hedged)
        #expect(risk.refusal(for: .patientUnresponsive, guardsFired: [], hedged: true) == nil)
    }

    /// A guard still refuses the funnel: 「刚才没反应，现在能应了」 must not advance
    /// S2 just because the funnel tolerates hedging.
    @Test("the funnel still respects the mood guards")
    func funnelStillRespectsGuards() {
        #expect(risk.refusal(
            for: .patientUnresponsive, guardsFired: ["temporal_contrast"], hedged: false
        ) == .guardFired("temporal_contrast"))
    }

    /// `agonal_breathing` is excluded from the *breathing-semantics* guard
    /// (`highRiskBreathingIntents`) on purpose and documented at
    /// `src/voice/intentResolver.js:20-23`. It is **not** excluded from the
    /// sentence-mood guards: a conditional description of agonal breathing is still
    /// not an assertion.
    @Test("agonal breathing is outside the polar guard but inside the mood guards")
    func agonalIsMoodGuardedButNotPolarGuarded() {
        #expect(!IntentResolver.highRiskBreathingIntents.contains(.agonalBreathing))
        #expect(risk.refusal(for: .agonalBreathing, guardsFired: ["conditional"], hedged: false)
            == .guardFired("conditional"))
    }
}
