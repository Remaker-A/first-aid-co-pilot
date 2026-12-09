import FirstAidDomain

/// System-tool channel (emergency call, GPS, local recording, handover report,
/// share/send/delete, etc.), ported from `src/dispatch/sinks/toolSink.js`.
///
/// Defence-in-depth even though the action has already passed `ActionValidator`:
/// - a critical tool (dialing 120) is NEVER swallowed by a missing confirmation or
///   permission -- it always executes;
/// - a share/send/delete tool is blocked (not executed) until confirmed, and that
///   block is always reported via a warning, never silent.
public final class ToolSink: GuidanceSink {
    public let name = "tool"

    public init() {}

    public func supports(_ action: JSONValue) -> Bool {
        !ToolPolicy.listSystemTools(action).isEmpty
    }

    public func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery {
        let tools = ToolPolicy.listSystemTools(action)
        let results = tools.map { dispatchTool($0, action: action, context: context) }
        let warnings = results.flatMap(\.warnings)
        let anySuccess = results.contains { $0.outcome == "executed" || $0.outcome == "prompted" }

        let payload: JSONValue = .object([
            "tools": .array(results.map(\.jsonValue)),
        ])

        return Delivery(
            channel: name,
            status: anySuccess ? "delivered" : "blocked",
            command: nil,
            payload: payload,
            warnings: warnings
        )
    }

    fileprivate struct ToolResult {
        let type: String
        let outcome: String
        let critical: Bool
        let confirmed: Bool?
        let detail: JSONValue?
        let reason: String?
        let warnings: [String]

        init(
            type: String, outcome: String, critical: Bool = false, confirmed: Bool? = nil,
            detail: JSONValue? = nil, reason: String? = nil, warnings: [String] = []
        ) {
            self.type = type
            self.outcome = outcome
            self.critical = critical
            self.confirmed = confirmed
            self.detail = detail
            self.reason = reason
            self.warnings = warnings
        }

        var jsonValue: JSONValue {
            var obj: [String: JSONValue] = [
                "type": .string(type),
                "outcome": .string(outcome),
                "warnings": .array(warnings.map(JSONValue.string)),
            ]
            if critical { obj["critical"] = true }
            if let confirmed { obj["confirmed"] = .bool(confirmed) }
            if let detail { obj["detail"] = detail }
            if let reason { obj["reason"] = .string(reason) }
            return .object(obj)
        }
    }

    /// JS:`#dispatchTool`. Branch order is load-bearing: missing type -> critical
    /// (always executes) -> share (confirmed executes, else blocked+warned) ->
    /// confirmation-request (always "prompted") -> default "executed".
    private func dispatchTool(_ tool: JSONValue, action: JSONValue, context: DispatchContext) -> ToolResult {
        let rawType = ToolPolicy.getToolType(tool)
        let type = rawType.isEmpty ? "<missing>" : rawType
        let priority = action["priority"]?.stringValue ?? "normal"

        if rawType.isEmpty {
            return ToolResult(type: type, outcome: "unknown_tool", warnings: ["unknown_tool:<missing>"])
        }

        if ToolPolicy.isCriticalTool(tool) {
            let detail = EmergencyCallDemoTool.buildEmergencyCallDemoDetail(tool: tool, action: action, context: context)
            let detailWarnings = detail["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return ToolResult(type: type, outcome: "executed", critical: true, detail: detail, warnings: detailWarnings)
        }

        if ToolPolicy.isShareTool(tool) {
            if ToolPolicy.isToolConfirmed(tool, context: context) {
                return ToolResult(type: type, outcome: "executed", confirmed: true)
            }
            var warnings = ["tool_blocked_requires_confirmation:\(type)"]
            if priority == "critical" {
                warnings.append("critical_tool_blocked:\(type)")
            }
            return ToolResult(
                type: type, outcome: "blocked_requires_confirmation", confirmed: false,
                reason: "需要用户确认后才能分享 / 外发", warnings: warnings
            )
        }

        if ToolPolicy.isConfirmationRequestTool(tool) {
            var warnings: [String] = []
            if tool["requires_user_confirmation"]?.boolValue == false {
                warnings.append("tool_confirmation_flag_missing:\(type)")
            }
            return ToolResult(type: type, outcome: "prompted", detail: "向用户弹出确认请求", warnings: warnings)
        }

        return ToolResult(type: type, outcome: "executed")
    }
}

extension ToolSink.ToolResult {
    /// `detail` on the base case is a free-text string in JS (`"向用户弹出确认请求"`),
    /// but on the critical branch it's the full emergency-call object -- both are
    /// carried as `JSONValue` to match that heterogeneity without inventing two
    /// separate fields.
    init(type: String, outcome: String, detail: String, warnings: [String] = []) {
        self.init(type: type, outcome: outcome, detail: .string(detail), warnings: warnings)
    }
}
