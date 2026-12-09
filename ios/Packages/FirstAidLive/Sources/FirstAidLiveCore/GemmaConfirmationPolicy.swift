import Foundation
import FirstAidDomain

public enum GemmaConfirmationDecision: Sendable, Equatable {
    case confirm
    case reject
}

public enum GemmaConfirmationPolicy {
    private static let confirmations: Set<String> = ["是", "对", "确认", "没错"]
    private static let rejections: Set<String> = ["不是", "不对", "取消", "听错了"]

    public static func voiceDecision(for transcript: String) -> GemmaConfirmationDecision? {
        let normalized = transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？!?，,；;：:"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if confirmations.contains(normalized) { return .confirm }
        if rejections.contains(normalized) { return .reject }
        return nil
    }

    public static func isExpired(expiresAtMs: Int64, nowMs: Int64) -> Bool {
        nowMs >= expiresAtMs
    }

    public static func prompt(for candidate: GemmaIntentCandidate) -> String {
        let reading: String
        switch candidate.intent.rawValue {
        case "scene_safe": reading = "现场现在是安全的"
        case "patient_responsive": reading = "患者对呼叫或拍肩有反应"
        case "normal_breathing": reading = "患者有正常、规律的呼吸"
        case "emergency_called": reading = "已经拨打并与 120 保持通话"
        case "paramedics_arrived": reading = "专业急救人员已经到达"
        default: reading = "我对刚才情况的理解是“\(candidate.intent.rawValue)”"
        }
        return "我理解为\(reading)，请确认。"
    }
}
