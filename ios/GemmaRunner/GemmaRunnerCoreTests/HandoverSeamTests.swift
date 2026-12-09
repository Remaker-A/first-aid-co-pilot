import Testing
@testable import GemmaRunnerCore

@Suite("Handover narrative seam")
struct HandoverSeamTests {
    @Test("Handover uses the fixed budget, cap and priority")
    func seamConfiguration() {
        let config = SeamCatalog.config(for: .handoverNarrative)
        #expect(config.budgetMs == 8_000)
        #expect(config.p95GateMs == 8_000)
        #expect(config.maxOutputTokens == 192)
        #expect(EngineBudget.handoverPromptTokenBudget == 576)
        #expect(EngineBudget.handoverPromptTokenBudget + 192 == EngineBudget.liveMaxNumTokens)
        #expect(SeamKind.resolveIntent.androidPriority == 0)
        #expect(SeamKind.answerOpenQuestion.androidPriority == 1)
        #expect(SeamKind.handoverNarrative.androidPriority == 2)
        #expect(SeamKind.polish.androidPriority == 3)
    }

    @Test("Compact prompt contains the deterministic report but not facts JSON")
    func compactPrompt() {
        let report = "患者无反应，CPR 已进行 5 分钟，共按压 240 次。"
        let prompt = SeamPromptBuilder.handoverNarrativePrompt(deterministicReport: report)
        #expect(prompt.contains(report))
        #expect(!prompt.contains("HANDOVER_FACTS_JSON"))
        #expect(!prompt.contains("\"facts\""))
    }

    @Test(arguments: [
        "",
        "第一行\n第二行",
        "{\"narrative\":\"交接\"}",
        "```\n交接\n```",
        String(repeating: "患", count: 121),
    ])
    func formatGuardRejectsInvalidOutput(raw: String) {
        #expect(!HandoverNarrativeResponseGuard.validate(raw).accepted)
    }

    @Test("Format guard accepts one compact Chinese line")
    func formatGuardAcceptsCompactLine() {
        let result = HandoverNarrativeResponseGuard.validate(
            "患者无反应且无正常呼吸，已持续按压，120 已呼叫。"
        )
        #expect(result.accepted)
        #expect(result.text.contains("患者无反应"))
    }
}
