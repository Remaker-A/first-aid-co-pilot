import Foundation

/// One instruction to the rescuer, fully resolved.
///
/// Port of `createGuidanceAction` in `src/domain/actionFactories.js`, schema
/// `guidance_action.v0.1`.
///
/// This is the *only* thing the platform layer renders, and it is deliberately
/// closed: TTS + UI + haptic + overlay + tool actions + a log entry. Natural
/// language appears in exactly one field, `tts.text`. Per
/// docs/FirstAid_Copilot_Agent_Technical_Design.md §3.5 the platform never parses
/// model prose -- if a model wants to say something, it arrives here having already
/// passed `ActionValidator`, or it does not arrive.
public struct GuidanceAction: Codable, Equatable, Sendable {
    public static let schemaVersion = "guidance_action.v0.1"

    public var schemaVersionValue: String = GuidanceAction.schemaVersion
    public var actionID: String
    public var sessionID: String?
    public var timestamp: String
    public var stage: AgentStage
    public var intent: Intent
    public var priority: Priority
    public var source: ActionSource
    /// Why this action exists. Audited by the diagnostics view and diffed by the
    /// conformance corpus, so the strings are part of the contract.
    public var reasonCodes: [String]
    public var ttlMs: Int
    /// Groups actions that should suppress one another; paired with
    /// `minIntervalMs` to stop the coach repeating a correction every frame.
    public var throttleKey: String?
    public var minIntervalMs: Int

    public var tts: TtsPayload
    public var ui: UiPayload
    public var haptic: HapticPayload
    public var visualOverlay: JSONValue?
    /// Present only on the S5 emergency-call action. Absent elsewhere, so it is
    /// encoded conditionally to keep the JSON identical to the Node core's.
    public var callBrief: JSONValue?
    /// Side-effect declarations, stored as opaque JSON to match the Node core.
    ///
    /// The wire contract is heterogeneous: `emergency_call` carries
    /// `target`/`mode`/`demo_modes`/`briefing`/`audit`; `share_video` carries a
    /// `payload`; the metronome tools carry `bpm`; the generic tools are just
    /// `{type, requires_user_confirmation}`. `src/domain/actionFactories.js`
    /// deep-clones whatever it is handed (`cloneJson`) and the validator reads
    /// `.type`/`.requires_user_confirmation`/`.user_confirmed` by key, so there is
    /// no single typed shape that can round-trip all of them. A typed `ToolAction`
    /// would either drop keys (`emergency_call`) or invent one (`payload: {}` on a
    /// generic tool). Opacity is the faithful port.
    public var toolActions: [JSONValue]
    public var logEvent: JSONValue?

    public init(
        actionID: String,
        sessionID: String? = nil,
        timestamp: String,
        stage: AgentStage = .s0Init,
        intent: Intent = .unknown,
        priority: Priority = .normal,
        source: ActionSource = .stateMachine,
        reasonCodes: [String] = [],
        ttlMs: Int = 5000,
        throttleKey: String? = nil,
        minIntervalMs: Int = 0,
        tts: TtsPayload = TtsPayload(),
        ui: UiPayload = UiPayload(),
        haptic: HapticPayload = HapticPayload(),
        visualOverlay: JSONValue? = nil,
        callBrief: JSONValue? = nil,
        toolActions: [JSONValue] = [],
        logEvent: JSONValue? = nil
    ) {
        self.actionID = actionID
        self.sessionID = sessionID
        self.timestamp = timestamp
        self.stage = stage
        self.intent = intent
        self.priority = priority
        self.source = source
        self.reasonCodes = reasonCodes
        self.ttlMs = ttlMs
        self.throttleKey = throttleKey
        self.minIntervalMs = minIntervalMs
        self.tts = tts
        self.ui = ui
        self.haptic = haptic
        self.visualOverlay = visualOverlay
        self.callBrief = callBrief
        self.toolActions = toolActions
        self.logEvent = logEvent
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersionValue = "schema_version"
        case actionID = "action_id"
        case sessionID = "session_id"
        case timestamp, stage, intent, priority, source
        case reasonCodes = "reason_codes"
        case ttlMs = "ttl_ms"
        case throttleKey = "throttle_key"
        case minIntervalMs = "min_interval_ms"
        case tts, ui, haptic
        case visualOverlay = "visual_overlay"
        case callBrief = "call_brief"
        case toolActions = "tool_actions"
        case logEvent = "log_event"
    }

    /// `call_brief` is omitted rather than null when absent, matching the spread in
    /// `createGuidanceAction`. Every other optional is emitted as an explicit null.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersionValue, forKey: .schemaVersionValue)
        try container.encode(actionID, forKey: .actionID)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encode(stage, forKey: .stage)
        try container.encode(intent, forKey: .intent)
        try container.encode(priority, forKey: .priority)
        try container.encode(source, forKey: .source)
        try container.encode(reasonCodes, forKey: .reasonCodes)
        try container.encode(ttlMs, forKey: .ttlMs)
        try container.encode(throttleKey, forKey: .throttleKey)
        try container.encode(minIntervalMs, forKey: .minIntervalMs)
        try container.encode(tts, forKey: .tts)
        try container.encode(ui, forKey: .ui)
        try container.encode(haptic, forKey: .haptic)
        try container.encode(visualOverlay, forKey: .visualOverlay)
        if let callBrief {
            try container.encode(callBrief, forKey: .callBrief)
        }
        try container.encode(toolActions, forKey: .toolActions)
        try container.encode(logEvent, forKey: .logEvent)
    }
}

/// What the coach says. `text` is the sole natural-language field in the protocol.
public struct TtsPayload: Codable, Equatable, Sendable {
    public var text: String
    public var tone: TtsTone
    public var speed: TtsSpeed
    public var interruptPolicy: InterruptPolicy

    public init(
        text: String = "",
        tone: TtsTone = .calmFirm,
        speed: TtsSpeed = .normal,
        interruptPolicy: InterruptPolicy = .doNotInterruptCritical
    ) {
        self.text = text
        self.tone = tone
        self.speed = speed
        self.interruptPolicy = interruptPolicy
    }

    enum CodingKeys: String, CodingKey {
        case text, tone, speed
        case interruptPolicy = "interrupt_policy"
    }
}

/// What the screen shows. Read at arm's length under extreme stress, which is why
/// `mainText` is rendered at 44pt and kept short by the validator's char limit.
public struct UiPayload: Codable, Equatable, Sendable {
    public var mainText: String
    public var secondaryText: String
    public var statusTags: [String]
    public var qualityScore: Double?
    public var primaryButton: JSONValue?

    public init(
        mainText: String = "",
        secondaryText: String = "",
        statusTags: [String] = [],
        qualityScore: Double? = nil,
        primaryButton: JSONValue? = nil
    ) {
        self.mainText = mainText
        self.secondaryText = secondaryText
        self.statusTags = statusTags
        self.qualityScore = qualityScore
        self.primaryButton = primaryButton
    }

    enum CodingKeys: String, CodingKey {
        case mainText = "main_text"
        case secondaryText = "secondary_text"
        case statusTags = "status_tags"
        case qualityScore = "quality_score"
        case primaryButton = "primary_button"
    }
}

/// The CPR metronome.
///
/// Named "haptic" throughout the cross-platform contract even though it never
/// vibrates on any platform: Android drives an `AudioTrack` click and iOS drives an
/// `AVAudioPlayerNode`. The name is wire-visible and shared with the conformance
/// corpus, so it stays as-is; only the local type is called `MetronomeNode`.
///
/// `pattern` and `bpm` are omitted when unset, matching the conditional spread in
/// `normalizeHaptic`.
public struct HapticPayload: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var pattern: String?
    public var bpm: Int?

    public init(enabled: Bool = false, pattern: String? = nil, bpm: Int? = nil) {
        self.enabled = enabled
        self.pattern = pattern
        self.bpm = bpm
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        // JS uses `haptic.pattern ? {...} : {}`, so an empty string is falsy and
        // omitted too -- not just nil.
        if let pattern, !pattern.isEmpty {
            try container.encode(pattern, forKey: .pattern)
        }
        if let bpm, bpm != 0 {
            try container.encode(bpm, forKey: .bpm)
        }
    }
}

/// A typed view over a generic tool-action JSON object.
///
/// The wire contract for `tool_actions` is heterogeneous (see `GuidanceAction`):
/// `emergency_call` carries `target`/`mode`/`briefing`/`audit`; `share_video`
/// carries a `payload`; the metronome tools carry `bpm`; the generic tools are just
/// `{type, requires_user_confirmation}`. `GuidanceAction.toolActions` therefore
/// stores opaque `[JSONValue]`, and this struct is the *typed accessor* for the
/// common `{type, requires_user_confirmation, payload?}` subset — the fields the
/// validator (`getToolType`/`hasUserConfirmation`) and the generic factories read.
///
/// `payload` is encoded **only when non-empty**, so a generic tool round-trips as
/// `{type, requires_user_confirmation}` with no spurious `payload: {}` — matching
/// the 8/16 corpus tools that omit it. Tools with extra fields (`emergency_call`,
/// metronome) are built directly as `JSONValue` and never pass through here.
public struct ToolAction: Equatable, Sendable {
    public var type: String
    public var requiresUserConfirmation: Bool
    public var payload: [String: JSONValue]

    public init(
        type: String,
        requiresUserConfirmation: Bool = false,
        payload: [String: JSONValue] = [:]
    ) {
        self.type = type
        self.requiresUserConfirmation = requiresUserConfirmation
        self.payload = payload
    }

    /// The opaque JSON form, with `payload` omitted when empty — the wire shape.
    public var jsonValue: JSONValue {
        var obj: [String: JSONValue] = [
            "type": .string(type),
            "requires_user_confirmation": .bool(requiresUserConfirmation),
        ]
        if !payload.isEmpty {
            obj["payload"] = .object(payload)
        }
        return .object(obj)
    }

    /// Parses the common subset from an opaque tool object. Extra fields are
    /// ignored (they survive on the original `JSONValue`); this only reads what
    /// the validator and generic factories need.
    public init?(jsonValue: JSONValue) {
        guard let obj = jsonValue.objectValue,
              let type = obj["type"]?.stringValue
        else { return nil }
        self.type = type
        self.requiresUserConfirmation = obj["requires_user_confirmation"]?.boolValue ?? false
        if let payload = obj["payload"]?.objectValue {
            self.payload = payload
        } else {
            self.payload = [:]
        }
    }
}

/// The narrow object Gemma is permitted to emit.
///
/// Port of `createGuidanceActionPatch`. Note what is absent: no stage, no
/// tool actions, no priority. Gemma may reword and choose an intent within its
/// per-stage envelope; it cannot advance the protocol or trigger a side effect.
/// `intent_defaults.gemma_may_create_tool_actions` is `false` in the knowledge base
/// and `ActionValidator` strips tools from model output regardless.
public struct GuidanceActionPatch: Codable, Equatable, Sendable {
    public var intent: Intent
    public var tts: PatchTts
    public var ui: PatchUi
    public var reason: String?

    public init(
        intent: Intent = .unknown,
        tts: PatchTts = PatchTts(),
        ui: PatchUi = PatchUi(),
        reason: String? = nil
    ) {
        self.intent = intent
        self.tts = tts
        self.ui = ui
        self.reason = reason
    }

    public struct PatchTts: Codable, Equatable, Sendable {
        public var text: String
        public var tone: TtsTone

        public init(text: String = "", tone: TtsTone = .calmFirm) {
            self.text = text
            self.tone = tone
        }
    }

    public struct PatchUi: Codable, Equatable, Sendable {
        public var mainText: String
        public var secondaryText: String

        public init(mainText: String = "", secondaryText: String = "") {
            self.mainText = mainText
            self.secondaryText = secondaryText
        }

        enum CodingKeys: String, CodingKey {
            case mainText = "main_text"
            case secondaryText = "secondary_text"
        }
    }
}
