import Testing
import FirstAidDomain
@testable import FirstAidLiveCore

@Suite("Open-question card state")
struct OpenQuestionCardStateTests {
    private func plan(
        id: String = "q1",
        stage: AgentStage = .s3CheckBreathing,
        nowMs: Int64 = 1_000,
        eligible: Bool = true
    ) -> OpenQuestionPlan {
        OpenQuestionPlan(
            questionID: id,
            question: "旁边的人还能做什么？",
            stage: stage,
            category: eligible ? .bystanderRoles : nil,
            ruleAnswer: "先检查呼吸是否正常，让旁人拨打120并取AED。",
            supplementFocus: eligible ? "补充分工" : "",
            allowedAnchors: eligible ? ["旁人"] : [],
            forbiddenTerms: ["停止"],
            modelEligible: eligible,
            isCprLive: stage.isCprStage,
            createdAtMs: nowMs,
            speechExpiresAtMs: nowMs + 5_000,
            visibleExpiresAtMs: nowMs + 15_000
        )
    }

    @Test("a reviewed answer is visible before any model call")
    func immediateRuleAnswer() {
        let card = OpenQuestionCardState(plan: plan())
        #expect(card.phase == .ruleAnswer)
        #expect(card.ruleAnswer.contains("检查呼吸"))
        #expect(card.supplement == nil)
        #expect(card.displayAnswer == "规则先答：\(card.ruleAnswer)")
    }

    @Test("an accepted submission moves to supplementing")
    func supplementing() {
        let card = OpenQuestionCardState(plan: plan()).markSupplementing()
        #expect(card.phase == .supplementing)
        #expect(card.displayAnswer == "Gemma 本地补充中：\(card.ruleAnswer)")
    }

    @Test("only the same question and stage may apply a supplement")
    func contextIdentity() {
        let card = OpenQuestionCardState(plan: plan()).markSupplementing()
        let accepted = OpenQuestionAnswerResult(
            questionID: "q1",
            stage: AgentStage.s3CheckBreathing.rawValue,
            supplement: "让旁人准备轮换",
            latencyMs: 120,
            status: .supplemented
        )
        let supplemented = card.applying(
            accepted, currentStage: .s3CheckBreathing, nowMs: 2_000
        )
        #expect(supplemented?.phase == .supplemented)
        #expect(
            supplemented?.displayAnswer
                == "Gemma 已补充：\(card.ruleAnswer) 让旁人准备轮换"
        )
        #expect(card.applying(accepted, currentStage: .s7CprLoop, nowMs: 2_000) == nil)

        let wrongQuestion = OpenQuestionAnswerResult(
            questionID: "q2",
            stage: AgentStage.s3CheckBreathing.rawValue,
            supplement: "让旁人准备轮换",
            latencyMs: 120,
            status: .supplemented
        )
        #expect(card.applying(wrongQuestion, currentStage: .s3CheckBreathing, nowMs: 2_000) == nil)
    }

    @Test("a late supplement cannot revive an expired card")
    func expiredResult() {
        let card = OpenQuestionCardState(plan: plan()).markSupplementing()
        let response = OpenQuestionAnswerResult(
            questionID: "q1",
            stage: AgentStage.s3CheckBreathing.rawValue,
            supplement: "让旁人准备轮换",
            latencyMs: 120,
            status: .supplemented
        )
        #expect(card.applying(response, currentStage: .s3CheckBreathing, nowMs: 16_001) == nil)
    }

    @Test("decline remains a quiet reviewed-rule fallback")
    func decline() {
        let card = OpenQuestionCardState(plan: plan()).markSupplementing()
        let response = OpenQuestionAnswerResult(
            questionID: "q1",
            stage: AgentStage.s3CheckBreathing.rawValue,
            supplement: nil,
            latencyMs: nil,
            status: .declined
        )
        let result = card.applying(response, currentStage: .s3CheckBreathing, nowMs: 2_000)
        #expect(result?.phase == .degraded)
        #expect(result?.displayAnswer == "安全降级：\(card.ruleAnswer)")
    }

    @Test("speech starts only while idle current unexpired and outside the 120 sheet")
    func speechGate() {
        let ticket = OpenQuestionSpeechTicket(
            questionID: "q1",
            stage: .s3CheckBreathing,
            expiresAtMs: 6_000
        )
        #expect(OpenQuestionSpeechPolicy.canStart(
            ticket, currentQuestionID: "q1", currentStage: .s3CheckBreathing,
            nowMs: 5_999, isSpeaking: false, emergencyCallPresented: false
        ))
        #expect(!OpenQuestionSpeechPolicy.canStart(
            ticket, currentQuestionID: "q2", currentStage: .s3CheckBreathing,
            nowMs: 5_999, isSpeaking: false, emergencyCallPresented: false
        ))
        #expect(!OpenQuestionSpeechPolicy.canStart(
            ticket, currentQuestionID: "q1", currentStage: .s7CprLoop,
            nowMs: 5_999, isSpeaking: false, emergencyCallPresented: false
        ))
        #expect(!OpenQuestionSpeechPolicy.canStart(
            ticket, currentQuestionID: "q1", currentStage: .s3CheckBreathing,
            nowMs: 6_001, isSpeaking: false, emergencyCallPresented: false
        ))
        #expect(!OpenQuestionSpeechPolicy.canStart(
            ticket, currentQuestionID: "q1", currentStage: .s3CheckBreathing,
            nowMs: 5_999, isSpeaking: true, emergencyCallPresented: false
        ))
        #expect(!OpenQuestionSpeechPolicy.canStart(
            ticket, currentQuestionID: "q1", currentStage: .s3CheckBreathing,
            nowMs: 5_999, isSpeaking: false, emergencyCallPresented: true
        ))
    }
}
