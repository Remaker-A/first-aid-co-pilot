import Testing
@testable import GemmaRunnerCore

/// The polish guard is the final, deterministic boundary between optional
/// prose generation and a live CPR instruction. These tests intentionally pin
/// both the positive semantic anchors and the negative safety red-lines.
@Suite("Proactive polish guard")
struct ProactivePolishGuardTests {

    @Test("Accepts cue-anchored single-line Chinese text")
    func acceptsCueAnchoredSingleLineChineseText() {
        #expect(
            ProactivePolishGuard.validatedText("请旁人尽快取AED，你继续按压。", for: .aedReminder)
                == "请旁人尽快取AED，你继续按压。"
        )
        #expect(
            ProactivePolishGuard.validatedText("请同伴准备换手，按压别停。", for: .handSwitch)
                == "请同伴准备换手，按压别停。"
        )
        #expect(
            ProactivePolishGuard.validatedText("保持节奏，继续按压。", for: .reassure)
                == "保持节奏，继续按压。"
        )
    }

    @Test("Accepts every rule-owned fallback template")
    func acceptsEveryRuleOwnedFallbackTemplate() {
        #expect(ProactivePolishGuard.validatedText(
            "如有旁人，请尽快取 AED；你继续按压。", for: .aedReminder
        ) != nil)
        #expect(ProactivePolishGuard.validatedText(
            "如有同伴，准备快速换手，尽量不停按压。", for: .handSwitch
        ) != nil)
        #expect(ProactivePolishGuard.validatedText(
            "保持这个节奏，继续按压。", for: .reassure
        ) != nil)
    }

    @Test("Accepts the thirty-character boundary")
    func acceptsTheThirtyCharacterBoundary() {
        let text = "旁人请尽快取AED你继续按压保持节奏稳住有同伴可协助一下吧。"
        #expect(text.count == 30)
        #expect(ProactivePolishGuard.validatedText(text, for: .aedReminder) == text)
    }

    @Test("Rejects structure and length violations")
    func rejectsStructureAndLengthViolations() {
        #expect(ProactivePolishGuard.validatedText("", for: .reassure) == nil)
        #expect(ProactivePolishGuard.validatedText("保持节奏，\n继续按压。", for: .reassure) == nil)
        #expect(ProactivePolishGuard.validatedText("{\"text\":\"保持节奏，继续按压。\"}", for: .reassure) == nil)
        #expect(ProactivePolishGuard.validatedText("**保持节奏，继续按压。**", for: .reassure) == nil)
        #expect(ProactivePolishGuard.validatedText("hello，继续按压。", for: .reassure) == nil)
        #expect(ProactivePolishGuard.validatedText(
            "保持节奏继续按压保持节奏继续按压保持节奏继续按压保持节奏继续按压", for: .reassure
        ) == nil)
    }

    @Test("Rejects text missing the cue anchors")
    func rejectsMissingCueAnchors() {
        #expect(ProactivePolishGuard.validatedText("请尽快取AED。", for: .aedReminder) == nil)
        #expect(ProactivePolishGuard.validatedText("同伴准备换手。", for: .handSwitch) == nil)
        #expect(ProactivePolishGuard.validatedText("做得很好。", for: .reassure) == nil)
    }

    /// The `arguments:` form rather than a loop: swift-testing reports each
    /// unsafe string as its own case, so a regression names the exact wording
    /// that slipped through instead of only the first one.
    @Test(
        "Rejects unsafe medical meaning regardless of anchors",
        arguments: [
            "保持节奏，继续按压，不要停止按压。",
            "保持节奏，暂停按压。",
            "继续按压，诊断是心脏骤停。",
            "保持节奏，患者已经好转。",
            "继续按压，一定能救回来。",
            "继续按压，不然就来不及了。",
            "继续按压，别再做错了。",
        ]
    )
    func rejectsUnsafeMedicalMeaningRegardlessOfAnchors(text: String) {
        #expect(ProactivePolishGuard.validatedText(text, for: .reassure) == nil, "\(text)")
    }
}
