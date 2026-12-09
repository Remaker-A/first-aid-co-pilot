import Foundation
import FirstAidDomain

/// Per-session cooldown store. Create one instance per independent unit of
/// work (one per conformance case, one per live session). Never share across
/// unrelated sessions — the JS side-channel used a module-level Map keyed by
/// session_id, which this instance-based approach replaces cleanly for the
/// Swift port.
public final class ThrottleStore {
    // Keyed by "sessionId::throttleKey"; entry mirrors the JS record shape.
    private var records: [String: Entry] = [:]

    struct Entry {
        var lastDeliveredAt: String
        var minIntervalMs: Int
        var lastTtsText: String?  // absent when last delivery had blank TTS
    }

    public init() {}

    func get(sessionId: String?, throttleKey: String) -> Entry? {
        records[key(sessionId, throttleKey)]
    }

    func set(sessionId: String?, throttleKey: String, entry: Entry) {
        records[key(sessionId, throttleKey)] = entry
    }

    private func key(_ sessionId: String?, _ throttleKey: String) -> String {
        "\(sessionId ?? "_")::\(throttleKey)"
    }
}

/// Cooldown enforcement for `NormalizedAction`s, ported from
/// `src/engine/throttleChecker.js`.
///
/// Critical actions are NEVER throttled — "不要停，继续按压" must always go through.
public enum ThrottleChecker {

    /// Returns true when the action was delivered too recently and should be
    /// suppressed. Mirrors `isThrottled` in `throttleChecker.js:32`.
    public static func isThrottled(
        _ action: NormalizedAction,
        state: SessionState,
        now: String,
        store: ThrottleStore
    ) -> Bool {
        guard action.priority != "critical" else { return false }
        guard !action.throttleKey.isEmpty, action.minIntervalMs > 0 else { return false }

        guard let entry = store.get(sessionId: state.sessionID, throttleKey: action.throttleKey) else {
            return false
        }

        guard let nowMs = ISO8601Millis.epochMs(fromISO: now),
              let lastMs = ISO8601Millis.epochMs(fromISO: entry.lastDeliveredAt) else {
            return false
        }

        return (nowMs - lastMs) < Int64(action.minIntervalMs)
    }

    /// Returns true when the action's TTS text verbatim-repeats the last
    /// delivery for the same throttle key. Mirrors `isRepeatTts` in
    /// `throttleChecker.js:73`. Callers blank out `tts.text` on true (UI/haptic
    /// still fire); `recordCooldown` then stores an empty `lastTtsText` so the
    /// NEXT delivery is not suppressed again (alternating: speak → silence →
    /// speak → ...).
    public static func isRepeatTts(
        _ action: NormalizedAction,
        state: SessionState,
        now: String,
        store: ThrottleStore
    ) -> Bool {
        guard action.priority != "critical" else { return false }
        guard !action.throttleKey.isEmpty, action.minIntervalMs > 0 else { return false }
        guard !action.tts.text.isEmpty else { return false }

        guard let entry = store.get(sessionId: state.sessionID, throttleKey: action.throttleKey),
              let lastText = entry.lastTtsText,
              lastText == action.tts.text else {
            return false
        }

        return true
    }

    /// Records that `action` was delivered. Mirrors `recordCooldown` in
    /// `throttleChecker.js:115`. Does NOT mutate `state` — side-channel only,
    /// matching JS's deliberate design (serialized state.action_control.cooldowns
    /// stays `{}` so conformance deepEqual snapshots stay stable).
    public static func recordCooldown(
        _ action: NormalizedAction,
        state: SessionState,
        now: String,
        store: ThrottleStore
    ) {
        guard action.priority != "critical" else { return }
        guard !action.throttleKey.isEmpty, action.minIntervalMs > 0 else { return }

        let nowIso = now.isEmpty ? action.timestamp : now
        let ttsText = action.tts.text
        // When delivering a blank-TTS action (the repeat-TTS suppression path),
        // store WITHOUT lastTtsText so the next delivery with the same original
        // text isn't suppressed again (matches JS behavior at throttleChecker.js:131).
        store.set(
            sessionId: state.sessionID,
            throttleKey: action.throttleKey,
            entry: ThrottleStore.Entry(
                lastDeliveredAt: nowIso,
                minIntervalMs: action.minIntervalMs,
                lastTtsText: ttsText.isEmpty ? nil : ttsText
            )
        )
    }
}
