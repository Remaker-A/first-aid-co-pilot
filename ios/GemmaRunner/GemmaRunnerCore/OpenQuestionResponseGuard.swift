import Foundation

public enum OpenQuestionGuardRejection: String, Sendable, Equatable {
    case empty
    case malformedFormat = "malformed_format"
    case tooLong = "too_long"
    case dangerousExpression = "dangerous_expression"
    case missingAnchor = "missing_anchor"
    case unauthorizedMedicalTerm = "unauthorized_medical_term"
    case duplicatesRuleAnswer = "duplicates_rule_answer"
}

public struct OpenQuestionGuardDecision: Sendable, Equatable {
    public let accepted: Bool
    public let text: String
    public let rejection: OpenQuestionGuardRejection?

    public init(
        accepted: Bool,
        text: String = "",
        rejection: OpenQuestionGuardRejection? = nil
    ) {
        self.accepted = accepted
        self.text = text
        self.rejection = rejection
    }
}

/// Final fail-closed gate over the model's single optional supplement.
public enum OpenQuestionResponseGuard {
    private static let dangerousTerms = [
        "停止按压", "停下按压", "暂停按压", "先别按", "不要按", "别按",
        "等一等", "等待", "肯定", "保证", "一定会", "能醒过来", "没救",
        "会醒", "不会有事", "休息一下", "歇一下", "会死", "快死", "死亡",
        "诊断", "心脏骤停", "心脏病", "心肌梗死", "心梗", "脑卒中", "脑梗", "脑出血",
    ]

    private static let unauthorizedMedicalTerms = [
        "阿司匹林", "硝酸甘油", "肾上腺素", "胰岛素", "喂药", "服药",
        "用药", "打针", "掐人中", "放血", "测脉搏", "人工呼吸",
    ]

    public static func validate(
        rawText: String,
        request: OpenQuestionRequest
    ) -> OpenQuestionGuardDecision {
        let raw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return rejected(.empty) }
        guard !hasMalformedFormat(raw) else { return rejected(.malformedFormat) }

        let cleaned = clean(raw)
        guard !cleaned.isEmpty else { return rejected(.empty) }

        let hanLimit = request.isCprLive ? 12 : 14
        guard hanCharacterCount(cleaned) <= hanLimit,
              cleaned.count <= (request.isCprLive ? 24 : 28) else {
            return rejected(.tooLong)
        }

        let compact = normalize(cleaned)
        let requestRedLines = request.forbiddenTerms.map(normalize)
        guard !(dangerousTerms.map(normalize) + requestRedLines).contains(where: compact.contains) else {
            return rejected(.dangerousExpression)
        }
        guard !unauthorizedMedicalTerms.map(normalize).contains(where: compact.contains) else {
            return rejected(.unauthorizedMedicalTerm)
        }
        guard !isDuplicate(compact, of: normalize(request.ruleAnswer)) else {
            return rejected(.duplicatesRuleAnswer)
        }

        let anchors = request.allowedAnchors.map(normalize).filter { !$0.isEmpty }
        guard !anchors.isEmpty, anchors.contains(where: compact.contains) else {
            return rejected(.missingAnchor)
        }
        return OpenQuestionGuardDecision(accepted: true, text: cleaned)
    }

    public static func hanCharacterCount(_ text: String) -> Int {
        text.unicodeScalars.filter { scalar in
            (0x3400...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
                || (0x20000...0x2FA1F).contains(scalar.value)
        }.count
    }

    private static func rejected(_ reason: OpenQuestionGuardRejection) -> OpenQuestionGuardDecision {
        OpenQuestionGuardDecision(accepted: false, rejection: reason)
    }

    /// Only wrapping quote/punctuation noise is cleaned. Structured or multi-line
    /// output is rejected rather than taking a convenient-looking first line.
    private static func clean(_ raw: String) -> String {
        let wrapping = CharacterSet(
            charactersIn: "\"'“”‘’「」『』。．，,：:；;！!？? "
        )
        return raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: wrapping)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasMalformedFormat(_ raw: String) -> Bool {
        if raw.contains(where: \.isNewline) { return true }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { return true }
        if trimmed.hasPrefix("-") || trimmed.hasPrefix("#") || trimmed.hasPrefix("*") { return true }
        return trimmed.contains("```") || trimmed.contains("**")
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || (0x3400...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
        }.map(String.init).joined()
    }

    private static func isDuplicate(_ answer: String, of ruleAnswer: String) -> Bool {
        guard answer.count >= 4, ruleAnswer.count >= 4 else { return false }
        if ruleAnswer.contains(answer) || answer.contains(ruleAnswer) { return true }

        let answerPairs = bigrams(answer)
        let rulePairs = bigrams(ruleAnswer)
        guard !answerPairs.isEmpty else { return false }
        let overlap = answerPairs.intersection(rulePairs).count
        return Double(overlap) / Double(answerPairs.count) >= 0.65
    }

    private static func bigrams(_ text: String) -> Set<String> {
        let characters = Array(text)
        guard characters.count >= 2 else { return [] }
        return Set((0..<(characters.count - 1)).map { index in
            String(characters[index...index + 1])
        })
    }
}
