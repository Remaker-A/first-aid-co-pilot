import Foundation
import Testing
import FirstAidDomain
import FirstAidRouting
@testable import FirstAidLiveCore

@Suite("Controlled open-question policy")
struct OpenQuestionPolicyTests {
    private func resolution(
        _ intent: Intent? = nil,
        needsClarification: Bool = true
    ) -> ResolvedIntent {
        let classification = IntentClassification(
            intent: intent,
            score: intent == nil ? 0 : 0.9,
            candidates: []
        )
        return ResolvedIntent(
            intent: intent,
            rawIntent: intent,
            slots: [:],
            confidence: intent == nil ? 0 : 0.9,
            source: .regex,
            needsClarification: needsClarification,
            escalated: false,
            classification: classification,
            rawClassification: classification,
            escalationReason: intent == nil ? .regexMiss : .regexConfident,
            fallbackReason: nil
        )
    }

    private func plan(
        _ question: String,
        stage: AgentStage = .s7CprLoop,
        intent: Intent? = nil,
        nowMs: Int64 = 1_000
    ) -> OpenQuestionPlan? {
        OpenQuestionPolicy().plan(
            question: question,
            stage: stage,
            resolved: resolution(intent, needsClarification: intent == nil),
            questionID: "question-1",
            nowMs: nowMs
        )
    }

    @Test("the knowledge table loads all six reviewed categories")
    func tableLoads() {
        #expect(OpenQuestionPolicy.Table.shared.isAvailable)
        #expect(Set(OpenQuestionPolicy.Table.shared.authoredCategories) == Set(OpenQuestionCategory.allCases))
    }

    @Test(
        "each approved category produces a reviewed answer and a bounded model focus",
        arguments: [
            ("他为什么会突然倒下？", OpenQuestionCategory.cause),
            ("旁边的人现在能帮我做什么？", OpenQuestionCategory.bystanderRoles),
            ("有人拿着AED，怎么配合我？", OpenQuestionCategory.aedAssistance),
            ("救护车到之前我该做什么？", OpenQuestionCategory.waitingForEms),
            ("现在要通知家属吗？", OpenQuestionCategory.notifyFamily),
            ("我太紧张了，快撑不住了", OpenQuestionCategory.rescuerDistress),
        ]
    )
    func approvedCategories(_ input: (String, OpenQuestionCategory)) {
        guard let result = plan(input.0) else {
            Issue.record("approved open question should produce a plan")
            return
        }
        #expect(result.category == input.1)
        #expect(result.modelEligible)
        #expect(!result.ruleAnswer.isEmpty)
        #expect(!result.supplementFocus.isEmpty)
        #expect(!result.allowedAnchors.isEmpty)
        #expect(!result.forbiddenTerms.isEmpty)
        #expect(result.questionID == "question-1")
        #expect(result.stage == .s7CprLoop)
    }

    @Test("specific categories win over the generic why category")
    func specificCategoryPrecedence() {
        #expect(plan("为什么救护车还没到？")?.category == .waitingForEms)
    }

    @Test("CPR answers always preserve continuous compressions")
    func cprAnswersKeepCompressions() {
        for categoryQuestion in [
            "他为什么会突然倒下？",
            "旁边的人能做什么？",
            "AED来了怎么配合？",
            "救护车到之前怎么办？",
            "要通知家属吗？",
            "我累得撑不住了",
        ] {
            let result = plan(categoryQuestion)
            #expect(result?.ruleAnswer.contains("继续按压") == true)
            #expect(result?.isCprLive == true)
        }
    }

    @Test("non-CPR answers restate the current safe step")
    func nonCprAnswersRestateStage() {
        let result = plan("旁边的人能帮什么？", stage: .s3CheckBreathing)
        #expect(result?.category == .bystanderRoles)
        #expect(result?.ruleAnswer.contains("检查呼吸") == true)
        #expect(result?.isCprLive == false)
    }

    @Test("pre-compression arrest stages do not falsely claim compressions are underway")
    func preCompressionStagesUseCurrentStep() {
        let call = plan("救护车到之前怎么办？", stage: .s5CallEmergency)
        let ready = plan("旁边的人能帮什么？", stage: .s6CprReady)
        #expect(call?.isCprLive == false)
        #expect(call?.ruleAnswer.contains("拨打120") == true)
        #expect(!((call?.ruleAnswer.contains("继续按压")) ?? true))
        #expect(ready?.isCprLive == false)
        #expect(ready?.ruleAnswer.contains("准备按压") == true)
    }

    @Test(
        "existing deterministic facts and fixed questions stay on their original path",
        arguments: [
            Intent.noNormalBreathing,
            Intent.askAedHelp,
            Intent.askEmergencyCall,
            Intent.askNextStep,
            Intent("ask_cpr_quality"),
            Intent("ask_can_stop"),
            Intent("ask_aed_cpr_alternation"),
        ]
    )
    func deterministicIntentWins(_ intent: Intent) {
        #expect(plan("为什么？", intent: intent) == nil)
    }

    @Test("a question-shaped fact is not reinterpreted by feature C")
    func interrogativeFactDoesNotTrigger() {
        #expect(plan("他是不是没有正常呼吸？", stage: .s3CheckBreathing, intent: .noNormalBreathing) == nil)
    }

    @Test(
        "unclear diagnostic and out-of-scope questions get rule-only fallback",
        arguments: [
            "这到底是什么情况？",
            "他是不是心肌梗死？",
            "婴儿溺水后应该怎么办？",
        ]
    )
    func fallbackNeverCallsModel(_ question: String) {
        guard let result = plan(question) else {
            Issue.record("question-shaped input should get the safe fallback")
            return
        }
        #expect(result.category == nil)
        #expect(!result.modelEligible)
        #expect(result.supplementFocus.isEmpty)
        #expect(result.allowedAnchors.isEmpty)
        #expect(result.ruleAnswer.contains("继续按压"))
    }

    @Test("non-CPR fallback also restates the current safe step")
    func nonCprFallbackRestatesStage() {
        let result = plan("他是不是心肌梗死？", stage: .s5CallEmergency)
        #expect(result?.category == nil)
        #expect(result?.modelEligible == false)
        #expect(result?.ruleAnswer.contains("拨打120") == true)
        #expect(result?.ruleAnswer.contains("继续按压") == false)
    }

    @Test("a plain unresolved statement is not treated as an open question")
    func statementDoesNotTrigger() {
        #expect(plan("今天外面下雨") == nil)
    }

    @Test("an approved category outside its authored stages falls back without a model request")
    func stageScopeFailsClosed() {
        let result = plan("为什么会这样？", stage: .s9Handover)
        #expect(result?.category == nil)
        #expect(result?.modelEligible == false)
    }

    @Test("plans carry independent visual and speech expiry deadlines")
    func expiryDeadlines() {
        let result = plan("为什么会这样？", nowMs: 5_000)
        #expect(result?.createdAtMs == 5_000)
        #expect(result?.speechExpiresAtMs == 10_000)
        #expect(result?.visibleExpiresAtMs == 20_000)
    }
}
