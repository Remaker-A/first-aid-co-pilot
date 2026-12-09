import Foundation
import GemmaRunnerCore

// MARK: - SeamFixtures

/// Representative prompts for each seam, built from the same
/// `SeamPromptBuilder` the production agent uses. These give the feasibility
/// harness stable, Android-comparable inputs so the go/no-go latency is
/// measured against realistic (not toy) prompts.
///
/// The input texts are chosen to exercise the `openQuestionFocus` regex ladder
/// (cause/bystander/family/fear/default) and the NLU allow-list, mirroring the
/// Android `GemmaSuiteAsserts` golden cases in spirit.
enum SeamFixtures {

    // MARK: Open-question frames (C)

    /// S7, cause bucket ("为什么倒下") — CPR-live, 12-char line.
    static let openQuestionCause = OpenQuestionFrame(
        stage: "S7_CPR_LOOP",
        userInput: "为什么会突然倒下",
        allowedIntents: ["answer_current_cpr_question", "encourage_rescuer", "calm_rescuer"],
        safetyPhrases: ["双手掌根放在胸口中央。"]
    )

    /// S7, bystander bucket ("旁边的人能帮什么忙").
    static let openQuestionBystander = OpenQuestionFrame(
        stage: "S7_CPR_LOOP",
        userInput: "旁边的人能帮什么忙",
        allowedIntents: ["answer_current_cpr_question", "encourage_rescuer", "calm_rescuer"],
        safetyPhrases: ["跟着节拍按，快速有力。"]
    )

    /// S5 (non-CPR), family bucket — 14-char line.
    static let openQuestionFamily = OpenQuestionFrame(
        stage: "S5_CALL_EMERGENCY",
        userInput: "要不要通知家属",
        allowedIntents: ["calm_rescuer"],
        safetyPhrases: ["我将为你拨打 120，请保持手机免提。"]
    )

    // MARK: NLU (E)

    /// S3, the breathing-observation allow-list from `EdgeNluPolicy`.
    static let nluAllowedIntents = [
        "no_normal_breathing",
        "normal_breathing",
        "normal_breathing_absent",
        "normal_breathing_present",
        "agonal_breathing",
        "clarify_breathing",
    ]

    static let nluTranscripts = [
        "他没有正常呼吸了",
        "胸口有起伏",
        "只是偶尔喘一下",
    ]

    // MARK: Proactive (D)

    static let proactiveRequests: [ProactivePolishRequest] = [
        ProactivePolishRequest(
            kind: .handSwitch, stage: "S7_CPR_LOOP",
            templateText: "按压满两分钟，准备换手。", tone: "calm"
        ),
        ProactivePolishRequest(
            kind: .aedReminder, stage: "S8_ASSISTANCE",
            templateText: "让旁人去拿 AED。", tone: "urgent"
        ),
        ProactivePolishRequest(
            kind: .reassure, stage: "S7_CPR_LOOP",
            templateText: "你做得很好，继续。", tone: "warm"
        ),
    ]

    // MARK: Open-question supplement (C)

    static let supplementFastAnswer = "继续按压，不要停，我在。"

    // MARK: Prompt string builders

    /// A representative prompt for each seam. Used for the latency sweep (one
    /// prompt per seam, N runs) and the determinism check (same prompt, 5x).
    static func representativePrompt(for seam: SeamKind) -> String {
        switch seam {
        case .resolveIntent:
            return SeamPromptBuilder.nluPrompt(
                stage: "S3_CHECK_BREATHING",
                transcript: nluTranscripts[0],
                allowedIntents: nluAllowedIntents
            )
        case .answerOpenQuestion:
            return SeamPromptBuilder.openQuestionPrompt(openQuestionCause)
        case .answerOpenQuestionSupplement:
            return SeamPromptBuilder.openQuestionSupplementPrompt(
                frame: openQuestionCause, fastAnswerText: supplementFastAnswer
            )
        case .polish:
            return SeamPromptBuilder.proactivePrompt(proactiveRequests[0])
        }
    }
}
