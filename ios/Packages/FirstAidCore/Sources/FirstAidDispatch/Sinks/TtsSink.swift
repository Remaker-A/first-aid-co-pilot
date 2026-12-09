import FirstAidDomain

/// Speech channel, ported from `src/dispatch/sinks/ttsSink.js`.
///
/// The real iOS integration synthesises `text` with `AVSpeechSynthesizer` (or a
/// streaming engine), choosing tone/speed and deciding whether to interrupt/queue/duck
/// based on `interrupt_policy` + `priority`. This mock does not speak; it returns the
/// utterance plus the resolved playback mode.
public final class TtsSink: GuidanceSink {
    public let name = "tts"

    public init() {}

    public func supports(_ action: JSONValue) -> Bool {
        Self.hasSpeech(action)
    }

    public func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery {
        let tts = action["tts"] ?? .object([:])
        let priority = action["priority"]?.stringValue ?? "normal"
        let interruptPolicy = tts["interrupt_policy"]?.stringValue ?? "queue"
        let mode = Self.resolvePlaybackMode(priority: priority, interruptPolicy: interruptPolicy)

        let payload: JSONValue = .object([
            "text": .string(tts["text"]?.stringValue ?? ""),
            "tone": .string(tts["tone"]?.stringValue ?? "calm_firm"),
            "speed": .string(tts["speed"]?.stringValue ?? "normal"),
            "interrupt_policy": .string(interruptPolicy),
            "mode": .string(mode),
            "priority": .string(priority),
        ])

        return Delivery(channel: name, status: "delivered", command: nil, payload: payload, warnings: [])
    }

    /// JS:`hasSpeech`.
    public static func hasSpeech(_ action: JSONValue) -> Bool {
        guard let text = action["tts"]?["text"]?.stringValue else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// JS:`resolvePlaybackMode`. `never` always queues (even for critical); critical
    /// or an explicit interrupt policy interrupts; otherwise queue variants.
    private static func resolvePlaybackMode(priority: String, interruptPolicy: String) -> String {
        if interruptPolicy == "never" { return "queue" }
        if priority == "critical" || interruptPolicy == "interrupt_lower_priority" { return "interrupt" }
        if interruptPolicy == "replace_same_intent" { return "replace_same_intent" }
        if interruptPolicy == "do_not_interrupt_critical" { return "queue_behind_critical" }
        return "queue"
    }
}
