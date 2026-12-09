import Testing
import Foundation
import FirstAidDomain
import FirstAidRouting
@testable import FirstAidLiveCore

/// L3: the staged clarification.
///
/// The behaviour under test is "a miss is never silent", so most of these assert on
/// what gets *said* and when, not on any state change -- this layer deliberately
/// produces no `PerceptionEvent` and cannot move the protocol.
@Suite("Clarify prompter")
struct ClarifyPrompterTests {

    let table = ClarifyPrompter.Table.shared

    /// A miss: no intent, and the resolver asked for clarification.
    func miss() -> ResolvedIntent {
        ResolvedIntent(
            intent: nil, rawIntent: nil, slots: [:], confidence: 0,
            source: .regex, needsClarification: true, escalated: false,
            classification: IntentClassification(intent: nil, score: 0, candidates: []),
            rawClassification: IntentClassification(intent: nil, score: 0, candidates: []),
            escalationReason: .regexMiss, fallbackReason: nil
        )
    }

    /// A committed fact.
    func hit(_ intent: Intent) -> ResolvedIntent {
        ResolvedIntent(
            intent: intent, rawIntent: intent, slots: [:], confidence: 0.9,
            source: .stt, needsClarification: false, escalated: false,
            classification: IntentClassification(intent: intent, score: 0.9, candidates: []),
            rawClassification: IntentClassification(intent: intent, score: 0.9, candidates: []),
            escalationReason: .regexConfident, fallbackReason: nil
        )
    }

    @Test("the prompt table loads")
    func tableLoads() {
        #expect(table.isAvailable, "knowledge/clarify_prompts.json 没打进资源包")
    }

    /// The point of the whole layer. Today a missed word at S3 produces nothing at
    /// all: the stage does not change, the same guidance is re-emitted, and
    /// `ThrottleChecker.isRepeatTts` blanks it as a repeat inside 60s.
    @Test("the first miss speaks immediately")
    func firstMissSpeaksImmediately() {
        var prompter = ClarifyPrompter()
        guard case .speak(let prompt) = prompter.decide(
            resolved: miss(), stage: .s3CheckBreathing, nowMs: 0
        ) else {
            Issue.record("第一次没命中必须出声")
            return
        }
        #expect(prompt.missCount == 1)
        #expect(!prompt.isTapGuidance)
        #expect(!prompt.text.isEmpty)
    }

    /// 「我没听懂」 tells the rescuer nothing, so the second attempt is a coin flip on
    /// the same vocabulary. The question has to name the answers that will work --
    /// and the ones it names are the ones `stage_answers.json` scores against.
    @Test("the question is specific to the stage")
    func questionIsStageSpecific() {
        var atS3 = ClarifyPrompter()
        var atS5 = ClarifyPrompter()
        guard
            case .speak(let s3) = atS3.decide(resolved: miss(), stage: .s3CheckBreathing, nowMs: 0),
            case .speak(let s5) = atS5.decide(resolved: miss(), stage: .s5CallEmergency, nowMs: 0)
        else {
            Issue.record("两个阶段都应该出声")
            return
        }
        #expect(s3.text.contains("呼吸"))
        #expect(s5.text.contains("120"))
        #expect(s3.text != s5.text)
    }

    /// Second consecutive miss: stop asking and point at the button that is already
    /// on screen. Voice is not working for this rescuer; continuing to interrogate
    /// them costs compressions.
    @Test("the second consecutive miss points at the button")
    func secondMissPointsAtTheButton() {
        var prompter = ClarifyPrompter()
        _ = prompter.decide(resolved: miss(), stage: .s3CheckBreathing, nowMs: 0)
        guard case .speak(let prompt) = prompter.decide(
            resolved: miss(), stage: .s3CheckBreathing, nowMs: 10_000
        ) else {
            Issue.record("第二次没命中必须给出按钮出路")
            return
        }
        #expect(prompt.missCount == 2)
        #expect(prompt.button == .markNoNormalBreathing)
        #expect(prompt.isTapGuidance)
    }

    /// The S3 tap line is phrased as a condition (「如果他没有正常呼吸，就点…」) rather
    /// than an instruction. Pointing at an affordance is guidance; telling the
    /// rescuer which clinical fact to report would be diagnosing for them.
    @Test("the S3 tap guidance stays conditional")
    func s3TapGuidanceStaysConditional() {
        var prompter = ClarifyPrompter()
        _ = prompter.decide(resolved: miss(), stage: .s3CheckBreathing, nowMs: 0)
        guard case .speak(let prompt) = prompter.decide(
            resolved: miss(), stage: .s3CheckBreathing, nowMs: 10_000
        ) else {
            Issue.record("expected tap guidance")
            return
        }
        #expect(prompt.text.contains("如果"))
    }

    /// A stage with no button has nothing to point at, so it keeps re-asking on the
    /// longer interval rather than inventing an affordance.
    @Test("a stage without a button keeps asking")
    func stageWithoutButtonKeepsAsking() {
        var prompter = ClarifyPrompter()
        _ = prompter.decide(resolved: miss(), stage: .s7CprLoop, nowMs: 0)
        guard case .speak(let prompt) = prompter.decide(
            resolved: miss(), stage: .s7CprLoop, nowMs: 60_000
        ) else {
            Issue.record("expected a second prompt")
            return
        }
        #expect(prompt.button == nil)
        #expect(prompt.missCount == 2)
    }

    @Test("consecutive prompts are throttled but the streak still advances")
    func throttlingDoesNotDelayEscalation() {
        var prompter = ClarifyPrompter()
        _ = prompter.decide(resolved: miss(), stage: .s2CheckResponse, nowMs: 0)

        guard case .throttled = prompter.decide(
            resolved: miss(), stage: .s2CheckResponse, nowMs: 500
        ) else {
            Issue.record("500ms 内的第二次追问必须被节流")
            return
        }
        // Throttled, but counted: a rescuer whose recogniser fires every second must
        // still reach the tap escalation.
        #expect(prompter.missStreak == 2)

        guard case .speak(let prompt) = prompter.decide(
            resolved: miss(), stage: .s2CheckResponse, nowMs: 60_000
        ) else {
            Issue.record("节流窗口过后必须出声")
            return
        }
        #expect(prompt.isTapGuidance)
    }

    @Test("a committed fact clears the streak and says nothing")
    func committedFactIsSilent() {
        var prompter = ClarifyPrompter()
        _ = prompter.decide(resolved: miss(), stage: .s2CheckResponse, nowMs: 0)
        #expect(prompter.missStreak == 1)

        let decision = prompter.decide(
            resolved: hit(.patientUnresponsive), stage: .s2CheckResponse, nowMs: 10_000
        )
        #expect(decision == .silent(.turnProducedFact))
        #expect(prompter.missStreak == 0)
    }

    /// A hedged breathing claim resolves *with* `clarify_breathing` and still needs
    /// the re-ask: it writes no fact, so the stage stays put and the same silence
    /// follows. Keying off `intent == nil` alone would miss it.
    @Test("a clarification-carrying turn still counts as a miss")
    func clarificationCarryingTurnIsAMiss() {
        var prompter = ClarifyPrompter()
        let hedged = ResolvedIntent(
            intent: .clarifyBreathing, rawIntent: .clarifyBreathing, slots: [:], confidence: 0.45,
            source: .stt, needsClarification: true, escalated: true,
            classification: IntentClassification(intent: .clarifyBreathing, score: 0.45, candidates: []),
            rawClassification: IntentClassification(intent: .clarifyBreathing, score: 0.45, candidates: []),
            escalationReason: .uncertainBreathingClaim, fallbackReason: nil
        )
        guard case .speak = prompter.decide(
            resolved: hedged, stage: .s3CheckBreathing, nowMs: 0
        ) else {
            Issue.record("clarify_breathing 不写事实，必须再问一次")
            return
        }
    }

    /// A streak at S2 says nothing about how well S3 is going, and carrying it over
    /// would open S3 straight into "press the button".
    @Test("the streak resets when the stage changes")
    func streakResetsOnStageChange() {
        var prompter = ClarifyPrompter()
        _ = prompter.decide(resolved: miss(), stage: .s2CheckResponse, nowMs: 0)
        _ = prompter.decide(resolved: miss(), stage: .s2CheckResponse, nowMs: 20_000)
        #expect(prompter.missStreak == 2)

        guard case .speak(let prompt) = prompter.decide(
            resolved: miss(), stage: .s3CheckBreathing, nowMs: 40_000
        ) else {
            Issue.record("expected a prompt at the new stage")
            return
        }
        #expect(prompt.missCount == 1)
        #expect(!prompt.isTapGuidance)
    }

    /// S0/S4/S9 expect no spoken answer, so a miss there stays quiet rather than
    /// producing an information-free 「没听清」.
    @Test("stages with no authored question stay silent")
    func unauthoredStagesStaySilent() {
        var prompter = ClarifyPrompter()
        #expect(prompter.decide(resolved: miss(), stage: .s4SuspectedArrest, nowMs: 0)
            == .silent(.stageHasNoPrompt))
        #expect(prompter.decide(resolved: miss(), stage: .s9Handover, nowMs: 1000)
            == .silent(.stageHasNoPrompt))
    }

    @Test("a tap clears the streak")
    func tapClearsTheStreak() {
        var prompter = ClarifyPrompter()
        _ = prompter.decide(resolved: miss(), stage: .s3CheckBreathing, nowMs: 0)
        prompter.noteHandled()
        #expect(prompter.missStreak == 0)
    }

    // MARK: - What gets spoken

    /// Every authored line stays inside the TTS budget
    /// (`recommended_tts_max_zh_chars` = 30 in `src/engine/actionValidator.js`). The
    /// validator does not police this one -- it only checks Gemma-sourced actions --
    /// but the reason for the limit, not blocking the first response with a long
    /// sentence, applies to a clarification more than to anything else.
    @Test("every authored line fits the TTS budget")
    func authoredLinesFitTheTtsBudget() {
        var prompter = ClarifyPrompter()
        for stage in AgentStage.allCases where table.authoredStages.contains(stage.rawValue) {
            prompter.reset()
            for expectedMiss in 1...2 {
                let now = Int64(expectedMiss) * 60_000
                guard case .speak(let prompt) = prompter.decide(
                    resolved: miss(), stage: stage, nowMs: now
                ) else {
                    Issue.record("\(stage.rawValue) 第 \(expectedMiss) 次应当出声")
                    continue
                }
                let count = ClarifyPrompter.Table.zhCharCount(prompt.text)
                #expect(count <= table.maxZhChars, "\(stage.rawValue): \(count) 字 -- \(prompt.text)")
                #expect(!prompt.secondary.isEmpty, "\(stage.rawValue) 缺少屏幕提示")
            }
        }
    }

    /// The action is hand-built rather than reduced, and must be inert: no stage, no
    /// next_stage, nothing that could advance the protocol. It also must not be
    /// `critical`, which `TtsSink` maps to `interrupt` -- cutting off a compression
    /// instruction to ask a question is the wrong trade.
    @Test("the spoken action cannot move the protocol")
    func spokenActionIsInert() {
        var prompter = ClarifyPrompter()
        guard case .speak(let prompt) = prompter.decide(
            resolved: miss(), stage: .s3CheckBreathing, nowMs: 0
        ) else {
            Issue.record("expected a prompt")
            return
        }
        let action = ClarifyPrompter.action(for: prompt)
        #expect(action["stage"] == nil)
        #expect(action["next_stage"] == nil)
        #expect(action["tool_actions"] == nil)
        #expect(action["priority"]?.stringValue == "normal")
        #expect(action["tts"]?["text"]?.stringValue == prompt.text)
        // The keys UiSink actually reads.
        #expect(action["ui"]?["main_text"]?.stringValue == prompt.text)
        #expect(action["ui"]?["secondary_text"]?.stringValue == prompt.secondary)
    }

    @Test("the tap prompt carries a button the UI can render")
    func tapPromptCarriesARenderableButton() {
        var prompter = ClarifyPrompter()
        _ = prompter.decide(resolved: miss(), stage: .s6CprReady, nowMs: 0)
        guard case .speak(let prompt) = prompter.decide(
            resolved: miss(), stage: .s6CprReady, nowMs: 60_000
        ) else {
            Issue.record("expected tap guidance")
            return
        }
        let button = ClarifyPrompter.action(for: prompt)["ui"]?["primary_button"]
        #expect(button?["action"]?.stringValue == RescuerButton.markCprReady.rawValue)
        #expect(button?["label"]?.stringValue?.isEmpty == false)
    }
}
