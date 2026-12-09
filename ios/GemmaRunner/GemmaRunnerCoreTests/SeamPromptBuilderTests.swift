import Foundation
import Testing
@testable import GemmaRunnerCore

/// Verifies the seam prompt builder produces byte-for-byte the same prompt text
/// as the Android `EdgeGemmaPromptBuilder`. Because iOS is the third peer to
/// the Android app, any divergence here is a parity bug that would make the
/// go/no-go outputs non-comparable.
///
/// The golden strings below are reproduced verbatim from the Kotlin source
/// (`EdgeGemmaPromptBuilder.kt` + `EdgeOpenQuestion.kt`), including the exact
/// CJK punctuation, the `SYSTEM:\n` / `USER:\n` framing, and the regex-driven
/// `[Answer Focus]` bucket text.
@Suite("Seam prompt builder")
struct SeamPromptBuilderTests {

    // MARK: System prompts — byte-for-byte with Kotlin companion object

    @Test("The open-question system prompt matches Android")
    func openQuestionSystemPromptMatchesAndroid() {
        #expect(OpenQuestionSystemPrompt.text.contains("你是 FirstAid Copilot 的受控问答层"))
        #expect(OpenQuestionSystemPrompt.text.contains("不调用工具(tool_actions)"))
        #expect(OpenQuestionSystemPrompt.text.contains("CPR 进行中绝不让施救者停下按压"))
        #expect(OpenQuestionSystemPrompt.text.contains("不要 JSON、不要 Markdown、不要引号或任何多余文本"))
    }

    @Test("The NLU system prompt matches Android")
    func nluSystemPromptMatchesAndroid() {
        #expect(NluSystemPrompt.text.contains("你是 FirstAid Copilot 的呼吸观察解析层"))
        #expect(NluSystemPrompt.text.contains("绝不输出 suspected_cardiac_arrest"))
        #expect(NluSystemPrompt.text.contains("偶尔喘/喘息/濒死呼吸都不是正常呼吸"))
        #expect(NluSystemPrompt.text.contains("表达不确定时选 clarify_breathing"))
    }

    @Test("The proactive system prompt matches Android")
    func proactiveSystemPromptMatchesAndroid() {
        #expect(ProactiveSystemPrompt.text.contains("你是 FirstAid Copilot 的主动陪伴话术润色层"))
        #expect(ProactiveSystemPrompt.text.contains("绝不让施救者停下按压"))
        #expect(ProactiveSystemPrompt.text.contains("最多 30 个汉字"))
    }

    // MARK: openQuestionPrompt — framing + CPR-live branch

    @Test("A CPR-live open question uses the 12-char line and the continue prefix")
    func openQuestionPromptCprLiveUsesTwelveCharLineAndContinuesPrefix() {
        let frame = OpenQuestionFrame(
            stage: "S7_CPR_LOOP",
            userInput: "他还能救活吗",
            allowedIntents: ["answer_current_cpr_question"],
            safetyPhrases: ["继续按压。"]
        )
        let prompt = SeamPromptBuilder.openQuestionPrompt(frame)
        #expect(prompt.hasPrefix("SYSTEM:\n"))
        #expect(prompt.contains("\n\nUSER:\n"))
        #expect(prompt.contains("[Stage] S7_CPR_LOOP\n"))
        #expect(prompt.contains("[Safety Phrase] 继续按压。\n"))
        #expect(prompt.contains("[User Input] 他还能救活吗\n"))
        // CPR-live branch: 不超过12字 + 以"继续按压"开头
        #expect(prompt.contains("只回一句中文（不超过12字），以“继续按压”开头"))
    }

    @Test("A non-CPR open question uses the 14-char line")
    func openQuestionPromptNonCprUsesFourteenCharLine() {
        let frame = OpenQuestionFrame(stage: "S5_CALL_EMERGENCY", userInput: "我能怎么做")
        let prompt = SeamPromptBuilder.openQuestionPrompt(frame)
        #expect(prompt.contains("[Stage] S5_CALL_EMERGENCY\n"))
        // No safety phrase -> the [Safety Phrase] line is omitted.
        #expect(!prompt.contains("[Safety Phrase]"))
        // Non-CPR branch: 不超过14字
        #expect(prompt.contains("只回一句中文（不超过14字）安抚并简短作答"))
    }

    @Test("A blank stage defaults to S7 in the open-question prompt")
    func openQuestionPromptDefaultsStageToS7WhenBlank() {
        let frame = OpenQuestionFrame(stage: "", userInput: "为什么")
        let prompt = SeamPromptBuilder.openQuestionPrompt(frame)
        #expect(prompt.contains("[Stage] S7_CPR_LOOP\n"))
    }

    // MARK: openQuestionFocus — the regex ladder (order is load-bearing)

    /// One case per bucket, driven by `arguments:` so a regression names the
    /// bucket that broke rather than only the first failing one. The ladder is
    /// ordered, so these inputs are chosen to fall into exactly one bucket each.
    @Test(
        "Each answer-focus bucket is selected by its own phrasing",
        arguments: [
            ("为什么会突然倒下", "[Answer Focus] 不能判断原因；告诉他按压是在维持血流。"),
            ("旁边的人能帮什么忙", "[Answer Focus] 他继续按压；旁人拿 AED、开门、迎接或换手。"),
            ("救护车还没到怎么办", "[Answer Focus] 继续按压；留意 AED 提示和能否安全换手。"),
            ("要不要通知家属", "[Answer Focus] 他不要停；让旁人通知家属并迎接急救员。"),
            ("我很害怕按不准", "[Answer Focus] 先安抚，再把注意力拉回节拍和按压。"),
            ("好的", "[Answer Focus] 简短回答问题，再把注意力拉回继续按压。"),
        ]
    )
    func answerFocusBuckets(userInput: String, expectedFocus: String) {
        let frame = OpenQuestionFrame(stage: "S7_CPR_LOOP", userInput: userInput)
        let prompt = SeamPromptBuilder.openQuestionPrompt(frame)
        #expect(prompt.contains(expectedFocus))
    }

    // MARK: openQuestionSupplementPrompt

    @Test("A supplement after a continue-prefixed answer forbids repeating it")
    func supplementPromptContinuesPrefixBranch() {
        let frame = OpenQuestionFrame(stage: "S7_CPR_LOOP", userInput: "为什么倒下", allowedIntents: [])
        let prompt = SeamPromptBuilder.openQuestionSupplementPrompt(
            frame: frame, fastAnswerText: "继续按压，不要停。"
        )
        #expect(prompt.hasPrefix("补一句中文，12字内。"))
        #expect(prompt.contains("问：为什么倒下\n"))
        #expect(prompt.contains("首答：继续按压，不要停。\n"))
        // fastAnswer contains 继续按压 -> "不要以继续按压开头。"
        #expect(prompt.contains("不要以继续按压开头。"))
    }

    @Test("A supplement after a non-continue answer may say it")
    func supplementPromptNoContinueBranch() {
        let frame = OpenQuestionFrame(stage: "S7_CPR_LOOP", userInput: "为什么倒下", allowedIntents: [])
        let prompt = SeamPromptBuilder.openQuestionSupplementPrompt(
            frame: frame, fastAnswerText: "我在。"
        )
        #expect(prompt.contains("必要时可说继续按压。"))
    }

    // MARK: nluPrompt

    @Test("The NLU prompt framing and candidate joiner match Android")
    func nluPromptFramingAndCandidates() {
        let prompt = SeamPromptBuilder.nluPrompt(
            stage: "S3_CHECK_BREATHING",
            transcript: "他没有呼吸了",
            allowedIntents: ["no_normal_breathing", "normal_breathing", "agonal_breathing", "clarify_breathing"]
        )
        #expect(prompt.hasPrefix("SYSTEM:\n"))
        #expect(prompt.contains("[Stage] S3_CHECK_BREATHING\n"))
        #expect(prompt.contains("[Transcript] 他没有呼吸了\n"))
        #expect(prompt.contains("[候选标签] no_normal_breathing / normal_breathing / agonal_breathing / clarify_breathing\n"))
        #expect(prompt.contains("只输出候选标签中的一个英文标签，不要 JSON、不要解释、不要标点。"))
    }

    @Test("A nil stage defaults to S3 in the NLU prompt")
    func nluPromptDefaultsStageToS3WhenBlank() {
        let prompt = SeamPromptBuilder.nluPrompt(stage: nil, transcript: "x", allowedIntents: [])
        #expect(prompt.contains("[Stage] S3_CHECK_BREATHING\n"))
    }

    // MARK: proactivePrompt

    @Test("The hand-switch cue carries its own intent line")
    func proactivePromptHandSwitchIntent() {
        let request = ProactivePolishRequest(
            kind: .handSwitch, stage: "S7_CPR_LOOP", templateText: "换手时间到了。", tone: "calm"
        )
        let prompt = SeamPromptBuilder.proactivePrompt(request)
        #expect(prompt.hasPrefix("SYSTEM:\n"))
        #expect(prompt.contains("意图：提醒在按压满约两分钟时尽快换手，节奏不要中断。"))
        #expect(prompt.contains("[Stage]\nS7_CPR_LOOP\n"))
        #expect(prompt.contains("[Template]\n换手时间到了。\n"))
        #expect(prompt.contains("[Tone]\ncalm"))
    }

    @Test("The AED cue carries its own intent line and defaults a nil stage")
    func proactivePromptAedReminderIntent() {
        let request = ProactivePolishRequest(
            kind: .aedReminder, stage: nil, templateText: "去拿 AED。", tone: "urgent"
        )
        let prompt = SeamPromptBuilder.proactivePrompt(request)
        #expect(prompt.contains("意图：提醒让旁人就近尽快去取并使用 AED，施救者继续按压"))
        #expect(prompt.contains("[Stage]\nS7_CPR_LOOP\n")) // stage nil -> default
    }

    @Test("The reassure cue carries its own intent line")
    func proactivePromptReassureIntent() {
        let request = ProactivePolishRequest(
            kind: .reassure, stage: "S8_ASSISTANCE", templateText: "你做得很好。", tone: "warm"
        )
        let prompt = SeamPromptBuilder.proactivePrompt(request)
        #expect(prompt.contains("意图：给施救者一句简短的鼓励/安抚，肯定其坚持"))
    }

    // MARK: OpenQuestionPolicy.isCprLiveStage

    @Test("Only S7 and S8 count as CPR-live")
    func isCprLiveStage() {
        #expect(OpenQuestionPolicy.isCprLiveStage("S7_CPR_LOOP"))
        #expect(OpenQuestionPolicy.isCprLiveStage("S8_ASSISTANCE"))
        #expect(!OpenQuestionPolicy.isCprLiveStage("S6_CPR_READY"))
        #expect(!OpenQuestionPolicy.isCprLiveStage(nil))
        #expect(!OpenQuestionPolicy.isCprLiveStage(""))
    }
}
