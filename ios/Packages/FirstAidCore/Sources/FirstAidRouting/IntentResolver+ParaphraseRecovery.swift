import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// The paraphrase-recovery stack, kept out of `IntentResolver.swift` so that file
/// stays a recognisable line-by-line port of `src/voice/intentResolver.js`.
///
/// Nothing here has a JavaScript counterpart. It exists because the fast table
/// enumerates surface forms by hand, and a form it does not enumerate produces
/// **silence**: no fact is written, `StageTransition` stays put, the state machine
/// re-emits the same guidance, and `ThrottleChecker.isRepeatTts` blanks it as a
/// repeat within 60s. The rescuer hears nothing and repeats the phrase that already
/// failed.
///
/// ## Layer order, and why it is this one
///
/// ```
/// baseline    regex table -> flow fast path -> phonetic net   (unchanged)
///   L0        re-run the table on the normalised transcript
///   guard     refuse whatever the above produced, if it was not an assertion
///   L2        BreathingNluClassifier, S3 only
///   L1        stage answer-space scorer
///   fallback  the stage's clarification intent, so L3 can ask again out loud
/// ```
///
/// Cheapest and most certain first. L0 is a retry of machinery that is already
/// pinned by 73 conformance cases, so a hit there is as trustworthy as a raw hit
/// minus the rewrite's own risk -- hence `normalizedRegexConfidence` sits just below
/// a raw 0.9 and just above the 0.85 floor. L2 is a hand-ported rule chain with its
/// own ordering proof. L1 is the only genuinely fuzzy layer and therefore runs last.
///
/// The guard is deliberately **not** last. It runs on the baseline result too,
/// because the brittleness that loses paraphrases also accepts non-assertions:
/// 「怎么算没有正常呼吸」 reaches `no_normal_breathing` through the plain table today,
/// and 「我忘了打120」 reaches `emergency_called`. The existing defences are one
/// family (`isResponseCheckQuestion`) plus a triple that applies to exactly one
/// intent (`highRiskBreathingIntents`); these guards generalise the idea to sentence
/// mood, with `intent_risk_classes.json` deciding who they bind.
///
/// The phonetic net is deliberately *not* re-run on the normalised text. It matches
/// pinyin, which the rewrites barely move, so the extra pass would buy noise.
extension IntentResolver {

    /// A layer's substitution for the baseline result. Nil when the stack changed
    /// nothing, which is what keeps the escalation path below byte-identical.
    struct RecoveryChange {
        let intent: Intent?
        let rawIntent: Intent?
        let confidence: Double
        let source: IntentSource
        let reason: EscalationReason
        let needsClarification: Bool
    }

    struct RecoveryOutcome {
        let change: RecoveryChange?
        let trace: RecoveryTrace
    }

    /// Confidence for an intent the table only found after a rewrite.
    ///
    /// Between the 0.85 regex floor and a raw hit's 0.9: the rule that fired is the
    /// same conformance-pinned rule, but the text it fired on is one rewrite removed
    /// from what the rescuer said, and that rewrite can be wrong. A raw hit must
    /// always outrank a rewritten one, and it does -- the baseline runs first.
    static let normalizedRegexConfidence = 0.86

    /// Confidence for the clarification a refusal falls back to. Matches
    /// `BreathingNluClassifier`'s own uncertain rule (0.45) rather than inventing a
    /// number: both mean the same thing -- "ask again".
    static let guardDowngradeConfidence = 0.45

    static func recover(
        text: String,
        stage: AgentStage,
        options: Options,
        intent baselineIntent: Intent?,
        rawIntent baselineRawIntent: Intent?,
        confidence baselineConfidence: Double
    ) -> RecoveryOutcome {
        let flags = options.paraphraseRecovery
        let risk = IntentRiskClasses.shared

        // L0 runs whenever either half is on: the guards need the filler-stripped
        // text, the rewrites need the same pass.
        let l0: TranscriptNormalizer.Result? = (flags.normalizationEnabled || flags.guardsEnabled)
            ? TranscriptNormalizer.shared.run(text)
            : nil
        let guardsFired = flags.guardsEnabled ? (l0?.guardsFired ?? []) : []
        let hedged = flags.guardsEnabled ? (l0?.hedged ?? false) : false

        var intent = baselineIntent
        var rawIntent = baselineRawIntent
        var confidence = baselineConfidence
        var source: IntentSource?
        var reason: EscalationReason?
        var needsClarification = false
        var refusedIntent: Intent?
        var refusal: IntentRiskClasses.Refusal?
        var stageAnswerScore: Double?
        var stageAnswerPhrase: String?

        // MARK: L0 -- retry the pinned table on the rewritten transcript.
        if intent == nil,
           flags.normalizationEnabled,
           let l0,
           l0.isRewritten,
           // The rewrites can only move text *towards* the table's vocabulary, so a
           // rewritten form can newly satisfy 「有没有反应」. Re-checking is what stops
           // that becoming an assertion of unresponsiveness.
           !FastIntentClassifier.isResponseCheckQuestion(l0.normalized) {
            let rawRetry = FastIntentClassifier.classify(l0.normalized)
            let retry = normalize(rawRetry)
            let flow: Intent? = (retry.intent == nil || retry.intent == .init("continue_cpr"))
                ? flowProgressIntent(text: l0.normalized, stage: stage)
                : nil
            if let found = flow ?? retry.intent {
                intent = found
                rawIntent = flow ?? rawRetry.intent
                confidence = normalizedRegexConfidence
                source = .normalizedRegex
                reason = .normalizedRegexFastPath
            }
        }

        // MARK: Guard -- refuse a fact the sentence did not assert.
        //
        // Applies to the flow fast path as well, which is the point: at S6
        // 「准备好了吗」 and 「我还没准备好」 both reach `continue_cpr` today, and neither
        // is a statement of readiness.
        if flags.guardsEnabled, let candidate = intent,
           let verdict = risk.refusal(
               for: IntentAliases.normalize(candidate),
               guardsFired: guardsFired,
               hedged: hedged
           ) {
            refusedIntent = candidate
            refusal = verdict
            intent = nil
            rawIntent = nil
            confidence = 0
            source = nil
            reason = nil
        }

        // MARK: L2 -- the ported breathing rule chain, S3 only.
        if intent == nil, flags.breathingNluEnabled, stage == .s3CheckBreathing {
            // Fed the rewritten form when L0 is on: 「不喘了」 -> 「没有呼吸」 is exactly
            // the kind of gap `absentNormalPattern` was never written for. The rule
            // chain's own ordering still decides, so agonal stays ahead of absent.
            let probe = flags.normalizationEnabled ? (l0?.normalized ?? text) : (l0?.stripped ?? text)
            if let resolution = BreathingNluClassifier().resolve(transcript: probe, stage: stage) {
                let candidate = resolution.normalizedIntent
                if flags.guardsEnabled,
                   let verdict = risk.refusal(
                       for: candidate, guardsFired: guardsFired, hedged: hedged
                   ) {
                    // Record it only if nothing was refused yet, so the log names the
                    // first refusal rather than the last.
                    if refusal == nil {
                        refusedIntent = resolution.intent
                        refusal = verdict
                    }
                } else {
                    intent = resolution.intent
                    rawIntent = resolution.intent
                    confidence = resolution.confidence
                    source = .breathingNlu
                    reason = .breathingNluFastPath
                    needsClarification = resolution.needsClarification
                }
            }
        }

        // MARK: L1 -- score against the stage's closed answer set.
        //
        // Given the **original** text, not the rewritten one: the scorer is already
        // fuzzy and `stage_answers.json` is authored in colloquial forms, so feeding
        // it a rewrite would compound two approximations. Matches
        // `scripts/parity/paraphrasePipelineProbe.mjs`, which is the reference the
        // thresholds were measured on.
        //
        // Reached in three situations, not one:
        //
        // 1. Nothing was committed.
        // 2. A fact was refused. That does not short-circuit, because the `question`
        //    class is guard-exempt by design: 「怎么按压」 at S6 is a question the flow
        //    path calls `continue_cpr`, the interrogative guard rightly refuses that,
        //    and answering the question beats the clarification re-ask. A `fact_*`
        //    class cannot come back through this door -- `StageAnswerScorer.resolve`
        //    re-applies the same refusal per candidate.
        // 3. The committed intent is not an answer this stage's question admits --
        //    see `isPlausible(_:at:)`.
        let offStage = intent != nil
            && flags.stageAnswersEnabled
            && !isPlausible(IntentAliases.normalize(intent), at: stage)
        if intent == nil || offStage, flags.stageAnswersEnabled,
           let match = StageAnswerScorer.shared.resolve(
               transcript: text,
               stage: stage,
               guardsFired: guardsFired,
               hedged: hedged,
               risk: risk
           ) {
            intent = match.intent
            rawIntent = match.intent
            confidence = match.score
            source = .stageAnswer
            reason = .stageAnswerFastPath
            stageAnswerScore = match.score
            stageAnswerPhrase = match.matchedPhrase
        }

        // MARK: Fallback -- a refusal must never be silence.
        if intent == nil, refusal != nil {
            if let clarify = clarificationIntent(for: stage) {
                intent = clarify
                rawIntent = clarify
                confidence = guardDowngradeConfidence
            } else {
                confidence = 0
            }
            source = .nonassertiveGuard
            reason = .nonassertiveGuard
            // True even when a clarification intent was found: the turn produced no
            // fact, and L3 owes the rescuer a spoken question either way.
            needsClarification = true
        }

        let trace = RecoveryTrace(
            guardsFired: guardsFired,
            hedged: hedged,
            normalizedTranscript: (flags.normalizationEnabled && l0?.isRewritten == true)
                ? l0?.normalized
                : nil,
            rewritesApplied: flags.normalizationEnabled ? (l0?.rewritesApplied ?? []) : [],
            refusedIntent: refusedIntent,
            refusal: refusal,
            stageAnswerScore: stageAnswerScore,
            stageAnswerPhrase: stageAnswerPhrase
        )

        guard let source, let reason else {
            return RecoveryOutcome(change: nil, trace: trace)
        }
        return RecoveryOutcome(
            change: RecoveryChange(
                intent: intent,
                rawIntent: rawIntent,
                confidence: confidence,
                source: source,
                reason: reason,
                needsClarification: needsClarification
            ),
            trace: trace
        )
    }

    /// Whether `intent` is an answer the coach's question at `stage` could have.
    ///
    /// The 21-rule table in `stt.js` is one flat list with **no notion of stage**, so
    /// it routinely answers a question nobody asked. Three measured examples, all
    /// from the same unanchored `signs_of_life` alternation:
    ///
    /// - 「手动了一下」 at S2 → `signs_of_life` (return of spontaneous circulation)
    ///   rather than `patient_responsive`, because 「动了一下」 is in that alternation.
    /// - 「行动了」 at S6 → `signs_of_life`, because 「行**动了**」 contains 「动了」.
    /// - 「他又**不动了**」 at MONITOR → `signs_of_life`, **polarity inverted**: the one
    ///   report meaning "he has deteriorated, restart compressions" reads as "he
    ///   recovered".
    ///
    /// `StageAnswerScorer` is stage-scoped by construction, so letting it arbitrate
    /// these is the narrowest fix available from outside `stt.js`. It is bounded on
    /// three sides: it may only replace an answer this stage's question does **not**
    /// admit, only with one it does, and only when that one cleared its own risk
    /// threshold. An on-topic deterministic answer is untouchable -- 「没有呼吸」 at S3
    /// can never be arbitrated away.
    ///
    /// The union of both truth sources is used, so either one vouching is enough, and
    /// a stage neither describes (S0, S9) can arbitrate nothing.
    static func isPlausible(
        _ intent: Intent?, at stage: AgentStage,
        scorer: StageAnswerScorer = .shared, knowledge: KnowledgeBase = KnowledgeBaseLoader.shared
    ) -> Bool {
        guard let intent else { return true }
        let answers = scorer.answerIntents(stage: stage)
        let allowed = knowledge.nluAllowedIntents(stage: stage)
        guard !answers.isEmpty || !allowed.isEmpty else { return true }
        // Declared not-a-final-answer for this stage, so the scorer may re-decide it
        // even though it is nominally on-topic. See `overridableIntents(stage:)`.
        if scorer.overridableIntents(stage: stage).contains(intent) { return false }
        return answers.contains(intent) || allowed.contains(intent.rawValue)
    }

    /// The stage's own clarification intent, or nil when it has none.
    ///
    /// Read from `nlu_slots.json` rather than hardcoded, so a stage that gains a
    /// `clarify_*` intent later gets the fallback for free. Only S3 has one today
    /// (`clarify_breathing`); at S1 and S2 a refused fact correctly produces no
    /// intent at all, and L3's staged re-ask is the entire response.
    static func clarificationIntent(
        for stage: AgentStage, knowledge: KnowledgeBase = KnowledgeBaseLoader.shared
    ) -> Intent? {
        guard let name = knowledge.nluAllowedIntents(stage: stage)
            .first(where: { $0.hasPrefix("clarify_") })
        else { return nil }
        return Intent(name)
    }
}
