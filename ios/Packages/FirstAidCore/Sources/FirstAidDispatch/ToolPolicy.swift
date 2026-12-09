import FirstAidDomain

/// Classification and safety policy for `tool_actions`, ported from
/// `src/dispatch/sinks/toolPolicy.js`.
///
/// Centralises "which channel owns which tool type" and "which tools must never be
/// silently swallowed or executed without confirmation", so `HapticSink` and
/// `ToolSink` share one source of truth that stays aligned with
/// `FirstAidEngine/ActionValidator.swift`'s own tool-type constants.
///
/// The dispatcher consumes an action that has already passed `ActionValidator`, but
/// this is a second, independent line of defence: even if the validator missed
/// something, the dispatch layer must still never silently drop an emergency call, or
/// execute an unconfirmed share/send/delete.
public enum ToolPolicy {

    /// Haptic-metronome tools: owned by `HapticSink` (real device = motor / vibrator
    /// control), never by `ToolSink`.
    public static let hapticToolTypes: Set<String> = [
        "start_haptic_metronome",
        "update_haptic_metronome",
        "stop_haptic_metronome",
    ]

    /// Tools that genuinely share / send / delete: execution requires prior user
    /// confirmation. Mirrors `ActionValidator`'s `SHARE_TOOL_TYPES`.
    public static let shareToolTypes: Set<String> = [
        "share_report",
        "share_video",
        "send_report",
        "send_video",
        "delete_video",
    ]

    /// Tools whose entire purpose is to pop a confirmation prompt.
    /// `requires_user_confirmation` should never read `false` on one of these.
    public static let confirmationRequestToolTypes: Set<String> = [
        "request_share_report",
        "request_share_video",
    ]

    /// The emergency call: never blocked by missing confirmation or permission.
    public static let criticalToolTypes: Set<String> = ["emergency_call", "mock_emergency_call"]

    /// JS:`getToolType` — reads `type || tool || name || ""`.
    public static func getToolType(_ tool: JSONValue) -> String {
        guard let obj = tool.objectValue else { return "" }
        if let t = obj["type"]?.stringValue, !t.isEmpty { return t }
        if let t = obj["tool"]?.stringValue, !t.isEmpty { return t }
        if let t = obj["name"]?.stringValue, !t.isEmpty { return t }
        return ""
    }

    public static func isHapticTool(_ tool: JSONValue) -> Bool {
        hapticToolTypes.contains(getToolType(tool))
    }

    public static func isShareTool(_ tool: JSONValue) -> Bool {
        shareToolTypes.contains(getToolType(tool))
    }

    public static func isConfirmationRequestTool(_ tool: JSONValue) -> Bool {
        confirmationRequestToolTypes.contains(getToolType(tool))
    }

    public static func isCriticalTool(_ tool: JSONValue) -> Bool {
        criticalToolTypes.contains(getToolType(tool))
    }

    /// "System tool" = anything that is not a haptic tool (JS:`isSystemTool`).
    /// Deliberately includes malformed tools with no resolvable type, so they are
    /// reported by `ToolSink` as `unknown_tool` rather than silently dropped.
    public static func isSystemTool(_ tool: JSONValue) -> Bool {
        guard tool.objectValue != nil else { return false }
        return !hapticToolTypes.contains(getToolType(tool))
    }

    /// JS:`listTools` — reads `tool_actions ?? tool_action`, wraps a lone object in
    /// an array, drops non-object entries. This is the SAME shape-normalisation logic
    /// as `ActionValidator.normalizeToolList`, duplicated here rather than shared: the
    /// two live in different targets and `ActionValidator`'s helper is `internal`, and
    /// this reads a slightly different key pair (`tool_action` singular is JS's
    /// legacy alias, checked in the same `??` order as the validator's own
    /// `candidate.tool_actions ?? candidate.tool_action`).
    public static func listTools(_ action: JSONValue) -> [JSONValue] {
        let raw = action["tool_actions"] ?? action["tool_action"]
        guard let raw, raw != .null else { return [] }
        let list: [JSONValue] = raw.arrayValue ?? [raw]
        return list.filter { $0.objectValue != nil }
    }

    public static func listSystemTools(_ action: JSONValue) -> [JSONValue] {
        listTools(action).filter(isSystemTool)
    }

    public static func listHapticTools(_ action: JSONValue) -> [JSONValue] {
        listTools(action).filter(isHapticTool)
    }

    /// JS:`isToolConfirmed`. Two independent confirmation sources, either suffices:
    /// 1. The tool's own fields (must match `ActionValidator.hasUserConfirmation`
    ///    exactly, since a tool the validator accepted as confirmed must also read as
    ///    confirmed here).
    /// 2. `context.confirmations`, granted at dispatch time (e.g. the user just
    ///    tapped "confirm" in the UI) — checked by tool type or by `id`/`tool_id`.
    public static func isToolConfirmed(_ tool: JSONValue, context: DispatchContext) -> Bool {
        if tool["requires_user_confirmation"]?.boolValue == true {
            let userConfirmed = tool["user_confirmed"]?.boolValue == true
            let confirmedByUser = tool["confirmed_by_user"]?.boolValue == true
            let confirmationConfirmed = tool["confirmation"]?["confirmed"]?.boolValue == true
            if userConfirmed || confirmedByUser || confirmationConfirmed {
                return true
            }
        }

        guard let confirmations = context.confirmations else { return false }
        let type = getToolType(tool)
        let id = tool["id"]?.stringValue ?? tool["tool_id"]?.stringValue

        if let arr = confirmations.arrayValue {
            return arr.contains(where: { $0.stringValue == type })
                || (id != nil && arr.contains(where: { $0.stringValue == id }))
        }
        if let obj = confirmations.objectValue {
            if obj[type]?.boolValue == true { return true }
            if let id, obj[id]?.boolValue == true { return true }
            return false
        }
        return false
    }
}
