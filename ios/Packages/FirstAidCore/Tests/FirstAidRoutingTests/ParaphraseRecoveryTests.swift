import Testing
import Foundation
import FirstAidDomain
import FirstAidKnowledge
@testable import FirstAidRouting

/// `IntentResolver` with the paraphrase-recovery layers wired in.
///
/// The first suite is the one that protects the port: with the flags at their
/// defaults, nothing here may change anything. The 73 `intent_routing` conformance
/// cases are generated from `src/voice/intentResolver.js`, which has no L0/L1/L2, so
/// a layer that fired by default would take the whole corpus red.
@Suite("Paraphrase recovery -- default off")
struct ParaphraseRecoveryDisabledTests {

    /// A spread over every stage that routes, mixing hits, misses, questions and the
    /// non-assertions the guards would otherwise refuse.
    static let corpus: [(String, AgentStage)] = [
        ("现场安全", .s1SceneSafe),
        ("这里有电线", .s1SceneSafe),
        ("他没有反应", .s2CheckResponse),
        ("他好像没什么反应", .s2CheckResponse),
        ("他没有呼吸", .s3CheckBreathing),
        ("他有没有呼吸", .s3CheckBreathing),
        ("怎么算没有正常呼吸", .s3CheckBreathing),
        ("要是没有呼吸我就开始按压吗", .s3CheckBreathing),
        ("我看不太清他有没有呼吸", .s3CheckBreathing),
        ("打了120", .s5CallEmergency),
        ("我忘了打120", .s5CallEmergency),
        ("准备好了", .s6CprReady),
        ("准备好了吗", .s6CprReady),
        ("怎么按压", .s6CprReady),
        ("还要按多久", .s7CprLoop),
        ("他又喘气了", .s7CprLoop),
        ("除颤仪来了", .s7CprLoop),
        ("他又不动了", .monitorResponse),
        ("", .s3CheckBreathing),
    ]

    @Test("the default options are the disabled options")
    func defaultOptionsAreDisabled() {
        #expect(IntentResolver.Options().paraphraseRecovery == .disabled)
        #expect(!IntentResolver.ParaphraseRecovery.disabled.isAnyEnabled)
        #expect(IntentResolver.ParaphraseRecovery.enabled.isAnyEnabled)
    }

    @Test("every routing decision is byte-identical with the layers off")
    func disabledResolutionIsUnchanged() {
        for (text, stage) in Self.corpus {
            let byDefault = IntentResolver.resolve(transcript: text, stage: stage)
            let explicit = IntentResolver.resolve(
                transcript: text, stage: stage,
                options: IntentResolver.Options(paraphraseRecovery: .disabled)
            )
            #expect(byDefault == explicit, "\(text) @ \(stage.rawValue)")
            // Nil rather than an empty trace: an empty trace would still be a
            // behaviour change for anything that encodes the result.
            #expect(byDefault.recovery == nil, "\(text) @ \(stage.rawValue)")
        }
    }

    /// Each switch has to be independently shippable, because they point in opposite
    /// directions: the guards *narrow* what gets committed while the other three
    /// *widen* recall. Turning the narrowing half on alone must not drag the rest in.
    @Test("the guard switch works without the recall switches")
    func guardsShipIndependently() {
        let guardsOnly = IntentResolver.Options(
            paraphraseRecovery: IntentResolver.ParaphraseRecovery(guardsEnabled: true)
        )
        // Refused, because it is a conditional question.
        let refused = IntentResolver.resolve(
            transcript: "要是没有呼吸我就开始按压吗", stage: .s3CheckBreathing, options: guardsOnly
        )
        #expect(refused.intent != .noNormalBreathing)
        // Still missed, because L0/L1/L2 are off.
        let stillMissed = IntentResolver.resolve(
            transcript: "他好像没什么反应", stage: .s2CheckResponse, options: guardsOnly
        )
        #expect(stillMissed.intent == nil)
    }
}

@Suite("Paraphrase recovery -- enabled")
struct ParaphraseRecoveryEnabledTests {

    let options = IntentResolver.Options(paraphraseRecovery: .enabled)

    func resolve(_ text: String, _ stage: AgentStage) -> ResolvedIntent {
        IntentResolver.resolve(transcript: text, stage: stage, options: options)
    }

    // MARK: - A raw hit always wins

    /// The layers are additive, never overriding. Anything the table already gets
    /// right must come out with the same intent, source and confidence it has today.
    @Test("a confident deterministic answer is never touched")
    func deterministicAnswersAreUntouched() {
        let cases: [(String, AgentStage)] = [
            ("他没有反应", .s2CheckResponse),
            ("他没有呼吸", .s3CheckBreathing),
            ("打了120", .s5CallEmergency),
            ("除颤仪来了", .s7CprLoop),
            ("他又喘气了", .s7CprLoop),
        ]
        for (text, stage) in cases {
            let before = IntentResolver.resolve(transcript: text, stage: stage)
            let after = resolve(text, stage)
            #expect(after.intent == before.intent, "\(text)")
            #expect(after.source == before.source, "\(text)")
            #expect(after.confidence == before.confidence, "\(text)")
        }
    }

    // MARK: - L0

    /// The colloquial forms the hand-enumerated table misses. Each resolves only
    /// after a rewrite, so the source says so and the confidence sits below a raw
    /// hit's 0.9 -- the rule that fired is conformance-pinned, but the text it fired
    /// on is one rewrite removed from what the rescuer actually said.
    @Test("rewritten transcripts reach the table")
    func rewritesRecoverMisses() {
        let cases: [(String, AgentStage, Intent)] = [
            ("他好像没什么反应", .s2CheckResponse, .patientUnresponsive),
            ("叫不应", .s2CheckResponse, .patientUnresponsive),
            ("怎么弄都醒不了", .s2CheckResponse, .patientUnresponsive),
            ("胸口一点起伏都看不见", .s3CheckBreathing, .noNormalBreathing),
            ("呼吸停了", .s3CheckBreathing, .noNormalBreathing),
            ("一点儿气儿都没有", .s3CheckBreathing, .noNormalBreathing),
        ]
        for (text, stage, expected) in cases {
            let resolved = resolve(text, stage)
            #expect(resolved.intent == expected, "\(text) -> \(resolved.intent?.rawValue ?? "nil")")
            #expect(resolved.source == .normalizedRegex, "\(text)")
            #expect(resolved.confidence == IntentResolver.normalizedRegexConfidence, "\(text)")
            #expect(resolved.recovery?.normalizedTranscript != nil, "\(text)")
            #expect(resolved.recovery?.rewritesApplied.isEmpty == false, "\(text)")
        }
    }

    /// A rewrite may not open the substring trap the existing guard closes. 「有没有
    /// 反应」 must stay a question no matter what the rewrites did to it.
    @Test("the response-check question survives normalisation")
    func responseCheckQuestionSurvivesNormalisation() {
        for text in ["他有没有反应", "有没有反应啊", "他到底有没有反应"] {
            #expect(resolve(text, .s2CheckResponse).intent != .patientUnresponsive, "\(text)")
        }
    }

    // MARK: - Guards

    /// The half of this work that *removes* behaviour rather than adding it. Every
    /// one of these reaches a clinical fact through the plain regex table today.
    @Test("non-assertions no longer commit facts")
    func nonAssertionsAreRefused() {
        let cases: [(String, AgentStage, Intent)] = [
            ("要是没有呼吸我就开始按压吗", .s3CheckBreathing, .noNormalBreathing),
            ("怎么算没有正常呼吸", .s3CheckBreathing, .noNormalBreathing),
            ("我忘了打120", .s5CallEmergency, .emergencyCalled),
            ("打120要钱吗", .s5CallEmergency, .emergencyCalled),
            ("准备好了吗", .s6CprReady, Intent("continue_cpr")),
            ("我还没准备好", .s6CprReady, Intent("continue_cpr")),
            ("刚才没反应，现在能应了", .s2CheckResponse, .patientUnresponsive),
            ("我以为他动了其实没有", .s7CprLoop, .signsOfLife),
            ("等安全了我再过去", .s1SceneSafe, Intent("scene_safe")),
        ]
        for (text, stage, refused) in cases {
            let resolved = resolve(text, stage)
            #expect(resolved.intent != refused, "\(text) 仍然被判成 \(refused.rawValue)")
            #expect(resolved.recovery?.guardsFired.isEmpty == false, "\(text) 没有护栏命中")
        }
    }

    /// The one thing a guard must never do. 「他又喘气了」 is how return of
    /// spontaneous circulation gets reported; refusing it would keep compressions
    /// running on a patient who has a pulse.
    @Test("ROSC reports are never refused")
    func roscIsNeverRefused() {
        for (text, stage) in [
            ("他又喘气了", AgentStage.s7CprLoop),
            ("他动了一下", .s7CprLoop),
            ("他醒过来了", .s7CprLoop),
            ("他有脉搏了", .s7CprLoop),
        ] {
            let resolved = resolve(text, stage)
            #expect(resolved.intent != nil, "\(text) 被吞掉了")
            #expect(
                resolved.recovery?.refusal == nil,
                "\(text) 被 \(String(describing: resolved.recovery?.refusal)) 拒绝"
            )
        }
    }

    /// A refusal must produce something audible. At S3 that is the stage's own
    /// clarification intent; where the stage has none it is `needsClarification`,
    /// which is what `ClarifyPrompter` keys off.
    ///
    /// Which layer supplies the clarification at S3 is deliberately not asserted.
    /// `BreathingNluClassifier` runs before the guard's own fallback and its question
    /// rule recognises 「…吗」 directly, so it usually gets there first at 0.42 instead
    /// of the fallback's 0.45. Same intent, same `needsClarification`, one layer
    /// earlier and with a better trace -- pinning the path would be pinning an
    /// implementation detail that is allowed to improve.
    @Test("a refusal degrades to clarification, never to silence")
    func refusalDegradesToClarification() {
        let s3 = resolve("要是没有呼吸我就开始按压吗", .s3CheckBreathing)
        #expect(s3.intent == .clarifyBreathing)
        #expect(s3.needsClarification)
        // The refusal is recorded whichever layer answered, so the live log can say
        // 「听成了『没有呼吸』，但那是个假设」 rather than going quiet.
        #expect(s3.recovery?.refusedIntent == .noNormalBreathing)
        #expect(s3.recovery?.refusal != nil)

        // S6 has no clarify_* intent in nlu_slots.json and no breathing classifier,
        // so nothing can stand in -- which is exactly the case L3 exists for.
        let s6 = resolve("我还没准备好", .s6CprReady)
        #expect(s6.intent == nil)
        #expect(s6.source == .nonassertiveGuard)
        #expect(s6.escalationReason == .nonassertiveGuard)
        #expect(s6.needsClarification)
        #expect(s6.recovery?.refusedIntent == Intent("continue_cpr"))
    }

    // MARK: - L1 after a refusal

    /// The `question` class is guard-exempt, so a refused fact can still be answered
    /// as the question it was. 「怎么按压」 hits the S6 flow fast path as
    /// `continue_cpr` today -- that is, asking how to compress silently starts the
    /// metronome. The guard refuses it and L1 answers it instead.
    @Test("a refused fact can still resolve as a question")
    func refusedFactCanStillResolveAsQuestion() {
        let resolved = resolve("怎么按压", .s6CprReady)
        #expect(resolved.intent == .askNextStep)
        #expect(resolved.source == .stageAnswer)
        #expect(resolved.escalationReason == .stageAnswerFastPath)
        #expect(!resolved.needsClarification)
        #expect(resolved.recovery?.refusedIntent == Intent("continue_cpr"))
        #expect(resolved.recovery?.stageAnswerScore != nil)
    }

    // MARK: - L1 and L2

    @Test("the stage answer set catches what the table and the rewrites both miss")
    func stageAnswersCatchTheRest() {
        let cases: [(String, AgentStage, Intent)] = [
            ("咋叫都不吭声", .s2CheckResponse, .patientUnresponsive),
            ("鼻子底下没风", .s3CheckBreathing, .noNormalBreathing),
            ("张着嘴吸不进去", .s3CheckBreathing, .agonalBreathing),
            ("手叠好了", .s6CprReady, Intent("continue_cpr")),
            ("还得按多长时间", .s7CprLoop, Intent("ask_can_stop")),
            ("除颤的东西来了", .s7CprLoop, .aedAvailable),
            ("呼吸又停了", .monitorBreathing, Intent("continue_cpr")),
        ]
        for (text, stage, expected) in cases {
            let resolved = resolve(text, stage)
            #expect(resolved.intent == expected, "\(text) -> \(resolved.intent?.rawValue ?? "nil")")
        }
    }

    // MARK: - Off-stage arbitration

    /// The flat 21-rule table has no notion of stage, so it answers questions nobody
    /// asked. All three of these come from one unanchored alternation in
    /// `signs_of_life`, and the third has the polarity inverted: 「他又**不动了**」
    /// means the monitored patient has deteriorated and compressions must restart,
    /// but it contains 「动了」 and so reads as recovery.
    ///
    /// The scorer is stage-scoped by construction, which is why letting it arbitrate
    /// is the narrowest fix reachable without editing `stt.js` (a shared truth source
    /// that would have to change on all three platforms at once).
    @Test("an answer to a question the stage never asked is re-decided")
    func offStageAnswersAreReDecided() {
        let cases: [(String, AgentStage, Intent, Intent)] = [
            // text, stage, what the flat table says, what the stage actually admits
            ("手动了一下", .s2CheckResponse, .signsOfLife, .patientResponsive),
            ("他睁眼看我了", .s2CheckResponse, .signsOfLife, .patientResponsive),
            ("半天才动一下胸口", .s3CheckBreathing, .signsOfLife, .agonalBreathing),
            ("行动了", .s6CprReady, .signsOfLife, Intent("continue_cpr")),
            ("他又不动了", .monitorResponse, .signsOfLife, Intent("continue_cpr")),
            ("人清醒了", .s7CprLoop, .patientResponsive, .patientRecovered),
        ]
        for (text, stage, tableSays, stageAdmits) in cases {
            #expect(
                IntentResolver.resolve(transcript: text, stage: stage).intent == tableSays,
                "\(text) 的基线行为变了，这条用例的前提没了"
            )
            let resolved = resolve(text, stage)
            #expect(resolved.intent == stageAdmits, "\(text) -> \(resolved.intent?.rawValue ?? "nil")")
            #expect(resolved.source == .stageAnswer, "\(text)")
        }
    }

    /// The bound on the rule above: an **on-topic** deterministic answer is
    /// untouchable. Arbitration may only ever replace an answer this stage's question
    /// does not admit.
    @Test("an on-topic deterministic answer is never arbitrated away")
    func onTopicAnswersAreNeverArbitrated() {
        for (text, stage) in [
            ("他没有呼吸", AgentStage.s3CheckBreathing),
            ("他没有反应", .s2CheckResponse),
            ("他又喘气了", .s7CprLoop),
            ("除颤仪来了", .s7CprLoop),
        ] {
            let before = IntentResolver.resolve(transcript: text, stage: stage)
            #expect(resolve(text, stage).intent == before.intent, "\(text)")
        }
    }

    /// The S6 confirmation gate, and the reason it had the worst recall of any group
    /// before this landed.
    ///
    /// `compressions_reported` and `step_done` are nominally on-topic at S6 -- both
    /// are in its `allowed_intents` -- but neither writes `cpr_state.started`, and
    /// that is the only thing `stateMachine.js` accepts for S6 -> S7. So the coach
    /// stays at S6, re-emits the same line, and `ThrottleChecker.isRepeatTts` blanks
    /// it: **the rescuer says 「那我按了啊」 and hears nothing back**, which is the
    /// reported symptom exactly.
    ///
    /// `src/voice/service.js` already solved this with
    /// `READINESS_FAST_PATH_OVERRIDABLE_INTENTS`; that layer simply was never ported
    /// to either mobile platform, because it lives in the service rather than in
    /// `intentResolver.js` and the conformance corpus therefore never covered it.
    @Test("S6 folds its advance-compatible intents into the readiness gate")
    func s6FoldsAdvanceCompatibleIntents() {
        for text in ["那我按了啊", "来我压了", "手叠好了", "跪好了", "可以了可以了", "现在压是吧，我压了"] {
            let resolved = resolve(text, .s6CprReady)
            #expect(
                resolved.intent == Intent("continue_cpr"),
                "\(text) -> \(resolved.intent?.rawValue ?? "nil")"
            )
        }
    }

    /// The bound on *that* rule: an utterance that carries a clinical observation as
    /// well as a readiness signal must keep the observation. Flattening 「我好了，但是
    /// 他没有呼吸」 into `continue_cpr` would discard the breathing finding.
    @Test("a readiness signal carrying an observation keeps the observation")
    func readinessCarryingAnObservationKeepsIt() {
        #expect(resolve("我好了，但是他没有呼吸", .s6CprReady).intent == .noNormalBreathing)
    }

    /// `BreathingNluClassifier` has been fully ported, with two test files, and until
    /// now nothing in production called it -- grep found only test references, while
    /// Android wires the equivalent at `LiveSessionViewModel.attachEdgeGemmaAgent`.
    /// It self-gates to S3, so wiring it costs one call on a miss.
    @Test("the ported breathing classifier is reachable at S3 and nowhere else")
    func breathingNluIsWiredAtS3() {
        let s3 = resolve("他张着嘴一抽一抽的", .s3CheckBreathing)
        #expect(s3.intent != nil)
        #expect(s3.source == .breathingNlu || s3.source == .stageAnswer)

        // The same words at S7 must not reach the breathing classifier: its patterns
        // were validated for the S3 question only.
        #expect(resolve("他张着嘴一抽一抽的", .s7CprLoop).source != .breathingNlu)
    }
}
