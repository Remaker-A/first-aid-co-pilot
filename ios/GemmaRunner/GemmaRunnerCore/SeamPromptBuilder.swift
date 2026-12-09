import Foundation

// MARK: - OpenQuestionFrame

/// Minimal decision-frame the open-question prompts need. A faithful Swift
/// port of `OpenQuestionFrame` (`EdgeOpenQuestion.kt`). Only the fields the
/// prompt builder reads are carried.
public struct OpenQuestionFrame: Sendable, Equatable {
    public let stage: String?
    public let userInput: String
    public let allowedIntents: [String]
    public let safetyPhrases: [String]

    public init(
        stage: String?,
        userInput: String,
        allowedIntents: [String] = [],
        safetyPhrases: [String] = []
    ) {
        self.stage = stage
        self.userInput = userInput
        self.allowedIntents = allowedIntents
        self.safetyPhrases = safetyPhrases
    }
}

// MARK: - ProactivePolishRequest

/// A faithful Swift port of the proactive polish request the Android
/// `proactivePrompt(request:)` consumes. Mirrors `ProactiveCueKind` +
/// `ProactivePolishRequest`.
public enum ProactiveCueKind: String, Sendable, CaseIterable, Codable {
    case handSwitch
    case aedReminder
    case reassure
}

public struct ProactivePolishRequest: Sendable, Equatable {
    public let kind: ProactiveCueKind
    public let stage: String?
    public let templateText: String
    public let tone: String

    public init(kind: ProactiveCueKind, stage: String?, templateText: String, tone: String) {
        self.kind = kind
        self.stage = stage
        self.templateText = templateText
        self.tone = tone
    }
}

// MARK: - SeamPromptBuilder

/// Builds the on-device Gemma prompts for the four edge seams.
///
/// A faithful Swift port of `EdgeGemmaPromptBuilder` (Kotlin, `live/edge/`).
/// The byte-for-byte prompt text MUST match Android so that iOS outputs are
/// directly comparable in the feasibility go/no-go. Any divergence here is a
/// parity bug — pinned by `SeamPromptBuilderTests`.
///
/// Design intent (preserved verbatim from the Kotlin doc): the model is asked
/// for the smallest possible *output*, and the harness owns all structure
/// (intent label, JSON, safety grading). Plain-text out on purpose, because
/// on-device latency is dominated by output-token count.
public enum SeamPromptBuilder {

    /// Production feature-C prompt. Unlike the Android feasibility prompt
    /// below, this is a supplement after an already-published reviewed answer.
    public static func controlledOpenQuestionPrompt(_ request: OpenQuestionRequest) -> String {
        let limit = request.isCprLive ? 12 : 14
        return """
        SYSTEM:
        你是受控急救问答补充层。规则首答已经给出，只能围绕批准焦点补充一句。不得重复首答、诊断、承诺结果、恐吓、让用户停止或延迟按压；不切换stage、不发起工具动作。只输出短句，不要JSON、Markdown、引号或解释。

        USER:
        [Stage] \(request.stage)
        [问题] \(request.question)
        [规则首答] \(request.ruleAnswer)
        [批准焦点] \(request.supplementFocus)
        [允许锚点] \(request.allowedAnchors.joined(separator: " / "))
        只补一句中文，不超过\(limit)个汉字；不得重复首答。
        """
    }

    // MARK: Open question (C)

    /// `openQuestionPrompt(frame:)` — asks for one short Chinese sentence.
    public static func openQuestionPrompt(_ frame: OpenQuestionFrame) -> String {
        let stage = (frame.stage?.isEmpty == false) ? frame.stage! : "S7_CPR_LOOP"
        let cprLive = OpenQuestionPolicy.isCprLiveStage(stage)
        let safetyPhrase = frame.safetyPhrases.first(where: { !$0.isEmpty })
        let focus = openQuestionFocus(frame.userInput)

        var s = "SYSTEM:\n"
        s += OpenQuestionSystemPrompt.text
        s += "\n\nUSER:\n"
        s += "[Stage] \(stage)\n"
        if let safetyPhrase {
            s += "[Safety Phrase] \(safetyPhrase)\n"
        }
        s += "[User Input] \(frame.userInput)\n"
        s += "[Answer Focus] \(focus)\n"
        s += cprLive
            ? "只回一句中文（不超过12字），以“继续按压”开头；不要 JSON、不要引号、不要解释。"
            : "只回一句中文（不超过14字）安抚并简短作答；不要 JSON、不要引号、不要解释。"
        return s
    }

    // MARK: Open-question supplement (C)

    /// `openQuestionSupplementPrompt(request:)` — one extra non-repeated detail.
    public static func openQuestionSupplementPrompt(
        frame: OpenQuestionFrame,
        fastAnswerText: String,
        answerFocus: String? = nil
    ) -> String {
        let focus = answerFocus ?? openQuestionFocus(frame.userInput)
        let fastAnswerSaidContinue = fastAnswerText.contains("继续按压")
        let request = OpenQuestionSupplementRequest(
            question: frame.userInput,
            fastAnswerText: fastAnswerText,
            answerFocus: focus
        )
        var s = "补一句中文，12字内。必须表达补充点原意，不抽象安慰，不扩写。别重复首答，别诊断承诺，别让停按压。\n"
        s += "问：\(request.question)\n"
        s += "首答：\(request.fastAnswerText)\n"
        s += "补充点：\(request.answerFocus)\n"
        s += fastAnswerSaidContinue ? "不要以继续按压开头。" : "必要时可说继续按压。"
        return s
    }

    // MARK: NLU (E)

    /// `nluPrompt(stage:transcript:allowedIntents:)` — single intent label out.
    public static func nluPrompt(
        stage: String?,
        transcript: String,
        allowedIntents: [String]
    ) -> String {
        let resolvedStage = (stage?.isEmpty == false) ? stage! : "S3_CHECK_BREATHING"
        let candidates = allowedIntents.joined(separator: " / ")
        var s = "SYSTEM:\n"
        s += NluSystemPrompt.text
        s += "\n\nUSER:\n"
        s += "[Stage] \(resolvedStage)\n"
        s += "[Transcript] \(transcript)\n"
        s += "[候选标签] \(candidates)\n"
        s += "只输出候选标签中的一个英文标签，不要 JSON、不要解释、不要标点。"
        return s
    }

    // MARK: Handover narrative (S9)

    public static func handoverNarrativePrompt(deterministicReport: String) -> String {
        """
        你只把下方确定性交接报告改写成一段自然、专业、冷静的中文口头交接。
        不新增、修改、换算、估计或省略关键数字；不诊断、不承诺结果、不新增步骤。
        只输出单行中文正文，不要JSON、Markdown、标题、引号或解释，最多120个汉字。
        确定性报告：
        \(deterministicReport)
        """
    }

    /// Strict, stage-local classifier prompt used by production multi-stage NLU.
    public static func nluPrompt(
        stage: String,
        transcript: String,
        policy: GemmaStageNluPolicy.StagePolicy,
        noMatchLabel: String
    ) -> String {
        let candidates = policy.intents
            .map { "\($0.label)=\($0.description)" }
            .joined(separator: "\n")
        return """
        任务：只判断用户当下明确表达的事实、问题或已完成动作；不决定流程、不诊断、不调用工具、不修改stage。
        疑问不得变事实；条件、转述、自我修正、否定动作或不确定时输出\(noMatchLabel)。
        只能完整输出下列一个英文标签或\(noMatchLabel)，不得输出JSON、解释、多行或标点。
        阶段：\(stage)
        焦点：\(policy.promptFocus)
        标签：
        \(candidates)
        用户：\(transcript)
        输出：
        """
    }

    // MARK: Proactive (D)

    /// `proactivePrompt(request:)` — rephrase one safe deterministic template.
    public static func proactivePrompt(_ request: ProactivePolishRequest) -> String {
        let intent: String
        switch request.kind {
        case .handSwitch:
            intent = "提醒在按压满约两分钟时尽快换手，节奏不要中断"
        case .aedReminder:
            intent = "提醒让旁人就近尽快去取并使用 AED，施救者继续按压"
        case .reassure:
            intent = "给施救者一句简短的鼓励/安抚，肯定其坚持"
        }
        var s = "SYSTEM:\n"
        s += ProactiveSystemPrompt.text
        s += "\n\nUSER:\n"
        s += "把下面这句确定性模板改写成一句更自然、口语化的中文（最多 30 个汉字）。\n"
        s += "意图：\(intent)。\n"
        s += "绝不能让施救者停下按压；不要诊断、不承诺结果、不责备；只输出改写后的那一句话。\n\n"
        s += "[Stage]\n\(request.stage ?? "S7_CPR_LOOP")\n\n"
        s += "[Template]\n\(request.templateText)\n\n"
        s += "[Tone]\n\(request.tone)"
        return s
    }

    // MARK: openQuestionFocus

    /// `openQuestionFocus(question:)` — same ordered regex ladder as Kotlin.
    private static func openQuestionFocus(_ question: String) -> String {
        let compact = question.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        if compact.range(of: "(为什么|为何|为啥|原因|怎么会|突然).*(倒下|晕倒|这样|不行)|倒下.*(为什么|为何|原因)", options: .regularExpression) != nil {
            return "不能判断原因；告诉他按压是在维持血流。"
        }
        if compact.range(of: "(旁边的人|别人|同伴|家属|路人).*(做什么|帮|怎么帮|最好)|怎么.*(分工|帮忙)", options: .regularExpression) != nil {
            return "他继续按压；旁人拿 AED、开门、迎接或换手。"
        }
        if compact.range(of: "(接手前|急救员|救护车|等待|等.*时候|留意|注意)", options: .regularExpression) != nil {
            return "继续按压；留意 AED 提示和能否安全换手。"
        }
        if compact.range(of: "(家属|亲人|通知|告诉)", options: .regularExpression) != nil {
            return "他不要停；让旁人通知家属并迎接急救员。"
        }
        if compact.range(of: "(害怕|紧张|撑不住|慌)", options: .regularExpression) != nil {
            return "先安抚，再把注意力拉回节拍和按压。"
        }
        return "简短回答问题，再把注意力拉回继续按压。"
    }
}

// MARK: - Supplement request helper

struct OpenQuestionSupplementRequest: Equatable {
    let question: String
    let fastAnswerText: String
    let answerFocus: String
}

// MARK: - System prompt constants

/// The four SYSTEM prompts, byte-for-byte with the Kotlin `companion object`.
/// Kept as enum namespaces so the text is a single source of truth.
public enum OpenQuestionSystemPrompt {
    public static let text: String =
        "你是 FirstAid Copilot 的受控问答层，运行在成人疑似心脏骤停 CPR 场景。" +
        "施救者问了一个流程外的开放问题，你只用一句简短中文口语作答。\n" +
        "像现场教练一样温和、具体、可执行；不要只说“不知道”或“根据现场情况判断”。\n" +
        "不决定急救流程、不切换 stage、不调用工具(tool_actions)、不诊断、不承诺结果、不恐吓；" +
        "CPR 进行中绝不让施救者停下按压，不能说保持呼吸/保持胸腔起伏。\n" +
        "只输出那一句中文本身，不要 JSON、不要 Markdown、不要引号或任何多余文本。"
}

public enum OpenQuestionSupplementSystemPrompt {
    public static let text: String =
        "你是 FirstAid Copilot 的开放问答补充层，运行在成人疑似心脏骤停 CPR 场景。" +
        "规则首答已经先回答了施救者；你只补一句首答没说过的安全细节。\n" +
        "不要复述、扩写或同义改写规则首答；不决定流程、不切 stage、不调用工具(tool_actions)。\n" +
        "不诊断、不承诺结果、不恐吓；CPR 进行中绝不让施救者停下按压。\n" +
        "只输出补充短句本身，不要 JSON、不要 Markdown、不要引号或多余文本。"
}

public enum NluSystemPrompt {
    public static let text: String =
        "你是 FirstAid Copilot 的呼吸观察解析层，运行在成人疑似心脏骤停 CPR 场景。" +
        "把施救者口语判成一个观察标签，不决定流程、不切 stage、不调用工具、不诊断，" +
        "绝不输出 suspected_cardiac_arrest。\n" +
        "判定规则：偶尔喘/喘息/濒死呼吸都不是正常呼吸；表达不确定时选 clarify_breathing。\n" +
        "只输出候选标签中的一个英文标签，不要 JSON、不要解释、不要标点或多余文本。"
}

public enum ProactiveSystemPrompt {
    public static let text: String =
        "你是 FirstAid Copilot 的主动陪伴话术润色层，运行在成人 CPR 场景。\n" +
        "你只把一句已经安全的确定性提示改写得更自然、更口语化，绝不改变其含义。\n" +
        "硬性限制：绝不让施救者停下按压；不诊断疾病；不承诺结果；不恐吓、不责备；不替用户做医疗决定。\n" +
        "只输出改写后的一句中文短句（最多 30 个汉字），不要 JSON、不要解释、不要引号或多余文本。"
}

// MARK: - Open-question policy (subset)

/// Subset of `EdgeOpenQuestionPolicy` needed by the prompt builder: only the
/// stage classification the prompt text branches on. The full policy lives in
/// the production app; the harness only needs to know whether CPR is live so it
/// picks the right "不超过12字 / 不超过14字" line.
public enum OpenQuestionPolicy {
    /// `isCprLiveStage(stage:)` — S7/S8.
    public static func isCprLiveStage(_ stage: String?) -> Bool {
        stage == "S7_CPR_LOOP" || stage == "S8_ASSISTANCE"
    }
}
