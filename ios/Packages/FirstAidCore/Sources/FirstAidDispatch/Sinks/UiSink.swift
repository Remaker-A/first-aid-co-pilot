import FirstAidDomain

/// Screen-rendering channel, ported from `src/dispatch/sinks/uiSink.js`.
///
/// Always-on, and doubles as `GuidanceDispatcher`'s fallback channel when no other
/// sink fires. The real iOS integration maps `payload` onto SwiftUI: main/secondary
/// text, status tags, the quality-score gauge, `visual_overlay`, and the primary
/// button. This mock builds the same structured payload without rendering anything.
public final class UiSink: GuidanceSink {
    public let name = "ui"

    private static let fallbackMainText = "请继续按当前提示操作"
    private static let fallbackSecondaryText = "保持冷静，跟随上一条指令，我会尽快给出下一步。"

    private static let priorityBanner: [String: String] = [
        "critical": "alert",
        "high": "warning",
        "normal": "info",
        "low": "muted",
        "silent": "muted",
    ]

    public init() {}

    public func supports(_ action: JSONValue) -> Bool {
        Self.hasRenderableUi(action)
    }

    public func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery {
        let ui = action["ui"] ?? .object([:])
        let priority = action["priority"]?.stringValue ?? "normal"
        let fallbackReason = context.fallbackReason
        // Only render fallback text when the original action truly has no
        // renderable content AND the dispatcher asked for a fallback.
        let isFallback = fallbackReason != nil && !Self.hasRenderableUi(action)

        let mainText = isFallback ? Self.fallbackMainText : (ui["main_text"]?.stringValue ?? "")
        let secondaryText = isFallback ? Self.fallbackSecondaryText : (ui["secondary_text"]?.stringValue ?? "")
        let banner = Self.priorityBanner[priority] ?? "info"
        let statusTags = ui["status_tags"]?.arrayValue ?? []

        let payload: JSONValue = .object([
            "banner": .string(banner),
            "main_text": .string(mainText),
            "secondary_text": .string(secondaryText),
            "status_tags": .array(statusTags),
            "quality_score": ui["quality_score"] ?? .null,
            // Two action shapes are possible here: the candidate `GuidanceAction`
            // uses `primary_button`; `ActionValidator`'s output uses
            // `primary_action`. Read both so the sink works against either.
            "primary_button": (ui["primary_button"] ?? ui["primary_action"]) ?? .null,
            "visual_overlay": action["visual_overlay"] ?? .null,
            "fallback": .bool(isFallback),
            "fallback_reason": isFallback ? .string(fallbackReason ?? "") : .null,
        ])

        return Delivery(
            channel: name,
            status: "delivered",
            command: nil,
            payload: payload,
            warnings: []
        )
    }

    /// JS:`hasRenderableUi`. Whether the action carries any content worth showing;
    /// `GuidanceDispatcher` uses this (via `supports`) to decide whether a fallback
    /// is needed.
    public static func hasRenderableUi(_ action: JSONValue) -> Bool {
        let ui = action["ui"] ?? .object([:])
        if let text = ui["main_text"]?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let text = ui["secondary_text"]?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let tags = ui["status_tags"]?.arrayValue, !tags.isEmpty {
            return true
        }
        if let score = ui["quality_score"], score != .null {
            return true
        }
        if let overlay = action["visual_overlay"], overlay != .null {
            return true
        }
        if let primary = ui["primary_button"], primary != .null {
            return true
        }
        if let primary = ui["primary_action"], primary != .null {
            return true
        }
        return false
    }
}
