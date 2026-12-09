import Foundation
import FirstAidDomain

/// Port of `src/report/sessionLog.js`.
///
/// A stateful log accumulator. Each `append` builds an entry with a zero-padded
/// `log_id` (`log_0001`), an incrementing `sequence_id`, a timestamp, a category,
/// the current stage, and a cloned payload. `toJSON` returns the session snapshot
/// with `summarizeEntries` counts.
///
/// Inputs and payloads are typed as `JSONValue` so the parity harness can feed the
/// same loose JSON the Node core accepts and diff the encoded output byte-for-byte.
/// `JSONValue` is a value type, so `clone(value)` from the JS (a
/// `JSON.parse(JSON.stringify(value))` deep copy that maps `undefined` -> `null`)
/// is a no-op copy: there is no `undefined` in `JSONValue`, and missing keys are
/// simply absent rather than `null`. Where JS writes `null` for a missing field
/// (`event.event_id || null`), Swift reads the key and coerces nil to `.null`.

// MARK: - LogEntry

/// One accumulated log entry, serialised with snake_case keys matching the JS wire
/// shape: `log_id`, `sequence_id`, `session_id`, `timestamp`, `category`, `stage`,
/// `payload`.
public struct LogEntry: Codable, Equatable, Sendable {
    public let logId: String
    public let sequenceId: Int
    public let sessionId: String
    public let timestamp: String
    public let category: String
    public let stage: JSONValue
    public let payload: JSONValue

    enum CodingKeys: String, CodingKey {
        case logId = "log_id"
        case sequenceId = "sequence_id"
        case sessionId = "session_id"
        case timestamp
        case category
        case stage
        case payload
    }

    public init(
        logId: String,
        sequenceId: Int,
        sessionId: String,
        timestamp: String,
        category: String,
        stage: JSONValue,
        payload: JSONValue
    ) {
        self.logId = logId
        self.sequenceId = sequenceId
        self.sessionId = sessionId
        self.timestamp = timestamp
        self.category = category
        self.stage = stage
        self.payload = payload
    }
}

// MARK: - SessionSummary

/// The `summarizeEntries` result: per-category counts plus the first/last event
/// timestamps and the last seen stage. `first_event_at`, `last_event_at`, and
/// `last_stage` are `JSONValue` because JS writes `null` until populated.
public struct SessionSummary: Codable, Equatable, Sendable {
    public var eventCount: Int
    public var actionCount: Int
    public var logEventCount: Int
    public var stateCount: Int
    public var firstEventAt: JSONValue
    public var lastEventAt: JSONValue
    public var lastStage: JSONValue

    enum CodingKeys: String, CodingKey {
        case eventCount = "event_count"
        case actionCount = "action_count"
        case logEventCount = "log_event_count"
        case stateCount = "state_count"
        case firstEventAt = "first_event_at"
        case lastEventAt = "last_event_at"
        case lastStage = "last_stage"
    }

    public init(
        eventCount: Int,
        actionCount: Int,
        logEventCount: Int,
        stateCount: Int,
        firstEventAt: JSONValue,
        lastEventAt: JSONValue,
        lastStage: JSONValue
    ) {
        self.eventCount = eventCount
        self.actionCount = actionCount
        self.logEventCount = logEventCount
        self.stateCount = stateCount
        self.firstEventAt = firstEventAt
        self.lastEventAt = lastEventAt
        self.lastStage = lastStage
    }
}

// MARK: - SessionLogSnapshot

/// The `toJSON` result: `{ session_id, started_at, updated_at, entries, summary }`.
public struct SessionLogSnapshot: Codable, Equatable, Sendable {
    public let sessionId: String
    public let startedAt: String
    public let updatedAt: String
    public let entries: [LogEntry]
    public let summary: SessionSummary

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case startedAt = "started_at"
        case updatedAt = "updated_at"
        case entries
        case summary
    }

    public init(
        sessionId: String,
        startedAt: String,
        updatedAt: String,
        entries: [LogEntry],
        summary: SessionSummary
    ) {
        self.sessionId = sessionId
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.entries = entries
        self.summary = summary
    }
}

// MARK: - SessionLog

/// Port of the `SessionLog` class.
///
/// Modeled as a `final class` (reference type) to match JS semantics. This matters
/// for `recordAction`, which calls `recordLogEvent` as a side effect of recording
/// an action whose `log_event` field is truthy; a value type would silently drop
/// that second append because the mutation would not flow back to the caller.
public final class SessionLog {
    public let sessionId: String
    public private(set) var startedAt: String
    public private(set) var updatedAt: String
    public private(set) var sequence: Int = 0
    public private(set) var entries: [LogEntry] = []

    /// Injected clock. JS defaults to `() => new Date().toISOString()`; the parity
    /// harness injects deterministic timestamps, so the default here returns `""`.
    private let now: () -> String

    public init(
        sessionId: String = "sess_unknown",
        startedAt: String? = nil,
        now: (() -> String)? = nil
    ) {
        self.sessionId = sessionId
        let nowClosure = now ?? { "" }
        self.now = nowClosure
        // `startedAt || this.now()` from the JS constructor.
        self.startedAt = startedAt ?? nowClosure()
        self.updatedAt = self.startedAt
    }

    /// Rehydrates the log used by a recovered live session. The entry sequence is
    /// resumed from the largest preserved ID rather than from the entry count so
    /// that a filtered snapshot can never create duplicate `log_id`s.
    ///
    /// The caller supplies a deliberately sanitised snapshot. `SessionLog` does
    /// not perform persistence or privacy filtering itself because its normal
    /// in-memory use must remain a byte-for-byte port of the Node logger.
    public init(restoring snapshot: SessionLogSnapshot, now: (() -> String)? = nil) {
        self.sessionId = snapshot.sessionId
        self.startedAt = snapshot.startedAt
        self.updatedAt = snapshot.updatedAt
        self.entries = snapshot.entries
        self.sequence = snapshot.entries.map(\.sequenceId).max() ?? 0
        self.now = now ?? { "" }
    }

    // MARK: Recording

    /// Port of `recordEvent(event, state)`.
    @discardableResult
    public func recordEvent(
        event: JSONValue = .object([:]),
        state: JSONValue = .object([:])
    ) -> LogEntry {
        append(
            "event",
            payload: .object([
                "event_id": orNull(event["event_id"]),
                "event_type": orNull(event["event_type"]),
                "source": orNull(event["source"]),
                "mode": orNull(event["mode"]),
                "stage_hint": orNull(event["stage_hint"]),
                // `clone(event)` is a no-op copy for the JSONValue value type.
                "raw_event": event
            ]),
            state: state,
            timestampOverride: event["timestamp"]
        )
    }

    /// Port of `recordState(state, event)`.
    @discardableResult
    public func recordState(
        state: JSONValue = .object([:]),
        event: JSONValue = .object([:])
    ) -> LogEntry {
        append(
            "state",
            payload: .object([
                "event_id": orNull(event["event_id"]),
                "current_stage": orNull(state["current_stage"]),
                "previous_stage": orNull(state["previous_stage"]),
                // `clone(state.confirmed_facts || {})`: clone is a no-op copy, and
                // `|| {}` substitutes an empty object when the field is falsy/missing.
                "confirmed_facts": cloneOrEmpty(state["confirmed_facts"]),
                "tool_state": cloneOrEmpty(state["tool_state"]),
                "cpr_state": cloneOrEmpty(state["cpr_state"]),
                "dialogue_state": cloneOrEmpty(state["dialogue_state"])
            ]),
            state: state,
            // JS calls append with no options here, so timestamp falls through to now().
            timestampOverride: nil
        )
    }

    /// Port of `recordAction(action, state, validation)`.
    ///
    /// After appending the action, if `action.log_event` is truthy the JS records a
    /// nested `log_event` entry with `related_action_id` set. The class's reference
    /// semantics are what make that side effect observable to the caller.
    @discardableResult
    public func recordAction(
        action: JSONValue = .object([:]),
        state: JSONValue = .object([:]),
        validation: JSONValue = .object([:])
    ) -> LogEntry {
        // `validation.ok !== false`: strict inequality, not truthiness. Only a
        // literal `false` yields `ok: false`; missing/null/true/anything else is true.
        let okValue = validation["ok"]
        let ok = !(okValue.map { $0 == .bool(false) } ?? false)

        // `Array.isArray(validation.violations) ? validation.violations : []`.
        let violations: JSONValue
        if case .array(let arr) = validation["violations"] {
            violations = .array(arr)
        } else {
            violations = .array([])
        }

        let entry = append(
            "action",
            payload: .object([
                "action_id": orNull(action["action_id"]),
                "intent": orNull(action["intent"]),
                "priority": orNull(action["priority"]),
                "source": orNull(action["source"]),
                "validation": .object([
                    "ok": .bool(ok),
                    "violations": violations
                ]),
                // `clone(action)`.
                "action": action
            ]),
            state: state,
            timestampOverride: action["timestamp"]
        )

        if let logEvent = action["log_event"], truthy(logEvent) {
            recordLogEvent(
                logEvent: logEvent,
                state: state,
                meta: .object(["related_action_id": orNull(action["action_id"])])
            )
        }

        return entry
    }

    /// Port of `recordLogEvent(logEvent, state, meta)`.
    @discardableResult
    public func recordLogEvent(
        logEvent: JSONValue = .object([:]),
        state: JSONValue = .object([:]),
        meta: JSONValue = .object([:])
    ) -> LogEntry {
        append(
            "log_event",
            payload: .object([
                "type": orNull(logEvent["type"]),
                "detail": orNull(logEvent["detail"]),
                "related_action_id": orNull(meta["related_action_id"]),
                // `clone(logEvent)`.
                "raw_log_event": logEvent
            ]),
            state: state,
            timestampOverride: logEvent["timestamp"]
        )
    }

    // MARK: Append

    /// Port of `append(category, payload, state, options)`.
    ///
    /// `timestampOverride` carries `options.timestamp` (or nil where JS omits
    /// options). `options.timestamp || this.now()` resolves to the override when it
    /// is truthy, otherwise the injected clock.
    private func append(
        _ category: String,
        payload: JSONValue,
        state: JSONValue,
        timestampOverride: JSONValue?
    ) -> LogEntry {
        let timestamp: String
        if let ts = timestampOverride, truthy(ts), let s = ts.stringValue {
            timestamp = s
        } else {
            timestamp = now()
        }

        // `stage: state.current_stage || payload.stage || null`.
        let stage = firstTruthy(state["current_stage"], payload["stage"])

        let entry = LogEntry(
            // `log_${String(this.sequence + 1).padStart(4, "0")}`. `padStart(4,"0")`
            // zero-pads to width 4; `%04d` matches, including the no-truncation case
            // once sequence+1 exceeds 4 digits.
            logId: String(format: "log_%04d", sequence + 1),
            sequenceId: sequence + 1,
            sessionId: sessionId,
            timestamp: timestamp,
            category: category,
            stage: stage,
            // `clone(payload)` is a no-op copy for the value type.
            payload: payload
        )

        sequence += 1
        updatedAt = timestamp
        entries.append(entry)
        return entry
    }

    // MARK: Snapshot

    /// Port of `toJSON()`. `entries: clone(this.entries)` is an array copy for the
    /// value type; `summary: summarizeEntries(this.entries)`.
    public func toJSON() -> SessionLogSnapshot {
        SessionLogSnapshot(
            sessionId: sessionId,
            startedAt: startedAt,
            updatedAt: updatedAt,
            entries: entries,
            summary: summarizeEntries(entries)
        )
    }
}

// MARK: - Factory

/// Port of `createSessionLog(options)`.
public func createSessionLog(
    sessionId: String = "sess_unknown",
    startedAt: String? = nil,
    now: (() -> String)? = nil
) -> SessionLog {
    SessionLog(sessionId: sessionId, startedAt: startedAt, now: now)
}

// MARK: - summarizeEntries

/// Port of `summarizeEntries(entries)`.
///
/// Counts entries by category (`event`/`action`/`log_event`/`state`), tracks
/// `first_event_at` (JS `||=` assigns only while still falsy, so the first event's
/// timestamp wins -- but note an empty-string timestamp is falsy and would be
/// overwritten by the next event, exactly as JS does), `last_event_at` (the last
/// event's timestamp, unconditionally assigned), and `last_stage` (the last entry
/// whose `stage` is truthy).
public func summarizeEntries(_ entries: [LogEntry] = []) -> SessionSummary {
    var summary = SessionSummary(
        eventCount: 0,
        actionCount: 0,
        logEventCount: 0,
        stateCount: 0,
        firstEventAt: .null,
        lastEventAt: .null,
        lastStage: .null
    )

    for entry in entries {
        switch entry.category {
        case "event":
            summary.eventCount += 1
            // `summary.first_event_at ||= entry.timestamp` -- assign-if-falsy.
            if !truthy(summary.firstEventAt) {
                summary.firstEventAt = .string(entry.timestamp)
            }
            // `summary.last_event_at = entry.timestamp` -- last event wins.
            summary.lastEventAt = .string(entry.timestamp)
        case "action":
            summary.actionCount += 1
        case "log_event":
            summary.logEventCount += 1
        case "state":
            summary.stateCount += 1
        default:
            break
        }

        // `if (entry.stage) { summary.last_stage = entry.stage; }`.
        if truthy(entry.stage) {
            summary.lastStage = entry.stage
        }
    }

    return summary
}

// MARK: - JS-truthiness helpers (file-private)

/// JS truthiness: `undefined`, `null`, `false`, `0`, `""` are falsy; everything
/// else (including `[]` and `{}`) is truthy. A nil Swift optional stands in for a
/// missing/`undefined` key and is falsy.
private func truthy(_ value: JSONValue?) -> Bool {
    guard let value = value else { return false }
    switch value {
    case .null: return false
    case .bool(let b): return b
    case .int(let i): return i != 0
    case .double(let d): return d != 0
    case .string(let s): return !s.isEmpty
    case .array, .object: return true
    }
}

/// `value || null` from JS: the value when truthy, else `.null`. Used for fields
/// like `event.event_id || null` where JS writes `null` for missing/falsy values.
private func orNull(_ value: JSONValue?) -> JSONValue {
    guard let value = value, truthy(value) else { return .null }
    return value
}

/// `a || b || null` from JS: the first truthy value, or `.null` if none. Used for
/// `stage: state.current_stage || payload.stage || null`.
private func firstTruthy(_ values: JSONValue?...) -> JSONValue {
    for value in values {
        if let value = value, truthy(value) { return value }
    }
    return .null
}

/// `clone(value || {})` from JS: the value when truthy, else an empty object.
/// `clone` is a no-op copy for the `JSONValue` value type, so only the `|| {}`
/// fallback remains. Used for `confirmed_facts`/`tool_state`/`cpr_state`/
/// `dialogue_state` in `recordState`.
private func cloneOrEmpty(_ value: JSONValue?) -> JSONValue {
    guard let value = value, truthy(value) else { return .object([:]) }
    return value
}
