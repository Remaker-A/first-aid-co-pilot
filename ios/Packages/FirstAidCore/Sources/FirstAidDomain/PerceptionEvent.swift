import Foundation

/// An observation from the perception layer.
///
/// Port of `createPerceptionEvent` in `src/domain/types.js`, schema
/// `perception_event.v0.1`.
///
/// The layering rule this type enforces: perception reports **facts and confidence
/// only**. It never carries a decision, a stage, or wording. Sensors and the demo
/// script produce these; `sessionReducer` is the only thing that consumes them.
///
/// Payload fields use `Tristate` because the reducer distinguishes three states --
/// a missing key (skip), an explicit null (present but unresolved, must not
/// overwrite a confirmed fact), and a value. Collapsing the first two is the single
/// most likely silent parity bug in the port; see `Tristate`.
public struct PerceptionEvent: Codable, Equatable, Sendable {
    public static let schemaVersion = "perception_event.v0.1"

    public var schemaVersionValue: String = PerceptionEvent.schemaVersion
    public var eventID: String
    public var sessionID: String?
    /// ISO-8601 with three fractional digits, kept as a String so it round-trips
    /// byte-identically with the Node core. See `ISO8601Millis`.
    public var timestamp: String
    public var mode: Mode
    public var source: EventSource
    public var eventType: EventType
    public var stageHint: AgentStage?
    public var sequenceID: Int?
    /// Freshness budget. `sessionReducer` drops observations older than this, so
    /// a stale vision frame cannot resurrect a fact the rescuer has corrected.
    public var ttlMs: Int

    public var userInput: UserInput?
    public var patientState: PatientState?
    public var cprQuality: JSONValue?
    public var rescuerState: JSONValue?
    public var deviceState: JSONValue?
    public var metadata: [String: JSONValue]

    public init(
        eventID: String,
        sessionID: String? = nil,
        timestamp: String,
        mode: Mode = .demoAssisted,
        source: EventSource = .demoScript,
        eventType: EventType = .patientStateUpdate,
        stageHint: AgentStage? = nil,
        sequenceID: Int? = nil,
        ttlMs: Int = 5000,
        userInput: UserInput? = nil,
        patientState: PatientState? = nil,
        cprQuality: JSONValue? = nil,
        rescuerState: JSONValue? = nil,
        deviceState: JSONValue? = nil,
        metadata: [String: JSONValue] = [:]
    ) {
        self.eventID = eventID
        self.sessionID = sessionID
        self.timestamp = timestamp
        self.mode = mode
        self.source = source
        self.eventType = eventType
        self.stageHint = stageHint
        self.sequenceID = sequenceID
        self.ttlMs = ttlMs
        self.userInput = userInput
        self.patientState = patientState
        self.cprQuality = cprQuality
        self.rescuerState = rescuerState
        self.deviceState = deviceState
        self.metadata = metadata
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersionValue = "schema_version"
        case eventID = "event_id"
        case sessionID = "session_id"
        case timestamp
        case mode
        case source
        case eventType = "event_type"
        case stageHint = "stage_hint"
        case sequenceID = "sequence_id"
        case ttlMs = "ttl_ms"
        case userInput = "user_input"
        case patientState = "patient_state"
        case cprQuality = "cpr_quality"
        case rescuerState = "rescuer_state"
        case deviceState = "device_state"
        case metadata
    }
}

/// A recognised utterance, or a typed/button-driven equivalent.
public struct UserInput: Codable, Equatable, Sendable {
    public var transcript: String?
    /// The routed intent. Open vocabulary: the fast router emits user-input intents
    /// such as `signs_of_life` that never appear in Gemma's allow list.
    public var intent: Intent?
    /// ASR or router confidence. Gates such as `cpr_trigger_floor` (0.78) read this,
    /// which is why the ASR backend must expose a real confidence and not a constant.
    public var confidence: Double?
    public var raw: JSONValue?

    public init(
        transcript: String? = nil,
        intent: Intent? = nil,
        confidence: Double? = nil,
        raw: JSONValue? = nil
    ) {
        self.transcript = transcript
        self.intent = intent
        self.confidence = confidence
        self.raw = raw
    }
}

/// Observed patient facts.
///
/// Every clinical field is a `Tristate`: "not mentioned", "mentioned but
/// unresolved", and "resolved" drive different reducer branches. `normalBreathing`
/// is the one that gates CPR, so its three-way handling is load-bearing.
public struct PatientState: Codable, Equatable, Sendable {
    public var responsive: Tristate<Bool>
    public var normalBreathing: Tristate<Bool>
    public var agonalBreathing: Tristate<Bool>
    public var chestMovement: Tristate<String>
    public var signsOfLife: Tristate<Bool>
    public var adultLikely: Tristate<Bool>
    public var confidence: Double?
    public var observedWindowMs: Int?

    public init(
        responsive: Tristate<Bool> = .absent,
        normalBreathing: Tristate<Bool> = .absent,
        agonalBreathing: Tristate<Bool> = .absent,
        chestMovement: Tristate<String> = .absent,
        signsOfLife: Tristate<Bool> = .absent,
        adultLikely: Tristate<Bool> = .absent,
        confidence: Double? = nil,
        observedWindowMs: Int? = nil
    ) {
        self.responsive = responsive
        self.normalBreathing = normalBreathing
        self.agonalBreathing = agonalBreathing
        self.chestMovement = chestMovement
        self.signsOfLife = signsOfLife
        self.adultLikely = adultLikely
        self.confidence = confidence
        self.observedWindowMs = observedWindowMs
    }

    enum CodingKeys: String, CodingKey {
        case responsive
        case normalBreathing = "normal_breathing"
        case agonalBreathing = "agonal_breathing"
        case chestMovement = "chest_movement"
        case signsOfLife = "signs_of_life"
        case adultLikely = "adult_likely"
        case confidence
        case observedWindowMs = "observed_window_ms"
    }

    /// Decoded with `decodeTristate` so a missing key stays distinguishable from an
    /// explicit null all the way into the reducer.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        responsive = try container.decodeTristate(Bool.self, forKey: .responsive)
        normalBreathing = try container.decodeTristate(Bool.self, forKey: .normalBreathing)
        agonalBreathing = try container.decodeTristate(Bool.self, forKey: .agonalBreathing)
        chestMovement = try container.decodeTristate(String.self, forKey: .chestMovement)
        signsOfLife = try container.decodeTristate(Bool.self, forKey: .signsOfLife)
        adultLikely = try container.decodeTristate(Bool.self, forKey: .adultLikely)
        confidence = try container.decodeIfPresent(Double.self, forKey: .confidence)
        observedWindowMs = try container.decodeIfPresent(Int.self, forKey: .observedWindowMs)
    }

    /// Encoded with `encodeTristate`, which omits absent keys entirely so the JSON
    /// matches what Node emits.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeTristate(responsive, forKey: .responsive)
        try container.encodeTristate(normalBreathing, forKey: .normalBreathing)
        try container.encodeTristate(agonalBreathing, forKey: .agonalBreathing)
        try container.encodeTristate(chestMovement, forKey: .chestMovement)
        try container.encodeTristate(signsOfLife, forKey: .signsOfLife)
        try container.encodeTristate(adultLikely, forKey: .adultLikely)
        try container.encodeIfPresent(confidence, forKey: .confidence)
        try container.encodeIfPresent(observedWindowMs, forKey: .observedWindowMs)
    }
}
