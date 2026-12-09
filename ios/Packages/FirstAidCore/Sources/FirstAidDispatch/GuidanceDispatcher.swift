import FirstAidDomain

/// One channel's outcome for a single dispatched action, ported from the JS
/// `Delivery` shape documented at the top of `guidanceDispatcher.js`.
public struct Delivery: Equatable, Sendable {
    public let channel: String
    /// `"delivered"` | `"blocked"` | `"skipped"` | `"error"`.
    public let status: String
    /// Haptic-only: `"start"` | `"update"` | `"stop"`.
    public let command: String?
    public let payload: JSONValue?
    public let warnings: [String]

    public init(channel: String, status: String, command: String? = nil, payload: JSONValue? = nil, warnings: [String] = []) {
        self.channel = channel
        self.status = status
        self.command = command
        self.payload = payload
        self.warnings = warnings
    }
}

/// The result of one `GuidanceDispatcher.dispatch` call, ported from the JS
/// `DispatchResult` shape.
public struct DispatchResult: Equatable, Sendable {
    public let actionId: String?
    public let intent: String
    public let priority: String
    public let stage: String?
    /// Channels that actually delivered (`status == "delivered"`), in sink order.
    public let channels: [String]
    public let deliveries: [Delivery]
    public let warnings: [String]
    /// Whether a UI fallback banner was injected because nothing else fired.
    public let fallback: Bool
    public let unknownIntent: Bool
}

/// Per-call context: an optional known-intent allowlist (overrides the dispatcher's
/// own), confirmation grants for share/send/delete tools, and emergency-call demo
/// config. `fallbackReason` is set internally when the dispatcher re-invokes the UI
/// sink to render the fallback banner -- callers never set it themselves.
public struct DispatchContext: Sendable {
    public var knownIntents: Set<String>?
    /// A Set/Array/object of confirmed tool types or ids, mirroring JS's loose typing
    /// for `context.confirmations`. See `ToolPolicy.isToolConfirmed`.
    public var confirmations: JSONValue?
    public var emergencyCallDemo: JSONValue?
    public var fallbackReason: String?

    public init(
        knownIntents: Set<String>? = nil,
        confirmations: JSONValue? = nil,
        emergencyCallDemo: JSONValue? = nil,
        fallbackReason: String? = nil
    ) {
        self.knownIntents = knownIntents
        self.confirmations = confirmations
        self.emergencyCallDemo = emergencyCallDemo
        self.fallbackReason = fallbackReason
    }

    public static let empty = DispatchContext()

    func withFallbackReason(_ reason: String) -> DispatchContext {
        var copy = self
        copy.fallbackReason = reason
        return copy
    }
}

/// One delivery channel. `supports` is a pure predicate; `deliver` performs the
/// (mocked) side effect and returns a structured record. Conforming types are the
/// Swift analogue of the `{name, supports, deliver}` sink contract documented at the
/// top of `src/dispatch/guidanceDispatcher.js`.
public protocol GuidanceSink {
    var name: String { get }
    func supports(_ action: JSONValue) -> Bool
    func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery
}

/// Platform-free router from a validated `GuidanceAction` (or `ActionValidator`
/// output -- see the shape note below) to concrete delivery channels, ported from
/// `src/dispatch/guidanceDispatcher.js`.
///
/// Consumes an action that has already passed `FirstAidEngine.ActionValidator`. It
/// assumes nothing about the platform: Android, iOS, web, and CLI all inject their
/// own sinks. Reads the action as a loose `JSONValue` rather than a typed
/// `GuidanceAction`/`NormalizedAction`, because production traffic can be either
/// shape (`src/agent/runPipeline.js` feeds the validator's `NormalizedAction` output,
/// while these conformance fixtures record the pre-validation candidate shape) --
/// `UiSink`/`ToolPolicy` read both `primary_button`/`primary_action` and
/// `tool_actions`/`tool_action` with the same `??` fallbacks JS uses.
public final class GuidanceDispatcher {
    public static let fallbackChannel = "ui"

    /// Actions that are supposed to produce zero channels -- not a bug, so no
    /// fallback is injected. `defer_to_critical_action` is `ActionValidator`'s
    /// silent-defer replacement for a lower-priority action that tried to interrupt a
    /// critical one; `noop` is a deliberate no-op.
    public static let deliberatelySilentIntents: Set<String> = ["defer_to_critical_action", "noop"]

    /// Thrown by `dispatch` only when `strictCritical` is true and a critical action
    /// got zero channels. Non-strict callers (the default) see a warning instead.
    public struct CriticalActionUndelivered: Error, Equatable {
        public let intent: String
    }

    private let sinks: [GuidanceSink]
    private let knownIntents: Set<String>?
    private let strictCritical: Bool
    private let fallbackChannelName: String

    public init(
        sinks: [GuidanceSink] = GuidanceDispatcher.defaultSinks(),
        knownIntents: Set<String>? = nil,
        strictCritical: Bool = false,
        fallbackChannel: String = GuidanceDispatcher.fallbackChannel
    ) {
        self.sinks = sinks
        self.knownIntents = knownIntents
        self.strictCritical = strictCritical
        self.fallbackChannelName = fallbackChannel
    }

    /// Dispatches one action. `action` is expected to be a JSON object (the wire
    /// shape of a validated `GuidanceAction`/`NormalizedAction`) -- unlike the JS,
    /// which throws a `TypeError` for a non-object, a malformed `action` here simply
    /// degrades to defaults (`intent: "unknown"`, `priority: "normal"`, every sink
    /// reporting unsupported) since every field read is already optional-safe.
    public func dispatch(_ action: JSONValue, context: DispatchContext = .empty) throws -> DispatchResult {
        let intent = action["intent"]?.stringValue ?? "unknown"
        let priority = action["priority"]?.stringValue ?? "normal"
        let knownIntents = context.knownIntents ?? self.knownIntents
        let unknownIntent = knownIntents.map { !$0.contains(intent) } ?? false

        var deliveries: [Delivery] = []
        var warnings: [String] = []

        for sink in sinks {
            guard sink.supports(action) else { continue }
            let delivery = sink.deliver(action, context: context)
            deliveries.append(delivery)
            warnings.append(contentsOf: delivery.warnings)
        }

        // "Natural" channels: hit by the action's own content, not by the fallback
        // injected below.
        let naturalChannels = deliveries.filter { $0.status == "delivered" }.map(\.channel)

        if unknownIntent {
            warnings.append("unknown_intent:\(intent)")
        }

        // Fallback: no natural channel fired and this isn't a deliberately-silent
        // action -> inject a UI banner so the rescuer never faces a blank screen.
        var fallback = false
        let deliberatelySilent = Self.deliberatelySilentIntents.contains(intent) || priority == "silent"
        if naturalChannels.isEmpty && !deliberatelySilent {
            let reason = unknownIntent ? "unknown_intent:\(intent)" : "no_channel_delivered"
            fallback = injectFallback(action: action, context: context, deliveries: &deliveries, reason: reason)
            if !fallback {
                warnings.append("no_fallback_channel")
            }
        }

        // Critical actions must never be silently swallowed.
        if priority == "critical" && naturalChannels.isEmpty {
            warnings.append("critical_no_channel:\(intent)")
            if strictCritical {
                throw CriticalActionUndelivered(intent: intent)
            }
        }

        let channels = deliveries.filter { $0.status == "delivered" }.map(\.channel)

        return DispatchResult(
            actionId: action["action_id"]?.stringValue,
            intent: intent,
            priority: priority,
            stage: action["stage"]?.stringValue,
            channels: channels,
            deliveries: deliveries,
            warnings: warnings,
            fallback: fallback,
            unknownIntent: unknownIntent
        )
    }

    /// JS:`#injectFallback`. Re-invokes the fallback-channel sink (normally
    /// `UiSink`) with `fallbackReason` set, replacing its existing delivery (if any)
    /// or appending a new one.
    private func injectFallback(
        action: JSONValue, context: DispatchContext, deliveries: inout [Delivery], reason: String
    ) -> Bool {
        guard let uiSink = sinks.first(where: { $0.name == fallbackChannelName }) else { return false }
        let delivery = uiSink.deliver(action, context: context.withFallbackReason(reason))
        if let index = deliveries.firstIndex(where: { $0.channel == fallbackChannelName }) {
            deliveries[index] = delivery
        } else {
            deliveries.append(delivery)
        }
        return true
    }
}

extension GuidanceDispatcher {
    /// JS:`createDefaultSinks`. Order matters: it is the delivery-array order, which
    /// feeds `channels` (order-sensitive on the wire).
    public static func defaultSinks() -> [GuidanceSink] {
        [UiSink(), TtsSink(), HapticSink(), ToolSink()]
    }

    /// JS:`createGuidanceDispatcher`. A fresh instance every call -- required for
    /// conformance replay since `HapticSink` is stateful.
    public static func createDefault(knownIntents: Set<String>? = nil, strictCritical: Bool = false) -> GuidanceDispatcher {
        GuidanceDispatcher(sinks: defaultSinks(), knownIntents: knownIntents, strictCritical: strictCritical)
    }
}
