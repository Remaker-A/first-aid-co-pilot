import Foundation
import FirstAidDomain
import FirstAidEngine
import FirstAidReport

/// A serialisable, deliberately minimal projection of the last coach screen.
///
/// It is *not* a `GuidanceAction`: actions can carry spoken text, tool requests,
/// call briefs, or share payloads. Recovery must show the rescuer where they were
/// without replaying any of those side effects.
public struct RecoveryPresentation: Codable, Equatable, Sendable {
    public struct PrimaryButton: Codable, Equatable, Sendable {
        public var label: String
        /// The raw `RescuerButton` value. It remains data here so Core stays
        /// independent of SwiftUI while the platform layer can validate it before
        /// dispatching a new event.
        public var action: String

        public init(label: String, action: String) {
            self.label = label
            self.action = action
        }
    }

    public var stage: AgentStage
    public var mainText: String
    public var secondaryText: String
    public var statusTags: [String]
    /// `alert` | `warning` | `info` | `muted`.
    public var banner: String
    public var primaryButton: PrimaryButton?
    public var visualOverlayMode: String?
    public var correctionArrow: String?

    public init(
        stage: AgentStage,
        mainText: String,
        secondaryText: String,
        statusTags: [String],
        banner: String,
        primaryButton: PrimaryButton?,
        visualOverlayMode: String?,
        correctionArrow: String?
    ) {
        self.stage = stage
        self.mainText = mainText
        self.secondaryText = secondaryText
        self.statusTags = statusTags
        self.banner = banner
        self.primaryButton = primaryButton
        self.visualOverlayMode = visualOverlayMode
        self.correctionArrow = correctionArrow
    }
}

/// The only metronome information that crosses a process boundary. A running
/// timer, haptic handle, and elapsed cadence never do: all are non-recoverable
/// device resources and must be rebuilt after explicit rescuer confirmation.
public struct CprRecoveryMetadata: Codable, Equatable, Sendable {
    public var wasInCprLoop: Bool
    public var verifiedBpm: Int?

    public init(wasInCprLoop: Bool, verifiedBpm: Int?) {
        self.wasInCprLoop = wasInCprLoop
        self.verifiedBpm = verifiedBpm
    }
}

public enum EmergencySessionDisposition: String, Codable, Equatable, Sendable {
    /// The snapshot may be offered as a recovery candidate at app launch.
    case recoverable
    /// Keep the minimal log only for handover/export until its TTL expires.
    case reportOnly = "report_only"
}

/// A short, structured candidate description intended for a recovery card.
/// It avoids free-form prior conversation entirely, so a UI can render it without
/// ever needing to inspect state extras or log payloads.
public struct EmergencyRecoveryCandidate: Equatable, Sendable {
    public var snapshot: EmergencySessionSnapshot
    public var savedAt: String { snapshot.savedAt }
    public var stage: AgentStage { snapshot.presentation.stage }
    public var patientResponsive: Bool? { snapshot.state.confirmedFacts.responsive.resolved }
    public var normalBreathing: Bool? { snapshot.state.confirmedFacts.normalBreathing.resolved }
    public var cprStarted: Bool { snapshot.state.cprState.started }
    public var emergencyCallStatus: String? { snapshot.state.toolState.emergencyCallStatus }
    public var aedStatus: String? { snapshot.state.toolState.aedStatus }

    public init(snapshot: EmergencySessionSnapshot) {
        self.snapshot = snapshot
    }
}

/// The sole on-disk record for an emergency. The snapshot is intentionally a
/// whitelist rather than a Codable copy of the live session: `SessionState` and
/// `SessionLog` each contain in-memory fields which are useful during a turn but
/// inappropriate to retain after a crash (raw speech, location, cooldowns, and
/// external-action payloads among them).
public struct EmergencySessionSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let retentionMs: Int64 = 24 * 60 * 60 * 1_000

    public var schemaVersion: Int
    public var sessionID: String
    public var savedAt: String
    public var expiresAt: String
    public var disposition: EmergencySessionDisposition
    public var state: SessionState
    public var log: SessionLogSnapshot
    public var presentation: RecoveryPresentation
    public var cprRecovery: CprRecoveryMetadata

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case sessionID = "session_id"
        case savedAt = "saved_at"
        case expiresAt = "expires_at"
        case disposition
        case state
        case log
        case presentation
        case cprRecovery = "cpr_recovery"
    }

    public init(
        schemaVersion: Int = EmergencySessionSnapshot.currentSchemaVersion,
        sessionID: String,
        savedAt: String,
        expiresAt: String,
        disposition: EmergencySessionDisposition,
        state: SessionState,
        log: SessionLogSnapshot,
        presentation: RecoveryPresentation,
        cprRecovery: CprRecoveryMetadata
    ) {
        self.schemaVersion = schemaVersion
        self.sessionID = sessionID
        self.savedAt = savedAt
        self.expiresAt = expiresAt
        self.disposition = disposition
        self.state = state
        self.log = log
        self.presentation = presentation
        self.cprRecovery = cprRecovery
    }

    /// `SessionState`'s normal Codable wire format intentionally includes null
    /// placeholders and runtime-shaped bags for JS parity. A persistence snapshot
    /// needs a narrower wire shape, so state is encoded through an explicit JSON
    /// projection below and reconstructed into a safe in-memory `SessionState` on
    /// load. This keeps the public in-memory API typed without ever writing the
    /// removed keys as `null`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        savedAt = try container.decode(String.self, forKey: .savedAt)
        expiresAt = try container.decode(String.self, forKey: .expiresAt)
        disposition = try container.decode(EmergencySessionDisposition.self, forKey: .disposition)
        state = try Self.decodePersistedState(container.decode(JSONValue.self, forKey: .state))
        log = Self.sanitize(log: try container.decode(SessionLogSnapshot.self, forKey: .log))
        presentation = try container.decode(RecoveryPresentation.self, forKey: .presentation)
        cprRecovery = try container.decode(CprRecoveryMetadata.self, forKey: .cprRecovery)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(savedAt, forKey: .savedAt)
        try container.encode(expiresAt, forKey: .expiresAt)
        try container.encode(disposition, forKey: .disposition)
        try container.encode(Self.persistedStateProjection(from: state), forKey: .state)
        try container.encode(Self.sanitize(log: log), forKey: .log)
        try container.encode(presentation, forKey: .presentation)
        try container.encode(cprRecovery, forKey: .cprRecovery)
    }

    /// Captures an allow-listed checkpoint. `now` is an ISO string to match the
    /// domain clock and preserve its millisecond precision rather than round-trip
    /// through `Date`.
    public static func capture(
        state: SessionState,
        log: SessionLogSnapshot,
        presentation: RecoveryPresentation,
        metronomeBpm: Int?,
        now: String
    ) -> EmergencySessionSnapshot {
        let inCprLoop = state.currentStage == .s7CprLoop
        let verifiedBpm = inCprLoop ? metronomeBpm.flatMap(validCprBpm) : nil
        return EmergencySessionSnapshot(
            sessionID: state.sessionID ?? log.sessionId,
            savedAt: now,
            expiresAt: expiry(after: now),
            disposition: .recoverable,
            state: sanitize(state: state),
            log: sanitize(log: log),
            presentation: sanitize(presentation: presentation, state: state),
            cprRecovery: CprRecoveryMetadata(
                wasInCprLoop: inCprLoop,
                verifiedBpm: verifiedBpm
            )
        )
    }

    /// A malformed timestamp is unsafe to keep: returning `now` makes the record
    /// immediately expired instead of accidentally retaining it indefinitely.
    public static func expiry(after now: String) -> String {
        guard let epochMs = ISO8601Millis.epochMs(fromISO: now) else { return now }
        return ISO8601Millis.string(fromEpochMs: epochMs + retentionMs)
    }

    public func isSupported() -> Bool {
        schemaVersion == Self.currentSchemaVersion && !sessionID.isEmpty
    }

    public func isExpired(now: String) -> Bool {
        guard let nowMs = ISO8601Millis.epochMs(fromISO: now),
              let expiryMs = ISO8601Millis.epochMs(fromISO: expiresAt)
        else { return true }
        return nowMs >= expiryMs
    }

    public func recoveryCandidate() -> EmergencyRecoveryCandidate? {
        guard disposition == .recoverable else { return nil }
        return EmergencyRecoveryCandidate(snapshot: self)
    }

    // MARK: - State allow list

    /// Removes fields which are either personally identifying or only valid for
    /// the process that produced them. Clinical facts, tool status and CPR quality
    /// remain available to the handover report after restoration.
    public static func sanitize(state: SessionState) -> SessionState {
        var result = state

        result.location = nil
        result.lastEvent = nil
        result.extra = [:]
        result.scope.wakePhrase = nil

        // Evidence/conflict arrays are raw observations with open payloads; the
        // resolved facts above are the structured clinical record we retain.
        result.confirmedFacts.evidence = []
        result.confirmedFacts.conflicts = []

        // An AED alias can contain the rescuer's utterance. Keep verified AED
        // status, but not the phonetic input used to derive it.
        result.toolState.aedAlias = nil
        result.toolState.aedSoftAlias = nil

        // These describe live device/network resources or location capability,
        // not clinical handover facts. They are deliberately rebuilt only after
        // an explicit post-recovery user action.
        result.toolState.gpsAttached = false
        result.toolState.gpsAvailable = nil
        result.toolState.recordingStatus = nil
        result.toolState.network = nil

        // These state bags are either conversational/device runtime state or
        // arbitrary demo data. They must never influence a recovered turn.
        result.rescuerState = SessionState.RescuerState()
        result.dialogueState = SessionState.DialogueState()
        result.actionControl = SessionState.ActionControl()
        result.handoverTimeline = []
        result.demoState = SessionState.DemoState()

        return result
    }

    /// The actual on-disk state allow list. It begins with the normal state
    /// encoding so field spelling remains compatible with reports, then removes
    /// the parts whose *presence*, including an explicit JSON null, would violate
    /// the retention policy.
    private static func persistedStateProjection(from state: SessionState) -> JSONValue {
        var root = JSONValue.encodingOrEmpty(sanitize(state: state)).objectValue ?? [:]
        root.removeValue(forKey: "location")
        root.removeValue(forKey: "last_event")
        root.removeValue(forKey: "rescuer_state")
        root.removeValue(forKey: "dialogue_state")
        root.removeValue(forKey: "action_control")
        root.removeValue(forKey: "handover_timeline")
        root.removeValue(forKey: "demo_state")

        if var scope = root["scope"]?.objectValue {
            scope.removeValue(forKey: "wake_phrase")
            scope.removeValue(forKey: "entry_source")
            root["scope"] = .object(scope)
        }
        if var facts = root["confirmed_facts"]?.objectValue {
            facts.removeValue(forKey: "evidence")
            facts.removeValue(forKey: "conflicts")
            root["confirmed_facts"] = .object(facts)
        }
        if var tools = root["tool_state"]?.objectValue {
            tools.removeValue(forKey: "aed_alias")
            tools.removeValue(forKey: "aed_soft_alias")
            tools.removeValue(forKey: "gps_attached")
            tools.removeValue(forKey: "gps_available")
            tools.removeValue(forKey: "recording_status")
            tools.removeValue(forKey: "network")
            root["tool_state"] = .object(tools)
        }
        return .object(root)
    }

    private static func decodePersistedState(_ projected: JSONValue) throws -> SessionState {
        guard var root = projected.objectValue else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: [], debugDescription: "Persisted session state must be an object")
            )
        }

        // These types are required by `SessionState`'s general decoder, but are
        // purposefully absent on disk. Empty values reconstruct the safe defaults
        // that recovery needs; they do not reintroduce prior dialogue/cooldowns.
        root["rescuer_state"] = .object([:])
        root["dialogue_state"] = .object([:])
        root["action_control"] = .object([:])
        root["demo_state"] = .object([:])

        let data = try JSONEncoder().encode(JSONValue.object(root))
        return try JSONDecoder().decode(SessionState.self, from: data)
    }

    private static func sanitize(
        presentation: RecoveryPresentation,
        state: SessionState
    ) -> RecoveryPresentation {
        // A stale view must not claim a different phase than the restored state.
        // We retain the rest of the UI-safe projection exactly as last rendered.
        var result = presentation
        result.stage = state.currentStage
        return result
    }

    // MARK: - Log allow list

    /// Rewrites the generic live log into an explicitly structured handover log.
    /// In particular it never carries `raw_event`, `raw_log_event`, a transcript,
    /// a call brief, a tool payload, or an action's spoken text.
    public static func sanitize(log: SessionLogSnapshot) -> SessionLogSnapshot {
        let entries = log.entries.compactMap { entry -> LogEntry? in
            let payload: JSONValue
            switch entry.category {
            case "event":
                payload = sanitizeEventPayload(entry.payload)
            case "action":
                payload = sanitizeActionPayload(entry.payload)
            case "log_event":
                payload = sanitizeLogEventPayload(entry.payload)
            case "state":
                payload = sanitizeStatePayload(entry.payload)
            default:
                // Unknown future categories could contain arbitrary payloads. The
                // current report needs only these four well-defined categories.
                return nil
            }
            return LogEntry(
                logId: entry.logId,
                sequenceId: entry.sequenceId,
                sessionId: entry.sessionId,
                timestamp: entry.timestamp,
                category: entry.category,
                stage: entry.stage,
                payload: payload
            )
        }
        return SessionLogSnapshot(
            sessionId: log.sessionId,
            startedAt: log.startedAt,
            updatedAt: log.updatedAt,
            entries: entries,
            summary: summarizeEntries(entries)
        )
    }

    private static func sanitizeEventPayload(_ payload: JSONValue) -> JSONValue {
        let raw = payload["raw_event"] ?? .object([:])
        var result = select(
            payload,
            keys: ["event_id", "event_type", "source", "mode", "stage_hint"]
        )
        var clinicalEvent = select(
            raw,
            keys: [
                "event_id", "event_type", "timestamp", "mode", "source",
                "stage_hint", "sequence_id",
            ]
        )
        if let userInput = raw["user_input"] {
            clinicalEvent = inserting(
                sanitizeUserInput(userInput),
                for: "user_input",
                into: clinicalEvent
            )
        }
        if let patientState = raw["patient_state"] {
            clinicalEvent = inserting(
                select(
                    patientState,
                    keys: [
                        "responsive", "normal_breathing", "agonal_breathing",
                        "chest_movement", "signs_of_life", "adult_likely",
                        "confidence", "observed_window_ms",
                    ]
                ),
                for: "patient_state",
                into: clinicalEvent
            )
        }
        if let cprQuality = raw["cpr_quality"] {
            clinicalEvent = inserting(
                select(
                    cprQuality,
                    keys: [
                        "compression_rate", "compression_rate_bpm", "quality_score",
                        "total_compressions", "compressions_delta", "interruption_seconds",
                        "hand_position", "arm_straight",
                    ]
                ),
                for: "cpr_quality",
                into: clinicalEvent
            )
        }
        if let deviceState = raw["device_state"] {
            clinicalEvent = inserting(
                select(
                    deviceState,
                    keys: [
                        "emergency_call_status", "aed_status", "ems_status",
                    ]
                ),
                for: "device_state",
                into: clinicalEvent
            )
        }
        if let metadata = raw["metadata"] {
            let safeMetadata = select(
                metadata,
                keys: [
                    "recovery_confirmed", "aed_available", "emergency_call_status",
                    "ems_arrived", "handover_generated",
                ]
            )
            if !safeMetadata.isEmptyObject {
                clinicalEvent = inserting(safeMetadata, for: "metadata", into: clinicalEvent)
            }
        }
        result = inserting(clinicalEvent, for: "clinical_event", into: result)
        return result
    }

    private static func sanitizeActionPayload(_ payload: JSONValue) -> JSONValue {
        let action = payload["action"] ?? .object([:])
        var result = select(
            payload,
            keys: ["action_id", "intent", "priority", "source"]
        )
        var clinicalAction = select(
            action,
            keys: ["action_id", "intent", "priority", "source", "timestamp"]
        )
        if let logEvent = action["log_event"] {
            clinicalAction = inserting(
                select(logEvent, keys: ["type", "timestamp"]),
                for: "log_event",
                into: clinicalAction
            )
        }
        let tools = action["tool_actions"]?.arrayValue ?? action["tool_action"].map { [$0] } ?? []
        let safeTools = tools.compactMap { tool -> JSONValue? in
            guard let type = tool["type"]?.stringValue else { return nil }
            return .object(["type": .string(type)])
        }
        if !safeTools.isEmpty {
            clinicalAction = inserting(.array(safeTools), for: "tool_actions", into: clinicalAction)
        }
        result = inserting(clinicalAction, for: "clinical_action", into: result)
        return result
    }

    private static func sanitizeLogEventPayload(_ payload: JSONValue) -> JSONValue {
        let logEvent = payload["raw_log_event"] ?? .object([:])
        var result = select(payload, keys: ["type", "related_action_id"])
        result = inserting(
            select(logEvent, keys: ["type", "timestamp"]),
            for: "clinical_log_event",
            into: result
        )
        return result
    }

    private static func sanitizeStatePayload(_ payload: JSONValue) -> JSONValue {
        var result = select(payload, keys: ["event_id", "current_stage", "previous_stage"])
        if let facts = payload["confirmed_facts"] {
            result = inserting(
                select(
                    facts,
                    keys: [
                        "responsive", "normal_breathing", "agonal_breathing",
                        "suspected_cardiac_arrest", "signs_of_life", "chest_movement",
                    ]
                ),
                for: "confirmed_facts",
                into: result
            )
        }
        if let tools = payload["tool_state"] {
            result = inserting(
                select(
                    tools,
                    keys: [
                        "emergency_call_status", "aed_status", "ems_status",
                        "handover_generated",
                    ]
                ),
                for: "tool_state",
                into: result
            )
        }
        if let cpr = payload["cpr_state"] {
            result = inserting(
                select(
                    cpr,
                    keys: [
                        "started", "started_at", "total_compressions", "current_rate",
                        "average_rate", "quality_score", "last_interruption_seconds",
                        "last_correction",
                    ]
                ),
                for: "cpr_state",
                into: result
            )
        }
        return result
    }

    private static func sanitizeUserInput(_ input: JSONValue) -> JSONValue {
        select(input, keys: ["intent", "confidence"])
    }

    private static func select(_ value: JSONValue, keys: [String]) -> JSONValue {
        guard let object = value.objectValue else { return .object([:]) }
        var result: [String: JSONValue] = [:]
        for key in keys {
            if let item = object[key] { result[key] = item }
        }
        return .object(result)
    }

    private static func inserting(_ value: JSONValue, for key: String, into object: JSONValue) -> JSONValue {
        var result = object.objectValue ?? [:]
        result[key] = value
        return .object(result)
    }

    private static func validCprBpm(_ bpm: Int) -> Int? {
        // Guard an obviously stale/corrupt device value without making the
        // persistence layer a second medical rule engine.
        (40...240).contains(bpm) ? bpm : nil
    }
}

private extension JSONValue {
    var isEmptyObject: Bool {
        guard case .object(let object) = self else { return false }
        return object.isEmpty
    }
}
