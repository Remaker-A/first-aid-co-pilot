import Foundation
import FirstAidDomain
import FirstAidKnowledge

// Output-shape types for `ActionValidator`, ported from
// `src/engine/actionValidator.js`.
//
// These resolve a documented TODO in `GuidanceActionFactory.swift` (the
// `NormalizedAction` type that did not yet exist). `GuidanceAction` is the
// CANDIDATE shape built by the factory (it carries `schema_version`,
// `ui.primary_button`, `tool_actions` only, and a rich `log_event`). The validator
// re-normalises a candidate into a structurally different OUTPUT shape: no
// `schema_version`, `ui.primary_action` (not `primary_button`), BOTH `tool_action`
// (null when empty) and `tool_actions`, and a `log_event` reduced to `{type, detail}`.
// `GuidanceAction` cannot be bent to both shapes, so the output gets its own type.
//
// `source` is intentionally `String` (not `ActionSource`) on both the candidate and
// the normalised action: JS compares source with loose string equality
// (`=== "gemma_agent"`, `=== "state_machine"`), the wire vocabulary spans
// `state_machine`/`rule_feedback`/`gemma_agent`/`demo_script`/`validator`/
// `action_validator`, and Gemma can emit strings outside that set. Using `String`
// mirrors JS exactly and avoids decode failures on unknown sources.

// MARK: - Candidate (input)

/// The action a caller proposes to emit, decoded loosely so every key/fallback path
/// in `normalizeAction` (JS:151-182) can be exercised by the conformance fixtures.
///
/// All fields are optional because the validator supplies defaults for every one of
/// them. `tts`/`ui`/`toolActions`/`toolAction`/`logEvent`/`haptic`/`visualOverlay`/
/// `callBrief` are `JSONValue?` so the validator can read them by key with `||`
/// fallbacks exactly as JS does, rather than committing to a typed sub-structure the
/// candidate may not match.
public struct ActionCandidate: Decodable, Sendable {
    public let actionId: String?
    public let sessionId: String?
    public let timestamp: String?
    public let stage: String?
    public let nextStage: String?
    public let intent: String?
    public let priority: String?
    public let source: String?
    public let reasonCodes: [String]?
    public let ttlMs: Int?
    public let throttleKey: String?
    public let minIntervalMs: Int?
    public let tts: JSONValue?
    public let ui: JSONValue?
    public let toolActions: JSONValue?
    public let toolAction: JSONValue?
    public let logEvent: JSONValue?
    public let visualOverlay: JSONValue?
    public let haptic: JSONValue?
    public let callBrief: JSONValue?

    enum CodingKeys: String, CodingKey {
        case actionId = "action_id"
        case sessionId = "session_id"
        case timestamp
        case stage
        case nextStage = "next_stage"
        case intent
        case priority
        case source
        case reasonCodes = "reason_codes"
        case ttlMs = "ttl_ms"
        case throttleKey = "throttle_key"
        case minIntervalMs = "min_interval_ms"
        case tts
        case ui
        case toolActions = "tool_actions"
        case toolAction = "tool_action"
        case logEvent = "log_event"
        case visualOverlay = "visual_overlay"
        case haptic
        case callBrief = "call_brief"
    }
}

// MARK: - Normalised output

/// A TTS block in the validator's output shape (JS:420-427).
public struct NormalizedTts: Encodable, Equatable, Sendable {
    public let text: String
    public let tone: String
    public let speed: String
    public let interruptPolicy: String

    enum CodingKeys: String, CodingKey {
        case text, tone, speed
        case interruptPolicy = "interrupt_policy"
    }
}

/// A log event in the output shape: just `type` and `detail` (JS:439-451).
public struct NormalizedLogEvent: Encodable, Equatable, Sendable {
    public let type: String
    public let detail: String
}

/// The UI block in the output shape (JS:429-437).
///
/// `mainText`/`secondaryText`/`statusTags` are always emitted. `qualityScore` and
/// `primaryAction` are `Tristate<JSONValue>` so a single type encodes both shapes the
/// validator produces:
/// - **passing / rejected_action**: `quality_score: null`, `primary_action: null`
///   (5 keys) -> `.unknown`.
/// - **blocked action** (from `createBlockedAction`): neither key (3 keys) -> `.absent`.
///
/// This is the single mechanism that resolves the UI-shape asymmetry (deviation #6).
public struct NormalizedUi: Encodable, Equatable, Sendable {
    public let mainText: String
    public let secondaryText: String
    public let statusTags: [String]
    public let qualityScore: Tristate<JSONValue>
    public let primaryAction: Tristate<JSONValue>

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mainText, forKey: .mainText)
        try container.encode(secondaryText, forKey: .secondaryText)
        try container.encode(statusTags, forKey: .statusTags)
        // .absent -> omit (3-key blocked); .unknown -> null (5-key pass/reject);
        // .known -> the value.
        try container.encodeTristate(qualityScore, forKey: .qualityScore)
        try container.encodeTristate(primaryAction, forKey: .primaryAction)
    }

    enum CodingKeys: String, CodingKey {
        case mainText = "main_text"
        case secondaryText = "secondary_text"
        case statusTags = "status_tags"
        case qualityScore = "quality_score"
        case primaryAction = "primary_action"
    }
}

/// The validator's output action (JS:158-181), in the OUTPUT shape.
///
/// Encodes with a custom `encode(to:)` that emits keys in the JS object-literal
/// order so diffing against Node output is stable. `callBrief` is `.known` only when
/// the candidate carried a non-null `call_brief`; `.absent` (omitted) otherwise --
/// JS spreads `call_brief` only when truthy (`candidate.call_brief ?`).
public struct NormalizedAction: Encodable, Equatable, Sendable {
    public let actionId: String
    public let sessionId: String
    public let timestamp: String
    public let stage: String
    public let intent: String
    public let priority: String
    public let source: String
    public let reasonCodes: [String]
    public let ttlMs: Int
    public let throttleKey: String
    public let minIntervalMs: Int
    public let tts: NormalizedTts
    public let ui: NormalizedUi
    public let visualOverlay: JSONValue
    public let haptic: JSONValue
    // null when the tool list is empty, else the array (deviation #3/B).
    public let toolAction: [JSONValue]?
    public let toolActions: [JSONValue]
    public let logEvent: NormalizedLogEvent
    public let callBrief: Tristate<JSONValue>

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(actionId, forKey: .actionId)
        try container.encode(sessionId, forKey: .sessionId)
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
        try container.encode(visualOverlay, forKey: .visualOverlay)
        try container.encode(haptic, forKey: .haptic)
        // deviation B: tool_action is the array when non-empty, else null — the key
        // is ALWAYS present (JS `toolActions.length === 0 ? null : toolActions`).
        // encodeIfPresent would omit it on nil, which diverges from Node's wire shape.
        if let toolAction {
            try container.encode(toolAction, forKey: .toolAction)
        } else {
            try container.encodeNil(forKey: .toolAction)
        }
        try container.encode(toolActions, forKey: .toolActions)
        try container.encode(logEvent, forKey: .logEvent)
        // call_brief only when .known; .absent omits the key entirely.
        try container.encodeTristate(callBrief, forKey: .callBrief)
    }

    enum CodingKeys: String, CodingKey {
        case actionId = "action_id"
        case sessionId = "session_id"
        case timestamp
        case stage
        case intent
        case priority
        case source
        case reasonCodes = "reason_codes"
        case ttlMs = "ttl_ms"
        case throttleKey = "throttle_key"
        case minIntervalMs = "min_interval_ms"
        case tts
        case ui
        case visualOverlay = "visual_overlay"
        case haptic
        case toolAction = "tool_action"
        case toolActions = "tool_actions"
        case logEvent = "log_event"
        case callBrief = "call_brief"
    }
}

// MARK: - State & options

/// The subset of session state `ActionValidator` reads (JS:152, :185, :293, :410).
public struct ValidatorState: Decodable, Sendable {
    public let sessionId: String?
    public let currentStage: String?
    public let allowedIntents: [String]?
    public let allowedToolTypes: [String]?
    public let actionControl: ActionControl?

    public struct ActionControl: Decodable, Sendable {
        public let activePriority: String?

        enum CodingKeys: String, CodingKey {
            case activePriority = "active_priority"
        }
    }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case currentStage = "current_stage"
        case allowedIntents = "allowed_intents"
        case allowedToolTypes = "allowed_tool_types"
        case actionControl = "action_control"
    }
}

/// Injectables for `ActionValidator.validate`: the time source, optional per-call
/// allowlists overriding the knowledge base / stage defaults, and the knowledge base
/// itself (forbidden intents/phrases, validator rules, stage allowlists).
public struct ValidationOptions: Sendable {
    public let clock: Clock
    public let allowedIntents: [String]?
    public let allowedToolTypes: [String]?
    public let knowledge: KnowledgeBase

    public init(
        clock: Clock,
        allowedIntents: [String]? = nil,
        allowedToolTypes: [String]? = nil,
        knowledge: KnowledgeBase
    ) {
        self.clock = clock
        self.allowedIntents = allowedIntents
        self.allowedToolTypes = allowedToolTypes
        self.knowledge = knowledge
    }

    /// `options.now()` in JS (JS:153). ISO-8601 with three fractional digits.
    func now() -> String {
        clock.nowISO8601()
    }
}

/// The validator's verdict (JS:134-148).
public struct ValidationResult: Sendable {
    public let ok: Bool
    public let action: NormalizedAction
    public let violations: [String]
    /// The rejected (normalised) candidate, present only when `ok == false`
    /// (JS `rejected_action`).
    public let rejectedAction: NormalizedAction?

    public init(ok: Bool, action: NormalizedAction, violations: [String], rejectedAction: NormalizedAction?) {
        self.ok = ok
        self.action = action
        self.violations = violations
        self.rejectedAction = rejectedAction
    }
}
