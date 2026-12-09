import FirstAidDomain

/// The CPR-metronome / vibration channel, ported from `src/dispatch/sinks/hapticSink.js`.
///
/// Owns the motor as an exclusive hardware resource. Genuinely stateful across
/// `dispatch()` calls on the same dispatcher instance -- start/update/stop are
/// relative to whatever this sink already thinks is running -- so this is a `final
/// class`, not a struct, and conformance replay must construct a fresh
/// `GuidanceDispatcher` (and therefore a fresh `HapticSink`) per case, matching the
/// JS test's own "a fresh dispatcher per case" comment.
///
/// Consumes two input shapes, unified here: the declarative `action.haptic =
/// {enabled, pattern, bpm}`, and imperative `start/update/stop_haptic_metronome`
/// tool actions. The real iOS integration would drive a `CHHapticEngine` or an
/// `AVAudioPlayerNode` click track from `bpm`.
public final class HapticSink: GuidanceSink {
    public let name = "haptic"

    private static let defaultBpm = 110

    private var running = false
    private var bpm: Int?
    private var pattern: String?

    public init() {}

    public func supports(_ action: JSONValue) -> Bool {
        if action["haptic"]?["enabled"]?.boolValue == true { return true }
        return !ToolPolicy.listHapticTools(action).isEmpty
    }

    public func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery {
        let hapticTools = ToolPolicy.listHapticTools(action)
        let stopRequested = hapticTools.contains { ToolPolicy.getToolType($0) == "stop_haptic_metronome" }

        if stopRequested {
            let wasRunning = running
            let stoppedBpm = bpm
            running = false
            bpm = nil
            pattern = nil
            return delivery(command: "stop", payload: [
                "pattern": .null,
                "bpm": stoppedBpm.map(JSONValue.int) ?? .null,
                "running": false,
                "was_running": .bool(wasRunning),
            ])
        }

        let declared = action["haptic"] ?? .object([:])
        let toolWithBpm = hapticTools.first { $0["bpm"]?.intValue != nil }
        let resolvedBpm = declared["bpm"]?.intValue ?? toolWithBpm?["bpm"]?.intValue ?? Self.defaultBpm
        let resolvedPattern = declared["pattern"]?.stringValue ?? toolWithBpm?["pattern"]?.stringValue ?? "metronome"
        let command = running ? "update" : "start"
        let changed = !running || bpm != resolvedBpm || pattern != resolvedPattern

        running = true
        bpm = resolvedBpm
        pattern = resolvedPattern

        return delivery(command: command, payload: [
            "pattern": .string(resolvedPattern),
            "bpm": .int(resolvedBpm),
            "running": true,
            "changed": .bool(changed),
        ])
    }

    private func delivery(command: String, payload: [String: JSONValue]) -> Delivery {
        var full = payload
        full["command"] = .string(command)
        return Delivery(channel: name, status: "delivered", command: command, payload: .object(full), warnings: [])
    }
}
