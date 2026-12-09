import Foundation

/// Deterministic acceptance gate for optional proactive-copy polishing.
///
/// The model has no authority to introduce medical advice. A rejected output is
/// represented as `nil`; the bridge then uses the rule-owned `templateText`
/// without attempting a retry. This type deliberately accepts only an
/// already-complete, very small Chinese cue with the semantic anchors required
/// by its cue kind.
public enum ProactivePolishGuard {
    public static let maximumCharacterCount = 30

    /// Checks one raw generation. It never extracts a "useful" line from a
    /// multi-line or structured response: any such response is rejected so the
    /// fallback path stays predictable and auditable.
    public static func validatedText(_ rawText: String, for kind: ProactiveCueKind) -> String? {
        guard !rawText.contains(where: { $0.isNewline }) else { return nil }

        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maximumCharacterCount else { return nil }
        guard !containsStructure(text), !containsNonChineseContent(text), !containsUnsafeMeaning(text)
        else { return nil }
        guard containsRequiredAnchor(text, for: kind) else { return nil }
        return text
    }

    private static func containsStructure(_ text: String) -> Bool {
        // JSON delimiters and common Markdown/code delimiters. A model that
        // decorates the cue has not followed the one-sentence contract.
        text.contains("{") || text.contains("}") || text.contains("[") || text.contains("]")
            || text.contains("```") || text.contains("`") || text.contains("**")
            || text.contains("#") || text.contains(">")
    }

    private static func containsNonChineseContent(_ text: String) -> Bool {
        let punctuation = CharacterSet(charactersIn: " ，。；、！？：（）《》“”‘’·—-")
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
                continue // CJK unified ideographs and extensions used in Chinese.
            case 0x41, 0x45, 0x44: // A, E, D: the required AED acronym.
                continue
            default:
                if punctuation.contains(scalar) { continue }
                return true
            }
        }
        return false
    }

    private static func containsUnsafeMeaning(_ text: String) -> Bool {
        // These are deliberately narrow phrase red-lines so approved templates
        // such as “尽量不停按压” remain valid. Any match falls back to the
        // immutable rule template rather than attempting interpretation.
        let bannedPhrases = [
            "停止按压", "暂停按压", "停下按压", "别按压", "不要按压", "休息一下",
            "诊断", "确诊", "心脏骤停", "已经好转", "康复", "痊愈",
            "一定", "保证", "肯定会", "没事了", "来不及", "来不及了",
            "做错", "责怪", "怪你", "不够好", "失败",
        ]
        return bannedPhrases.contains(where: text.contains)
    }

    private static func containsRequiredAnchor(_ text: String, for kind: ProactiveCueKind) -> Bool {
        switch kind {
        case .aedReminder:
            return text.contains("旁人") && text.contains("AED") && text.contains("继续按压")
        case .handSwitch:
            return text.contains("同伴") && text.contains("换手")
                && (text.contains("不停按压") || text.contains("按压别停"))
        case .reassure:
            return text.contains("继续按压") || text.contains("保持节奏")
        }
    }
}
