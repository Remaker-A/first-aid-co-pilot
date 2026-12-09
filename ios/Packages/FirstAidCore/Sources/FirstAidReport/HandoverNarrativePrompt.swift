import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// Port of `src/gemma/handoverNarrativePrompt.js`.
///
/// The handover narrative is a dedicated S9 capability: Gemma narrates the
/// deterministic handover report (numbers come ONLY from the structured facts).
/// It reuses the existing `handover_summary_patch` intent and is enforced by the
/// number guard + ActionValidator in `HandoverNarrative.swift`.
public enum HandoverNarrativePrompt {

    // MARK: - Constants (JS exports)

    public static let handoverNarrativeSchema = "HandoverNarrative"
    public static let handoverNarrativeIntent = "handover_summary_patch"
    public static let handoverNarrativeStage = "S9_HANDOVER"

    /// `FACTS_TOKEN` (JS). Replaced in the user template with the facts JSON.
    public static let factsToken = "<<HANDOVER_FACTS_JSON>>"
    /// `SOURCE_TEXT_TOKEN` (JS). Replaced in the user template with the report text.
    public static let sourceTextToken = "<<HANDOVER_SOURCE_TEXT>>"

    // MARK: - Prompt file content (authoritative when present)
    //
    // The JS `loadHandoverNarrativeSystemPrompt` returns FILE content when the
    // file is readable, falling back to `HANDOVER_NARRATIVE_SYSTEM_PROMPT` only
    // when missing. The prompt files are always present in this repo, so we
    // inline the file content (trailing whitespace stripped exactly as JS does
    // via `.replace(/\s+$/u, "")`) as the Swift default.

    /// The system prompt loaded from `prompts/handover_narrative_system_prompt_v1.txt`
    /// with trailing whitespace stripped (matching JS `readPromptFile`).
    public static let defaultSystemPrompt =
        "你是 FirstAid Copilot 的交接叙述生成器（HandoverNarrative 生成器），在成人疑似心脏骤停 CPR 场景的最后阶段 S9_HANDOVER 工作。急救员（120）已到达现场，你要把系统记录的结构化事实，转写成一段自然、专业、冷静的中文口头交接叙述，供施救者向到场急救员复述。\n\n角色边界：\n- 你只做\"叙述化\"。所有事实和数字都已在结构化输入里给出，你不做任何医疗判断、不下诊断、不预测结果。\n- 你绝不发起工具调用、不切换 stage、不改变任何流程决策。\n\n关于数字的硬性限制（最重要）：\n1. 你只能复述输入 facts 与 deterministic_report 中已经出现的数字，必须与来源完全一致。\n2. 禁止新增、推算、估计、四舍五入或修改任何数字（按压次数、频率、评分、时长、中断次数与秒数、楼层、坐标、定位精度、时间点等都不得改动）。\n3. 数字一律保留输入中的阿拉伯数字写法，不要改写成中文数字（例如必须写 \"2 次\" 而不是 \"两次\"）。\n4. 如果某项事实未提供或为 null，就说\"未记录\"，绝不编造具体数值。\n\n内容硬性限制：\n1. 不诊断疾病（不说\"他已经心脏骤停了\"\"这是心梗\"\"这是脑卒中\"）。\n2. 不承诺结果（不说\"一定能救活\"），不恐吓、不责备施救者。\n3. 不新增未在事实中给出的医疗步骤或信息。\n\n叙述要求：\n- 用简洁、专业、冷静的中文，面向到场急救员，像一线交接一样把关键信息说清楚。\n- 尽量覆盖（仅在事实中提供时）：关键时间线（初判时间、CPR 开始时间）、确认事实（反应、呼吸、是否按疑似心脏骤停处理）、CPR 统计（持续时长、平均频率、累计按压、质量评分、中断次数与中断总时长、纠错次数）、AED 状态、120 呼叫状态、GPS 与录制/视频状态、位置信息。\n- 不要逐字段罗列成表格，组织成连贯的几句话即可；可以分点，但保持口头交接的语气。\n\n输出格式（HandoverNarrative）：\n- 只输出一个顶层 JSON 对象，第一个字符必须是 {，最后一个字符必须是 }。\n- 不要使用 markdown 代码块、解释性文字或任何包裹键。\n- JSON 字段：\n{\n  \"narrative\": \"string   // 中文交接叙述，数字必须与输入完全一致\",\n  \"reason\": \"string      // 简短英文 snake_case 说明\",\n  \"confidence\": 0.0      // 可选，0~1\n}"

    /// The user template loaded from `prompts/handover_narrative_user_template_v1.txt`
    /// with trailing whitespace stripped.
    public static let defaultUserPromptTemplate =
        "你将收到一份结构化交接事实（facts）与一份确定性交接报告文本（deterministic_report）。请只依据它们生成交接叙述。\n\n要求：\n- 叙述中出现的每一个数字都必须能在 facts 或 deterministic_report 中找到，且写法保持一致。\n- 不要引入任何这两份输入里没有的数字。\n- 缺失的项写\"未记录\"。\n\nfacts（结构化事实，权威数字来源）：\n<<HANDOVER_FACTS_JSON>>\n\ndeterministic_report（确定性交接报告全文，作为参照与数字来源）：\n<<HANDOVER_SOURCE_TEXT>>\n\n请输出唯一的顶层 JSON 对象（HandoverNarrative）。"

    // MARK: - Parsed narrative

    /// Output of `parseHandoverNarrativeResponse` (JS:193-215).
    public struct ParsedNarrative: Equatable, Sendable {
        public let ok: Bool
        public let narrative: String
        public let reason: String
        public let confidence: Double
        /// Present only when `ok == false`; JS emits `{ ok:false, error:"narrative_not_found", narrative:"" }`.
        public let error: String?

        public init(ok: Bool, narrative: String, reason: String, confidence: Double, error: String? = nil) {
            self.ok = ok
            self.narrative = narrative
            self.reason = reason
            self.confidence = confidence
            self.error = error
        }
    }

    // MARK: - Options

    /// Options mirroring the JS `options` object accepted by the prompt builders.
    /// Swift has no filesystem prompt loader here; the defaults are the inlined
    /// file contents, matching JS when the files are present.
    public struct Options {
        public let sourceText: String
        public let sessionId: String?
        public let language: String
        public let systemPrompt: String
        public let userPromptTemplate: String

        public init(
            sourceText: String = "",
            sessionId: String? = nil,
            language: String = "zh-CN",
            systemPrompt: String = defaultSystemPrompt,
            userPromptTemplate: String = defaultUserPromptTemplate
        ) {
            self.sourceText = sourceText
            self.sessionId = sessionId
            self.language = language
            self.systemPrompt = systemPrompt
            self.userPromptTemplate = userPromptTemplate
        }
    }

    // MARK: - Frame

    /// The frame `buildHandoverNarrativeFrame` returns (JS:111-123).
    public struct HandoverNarrativeFrame: Equatable, Sendable {
        public let sessionId: String
        public let currentStage: String
        public let allowedIntents: [String]
        public let facts: JSONValue
        public let sourceText: String
        public let safetyPhrases: [String]
        public let outputSchema: String
        public let language: String

        public init(
            sessionId: String,
            currentStage: String,
            allowedIntents: [String],
            facts: JSONValue,
            sourceText: String,
            safetyPhrases: [String],
            outputSchema: String,
            language: String
        ) {
            self.sessionId = sessionId
            self.currentStage = currentStage
            self.allowedIntents = allowedIntents
            self.facts = facts
            self.sourceText = sourceText
            self.safetyPhrases = safetyPhrases
            self.outputSchema = outputSchema
            self.language = language
        }
    }

    // MARK: - buildHandoverNarrativeFrame (JS:111-123)

    /// Turns the structured handover report JSON into the frame the model receives.
    /// `facts` is the curated, numeric ground truth; the number guard in
    /// `HandoverNarrative.swift` builds its allow-set from exactly these facts plus
    /// the deterministic report text.
    public static func buildHandoverNarrativeFrame(
        reportJson: JSONValue,
        knowledge: KnowledgeBase,
        options: Options = Options()
    ) -> HandoverNarrativeFrame {
        let sourceText = options.sourceText
        let sessionId = reportJson["session_id"]?.stringValue
            ?? options.sessionId
            ?? "sess_unknown"
        let stage = AgentStage(rawValue: handoverNarrativeStage) ?? .s9Handover
        return HandoverNarrativeFrame(
            sessionId: sessionId,
            currentStage: handoverNarrativeStage,
            allowedIntents: knowledge.gemmaAllowedIntents(stage: stage),
            facts: buildNarrativeFacts(reportJson: reportJson),
            sourceText: sourceText,
            safetyPhrases: knowledge.safetyPhrases(stage: stage),
            outputSchema: handoverNarrativeSchema,
            language: options.language
        )
    }

    // MARK: - buildNarrativeFacts (JS:125-166)

    /// Builds the curated facts object. `pruneNullish` OMITS null entries (sparse),
    /// matching JS exactly.
    public static func buildNarrativeFacts(reportJson: JSONValue) -> JSONValue {
        let cpr = reportJson["cpr"] ?? .object([:])
        let tools = reportJson["tools"] ?? .object([:])
        let symptoms = reportJson["symptoms"] ?? .object([:])
        let interruptions = cpr["interruptions"]?.arrayValue ?? []
        let corrections = cpr["corrections"]?.arrayValue ?? []
        let interruptionSeconds = interruptions.reduce(0.0) { sum, item in
            sum + (item["seconds"]?.doubleValue ?? 0)
        }
        let duration = computeCprDuration(reportJson: reportJson)

        var facts: [String: JSONValue] = [:]

        if let v = clockOf(reportJson["initial_assessment_time"]) {
            facts["initial_assessment_time"] = .string(v)
        }
        if let v = clockOf(reportJson["cpr_started_at"]) {
            facts["cpr_started_at"] = .string(v)
        }
        if let d = duration {
            facts["cpr_duration"] = .string(d.text)
            facts["cpr_duration_seconds"] = .int(d.totalSeconds)
        }
        if let v = symptoms["summary"]?.stringValue, !v.isEmpty {
            facts["symptom_summary"] = .string(v)
        }
        if case .known(let v) = symptoms["responsive"]?.tristateValue {
            facts["responsive"] = .bool(v)
        }
        if case .known(let v) = symptoms["normal_breathing"]?.tristateValue {
            facts["normal_breathing"] = .bool(v)
        }
        if case .known(let v) = symptoms["agonal_breathing"]?.tristateValue {
            facts["agonal_breathing"] = .bool(v)
        }
        if case .known(let v) = symptoms["suspected_cardiac_arrest"]?.tristateValue {
            facts["suspected_cardiac_arrest"] = .bool(v)
        }
        if let v = numberOrNull(cpr["total_compressions"]) {
            facts["total_compressions"] = v
        }
        if let v = numberOrNull(cpr["average_rate"]) {
            facts["average_rate"] = v
        }
        if let v = numberOrNull(cpr["quality_score"]) {
            facts["quality_score"] = v
        }
        facts["interruption_count"] = .int(interruptions.count)
        if interruptionSeconds > 0 {
            facts["interruption_total_seconds"] = .int(Int(interruptionSeconds))
        }
        facts["correction_count"] = .int(corrections.count)
        if let v = reportJson["aed"]?["status"]?.stringValue, !v.isEmpty {
            facts["aed_status"] = .string(v)
        }
        if let v = tools["emergency_call_status"]?.stringValue, !v.isEmpty {
            facts["emergency_call_status"] = .string(v)
            // The dispatch number ("120") is part of the structured call brief;
            // expose it only when a call actually happened so the narrative can
            // naturally say "已呼叫 120" without the number guard flagging it.
            if let dest = reportJson["call_brief"]?["destination"]?.stringValue, !dest.isEmpty {
                facts["emergency_call_target"] = .string(dest)
            }
        }
        if case .known(let v) = tools["gps_attached"]?.tristateValue {
            facts["gps_attached"] = .bool(v)
        }
        if let v = tools["recording_status"]?.stringValue, !v.isEmpty {
            facts["recording_status"] = .string(v)
        }
        if let v = tools["video_record"]?.stringValue, !v.isEmpty {
            facts["video_record"] = .string(v)
        }
        if let v = summarizeLocation(reportJson["location"]) {
            facts["location"] = .string(v)
        }

        return .object(facts)
    }

    // MARK: - buildHandoverNarrativePrompt (JS:168-180)

    public static func buildHandoverNarrativePrompt(
        frame: HandoverNarrativeFrame,
        options: Options = Options()
    ) -> String {
        let template = options.userPromptTemplate
        let factsObject = frame.facts.objectValue ?? [:]
        let factsJson = prettyJSON(.object(factsObject)) ?? "{}"
        let sourceText = (!frame.sourceText.isEmpty)
            ? frame.sourceText
            : "（无确定性报告文本）"
        return template
            .replacingOccurrences(of: factsToken, with: factsJson)
            .replacingOccurrences(of: sourceTextToken, with: sourceText)
    }

    // MARK: - buildHandoverNarrativeMessages (JS:182-187)

    /// A single chat message: `{ role, content }`.
    public struct ChatMessage: Equatable, Sendable {
        public let role: String
        public let content: String

        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public static func buildHandoverNarrativeMessages(
        frame: HandoverNarrativeFrame,
        options: Options = Options()
    ) -> [ChatMessage] {
        [
            ChatMessage(role: "system", content: options.systemPrompt),
            ChatMessage(role: "user", content: buildHandoverNarrativePrompt(frame: frame, options: options))
        ]
    }

    // MARK: - parseHandoverNarrativeResponse (JS:193-215)

    /// Pulls the narrative string out of the model output. Permissive about
    /// surrounding noise (extracts the first JSON object) but requires a non-empty
    /// `narrative` field; the number guard and ActionValidator downstream enforce
    /// safety.
    public static func parseHandoverNarrativeResponse(_ raw: JSONValue) -> ParsedNarrative {
        let text = coerceText(raw)
        guard let jsonText = ResponseParser.extractFirstJsonObject(text) else {
            return ParsedNarrative(ok: false, narrative: "", reason: "", confidence: 0, error: "narrative_not_found")
        }
        guard let data = jsonText.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return ParsedNarrative(ok: false, narrative: "", reason: "", confidence: 0, error: "narrative_not_found")
        }
        guard let narrative = pickNarrative(parsed), !narrative.isEmpty else {
            return ParsedNarrative(ok: false, narrative: "", reason: "", confidence: 0, error: "narrative_not_found")
        }
        let reason = parsed["reason"]?.stringValue ?? "handover_narrative"
        let confidence = clamp01(parsed["confidence"]?.doubleValue)
        return ParsedNarrative(ok: true, narrative: narrative, reason: reason, confidence: confidence)
    }

    // MARK: - Helpers (JS private functions)

    /// `pickNarrative` (JS:217-229): picks `narrative` then `text`, trimmed.
    private static func pickNarrative(_ parsed: JSONValue) -> String? {
        guard let obj = parsed.objectValue else { return nil }
        let candidate: String
        if let s = obj["narrative"]?.stringValue {
            candidate = s
        } else if let s = obj["text"]?.stringValue {
            candidate = s
        } else {
            return ""
        }
        return candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `computeCprDuration` (JS:231-247). Uses `Date.parse` semantics — returns
    /// nil if start/end are unparseable or end <= start.
    public static func computeCprDuration(reportJson: JSONValue) -> (totalSeconds: Int, text: String)? {
        guard let startStr = reportJson["cpr_started_at"]?.stringValue,
              let endStr = reportJson["generated_at"]?.stringValue,
              let start = ISO8601Millis.epochMs(fromISO: startStr),
              let end = ISO8601Millis.epochMs(fromISO: endStr) else {
            return nil
        }
        if end <= start { return nil }
        let totalSeconds = Int(((Double(end - start)) / 1000.0).rounded())
        if totalSeconds <= 0 { return nil }
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        let text = minutes > 0 ? "\(minutes)分\(seconds)秒" : "\(seconds)秒"
        return (totalSeconds, text)
    }

    /// `summarizeLocation` (JS:249-261). Joins with full-width `，`.
    private static func summarizeLocation(_ location: JSONValue?) -> String? {
        guard let loc = location?.objectValue else { return nil }
        var parts: [String] = []
        if let addr = loc["address_line"]?.stringValue, !addr.isEmpty {
            parts.append(addr)
        }
        if let landmark = loc["landmark"]?.stringValue, !landmark.isEmpty {
            parts.append("地标\(landmark)")
        }
        if let floor = loc["floor"]?.stringValue, !floor.isEmpty {
            parts.append("楼层\(floor)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "，")
    }

    /// `clockOf` (JS:263-274): returns `HH:MM:SS` via `.slice(11,19)` of the
    /// ISO string, or nil if the value is falsy / unparseable.
    private static func clockOf(_ value: JSONValue?) -> String? {
        guard let s = value?.stringValue, !s.isEmpty else { return nil }
        guard let epochMs = ISO8601Millis.epochMs(fromISO: s) else { return nil }
        let iso = ISO8601Millis.string(fromEpochMs: epochMs)
        // iso is "YYYY-MM-DDTHH:mm:ss.SSSZ"; slice(11,19) is chars 11..<19.
        let chars = Array(iso)
        guard chars.count >= 19 else { return nil }
        return String(chars[11..<19])
    }

    /// `numberOrNull` (JS:276-278).
    private static func numberOrNull(_ value: JSONValue?) -> JSONValue? {
        guard let v = value else { return nil }
        switch v {
        case .int: return v
        case .double(let d) where d.isFinite: return v
        default: return nil
        }
    }

    /// `clamp01` (JS:280-285). NaN -> 0.6.
    private static func clamp01(_ value: Double?) -> Double {
        guard let v = value, v.isFinite else { return 0.6 }
        return min(1, max(0, v))
    }

    /// `coerceText` (JS:287-298): string / `.text` / `.content`.
    private static func coerceText(_ raw: JSONValue) -> String {
        if let s = raw.stringValue { return s }
        if let obj = raw.objectValue {
            if let s = obj["text"]?.stringValue { return s }
            if let s = obj["content"]?.stringValue { return s }
        }
        return ""
    }

    /// Pretty-prints a `JSONValue` with 2-space indentation, matching
    /// `JSON.stringify(value, null, 2)`.
    private static func prettyJSON(_ value: JSONValue) -> String? {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            // JSONValue encodes via singleValueContainer; pretty printing inserts
            // newlines and 2-space indentation matching Node's JSON.stringify(..., null, 2).
            let data = try encoder.encode(value)
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}

// MARK: - Tristate access helper

/// Extension to read a `Tristate<Bool>` from a `JSONValue` object key, matching
/// the JS `symptoms.responsive ?? null` pattern (only `true`/`false` are known;
/// absent or null is absent).
private extension JSONValue {
    /// Returns `.known(value)` when this is a `.bool`, `.unknown` when `.null`,
    /// `.absent` otherwise. Used for `responsive`/`normal_breathing`/etc. where
    /// JS `?? null` maps a missing key to absent-but-not-null.
    var tristateValue: Tristate<Bool> {
        switch self {
        case .bool(let b): return .known(b)
        case .null: return .unknown
        default: return .absent
        }
    }
}
