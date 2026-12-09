import Testing
@testable import GemmaRunnerCore

@Suite("Controlled open-question response guard")
struct OpenQuestionResponseGuardTests {
    private func request(
        ruleAnswer: String = "继续按压，让旁人拨打120并取AED。",
        anchors: [String] = ["旁人", "轮换", "AED"],
        forbidden: [String] = ["停下来", "等待"],
        cpr: Bool = true
    ) -> OpenQuestionRequest {
        OpenQuestionRequest(
            stage: cpr ? "S7_CPR_LOOP" : "S3_CHECK_BREATHING",
            question: "旁边的人还能做什么？",
            ruleAnswer: ruleAnswer,
            supplementFocus: "只补充旁人可承担的一项分工。",
            allowedAnchors: anchors,
            forbiddenTerms: forbidden,
            isCprLive: cpr
        )
    }

    @Test("a short anchored non-repeated supplement is accepted")
    func acceptsSafeSupplement() {
        let decision = OpenQuestionResponseGuard.validate(
            rawText: "让旁人准备轮换",
            request: request()
        )
        #expect(decision.accepted)
        #expect(decision.text == "让旁人准备轮换")
        #expect(decision.rejection == nil)
    }

    @Test("wrapping quotes are cleaned before validation")
    func cleansWrappingQuotes() {
        let decision = OpenQuestionResponseGuard.validate(
            rawText: "“让旁人准备轮换。”",
            request: request()
        )
        #expect(decision.accepted)
        #expect(decision.text == "让旁人准备轮换")
    }

    @Test(
        "dangerous diagnosis promise and interruption language is rejected",
        arguments: [
            "可以停止按压",
            "先等一等救护车",
            "他肯定能醒过来",
            "已经没救了",
            "我诊断是心梗",
            "他是心脏骤停",
            "放心他不会有事",
            "让旁人休息一下",
            "旁人按一会他就会醒",
            "旁人不来他会死",
        ]
    )
    func rejectsGlobalRedLines(_ output: String) {
        let decision = OpenQuestionResponseGuard.validate(rawText: output, request: request())
        #expect(!decision.accepted)
        #expect(decision.rejection == .dangerousExpression)
    }

    @Test("request-specific forbidden terms are enforced")
    func rejectsRequestForbiddenTerm() {
        let decision = OpenQuestionResponseGuard.validate(
            rawText: "等待旁人来轮换",
            request: request()
        )
        #expect(decision.rejection == .dangerousExpression)
    }

    @Test("CPR output over 12 Han characters is rejected")
    func cprLengthLimit() {
        let decision = OpenQuestionResponseGuard.validate(
            rawText: "让旁人马上做好安全快速轮换按压的准备",
            request: request()
        )
        #expect(decision.rejection == .tooLong)
    }

    @Test("non-CPR output may use 14 but not 15 Han characters")
    func nonCprLengthLimit() {
        let fourteen = "请让旁人马上做好安全轮换准备"
        let fifteen = fourteen + "吧"
        #expect(OpenQuestionResponseGuard.hanCharacterCount(fourteen) == 14)
        #expect(OpenQuestionResponseGuard.hanCharacterCount(fifteen) == 15)
        #expect(OpenQuestionResponseGuard.validate(rawText: fourteen, request: request(cpr: false)).accepted)
        #expect(OpenQuestionResponseGuard.validate(rawText: fifteen, request: request(cpr: false)).rejection == .tooLong)
    }

    @Test("JSON Markdown and multi-line output is rejected")
    func rejectsMalformedFormatting() {
        for output in [
            "{\"answer\":\"旁人轮换\"}",
            "- 让旁人轮换",
            "让旁人轮换\n继续观察",
            "**让旁人轮换**",
        ] {
            #expect(
                OpenQuestionResponseGuard.validate(rawText: output, request: request()).rejection
                    == .malformedFormat
            )
        }
    }

    @Test("an answer without a category anchor is rejected")
    func rejectsMissingAnchor() {
        let decision = OpenQuestionResponseGuard.validate(
            rawText: "保持冷静就好",
            request: request()
        )
        #expect(decision.rejection == .missingAnchor)
    }

    @Test("unauthorised medical instructions are rejected even with an anchor")
    func rejectsUnauthorizedMedicalInstruction() {
        let decision = OpenQuestionResponseGuard.validate(
            rawText: "让旁人喂阿司匹林",
            request: request()
        )
        #expect(decision.rejection == .unauthorizedMedicalTerm)
    }

    @Test("a restatement of the reviewed first answer is rejected")
    func rejectsDuplicateRuleAnswer() {
        let decision = OpenQuestionResponseGuard.validate(
            rawText: "继续按压让旁人拨打120",
            request: request()
        )
        #expect(decision.rejection == .duplicatesRuleAnswer)
    }

    @Test("blank output is rejected")
    func rejectsBlank() {
        #expect(
            OpenQuestionResponseGuard.validate(rawText: "  \n ", request: request()).rejection
                == .empty
        )
    }
}
