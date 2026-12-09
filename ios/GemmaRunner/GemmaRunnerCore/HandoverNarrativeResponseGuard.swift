import Foundation

public struct HandoverNarrativeGuardResult: Sendable, Equatable {
    public let accepted: Bool
    public let text: String
    public let reason: String?

    public init(accepted: Bool, text: String = "", reason: String? = nil) {
        self.accepted = accepted
        self.text = text
        self.reason = reason
    }
}

public enum HandoverNarrativeResponseGuard {
    public static func validate(_ raw: String) -> HandoverNarrativeGuardResult {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return HandoverNarrativeGuardResult(accepted: false, reason: "empty")
        }
        guard !text.contains(where: \.isNewline) else {
            return HandoverNarrativeGuardResult(accepted: false, reason: "multiline")
        }
        guard !text.hasPrefix("{") && !text.hasPrefix("[") else {
            return HandoverNarrativeGuardResult(accepted: false, reason: "json")
        }
        guard !text.contains("```") && !text.hasPrefix("#") else {
            return HandoverNarrativeGuardResult(accepted: false, reason: "markdown")
        }
        guard !text.hasPrefix("\"") && !text.hasSuffix("\"") else {
            return HandoverNarrativeGuardResult(accepted: false, reason: "quoted")
        }
        let hanCount = text.unicodeScalars.reduce(into: 0) { count, scalar in
            if (0x3400...0x4DBF).contains(scalar.value)
                || (0x4E00...0x9FFF).contains(scalar.value) {
                count += 1
            }
        }
        guard hanCount <= 120 else {
            return HandoverNarrativeGuardResult(accepted: false, reason: "too_long")
        }
        return HandoverNarrativeGuardResult(accepted: true, text: text)
    }
}
