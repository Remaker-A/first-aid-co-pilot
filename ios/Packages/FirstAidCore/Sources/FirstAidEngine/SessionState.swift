import Foundation
import FirstAidDomain

/// The single mutable record of what the agent believes about the scene.
///
/// Ported from `createInitialSessionState` in `src/engine/sessionReducer.js:13`.
///
/// Note there are **two** `createInitialSessionState` functions in the Node core --
/// one here and one in `src/domain/types.js`. The reducer's version is the superset
/// and is what the pipeline actually runs, so it is the one ported. The domain
/// version is missing the conflict/evidence machinery and the per-fact source and
/// confidence slots.
///
/// Only `SessionReducer` may produce a new value of this type. The platform layer
/// never writes it and never sets `currentStage` directly -- see
/// docs/Android_Development_Prep.md §11.
public struct SessionState: Equatable, Sendable {
    public var sessionID: String?
    public var mode: String
    public var currentStage: AgentStage
    public var previousStage: AgentStage?
    public var startedAt: String
    public var updatedAt: String

    public var scope: Scope
    public var confirmedFacts: ConfirmedFacts
    public var toolState: ToolState
    public var location: JSONValue?
    public var cprState: CprState
    public var rescuerState: RescuerState
    public var dialogueState: DialogueState
    public var actionControl: ActionControl
    public var handoverTimeline: [JSONValue]
    public var demoState: DemoState
    public var lastEvent: JSONValue?

    /// Top-level keys beyond the known shape, preserved verbatim across
    /// decode/encode. The JS reducer's `cloneSessionState` spreads `...state`,
    /// so any extra key a caller put on the state (`schema_version`, or a
    /// fixture-only `timestamp` alias of `updated_at`) survives every turn
    /// even though the reducer itself never reads or writes it. Two different
    /// JS `createInitialSessionState` factories seed different extra keys
    /// (`src/domain/types.js` adds `schema_version`; `src/engine/sessionReducer.js`
    /// callers sometimes pass a stray `timestamp` override), so this can't be
    /// hardcoded — it has to round-trip whatever was actually on the state.
    public var extra: [String: JSONValue]

    public init(
        sessionID: String? = nil,
        mode: String = "demo_assisted",
        currentStage: AgentStage = .s0Init,
        previousStage: AgentStage? = nil,
        startedAt: String,
        updatedAt: String,
        scope: Scope = Scope(),
        confirmedFacts: ConfirmedFacts = ConfirmedFacts(),
        toolState: ToolState = ToolState(),
        location: JSONValue? = nil,
        cprState: CprState = CprState(),
        rescuerState: RescuerState = RescuerState(),
        dialogueState: DialogueState = DialogueState(),
        actionControl: ActionControl = ActionControl(),
        handoverTimeline: [JSONValue] = [],
        demoState: DemoState = DemoState(),
        lastEvent: JSONValue? = nil,
        extra: [String: JSONValue] = [:]
    ) {
        self.sessionID = sessionID
        self.mode = mode
        self.currentStage = currentStage
        self.previousStage = previousStage
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.scope = scope
        self.confirmedFacts = confirmedFacts
        self.toolState = toolState
        self.location = location
        self.cprState = cprState
        self.rescuerState = rescuerState
        self.dialogueState = dialogueState
        self.actionControl = actionControl
        self.handoverTimeline = handoverTimeline
        self.demoState = demoState
        self.lastEvent = lastEvent
        self.extra = extra
    }

    /// Mirrors `createInitialSessionState()`. The `mergeObjects(defaults, overrides)`
    /// call in the JS is a deep merge, but every caller passes only top-level scalars
    /// (`session_id`, `mode`, `timestamp`), so named parameters cover it.
    public static func initial(
        sessionID: String? = nil,
        mode: String = "demo_assisted",
        timestamp: String
    ) -> SessionState {
        var facts = ConfirmedFacts()
        facts.recheckRequired = false
        return SessionState(
            sessionID: sessionID, mode: mode, startedAt: timestamp, updatedAt: timestamp,
            confirmedFacts: facts
        )
    }
}

// MARK: - Sub-states

extension SessionState {
    /// What kind of emergency this is, and whether it is safe to approach.
    ///
    /// `adultLikely` matters because the MVP scope is adult cardiac arrest only:
    /// `decideCprStart` returns `OUT_OF_SCOPE` and freezes the flow if the patient
    /// is not confirmed adult.
    public struct Scope: Equatable, Sendable {
        public var scenario: String = "adult_suspected_cardiac_arrest_cpr"
        public var adultLikely: FactSlot<Bool> = FactSlot()
        public var sceneSafe: FactSlot<Bool> = FactSlot()

        /// How the session was entered. `liveSession.js:1274` treats
        /// `entry_source == "wake_phrase" || Boolean(wake_phrase)` as a hands-free
        /// launch, so both keys have to survive the port or the wake-word path is
        /// indistinguishable from a button press.
        public var entrySource: String?
        /// `JSONValue` because the Node core stores either `true` or the matched
        /// phrase string here (`sessionReducer.js:359`), and both are read as truthy.
        public var wakePhrase: JSONValue?

        public init() {}
    }

    /// The clinical facts that drive the CPR decision.
    ///
    /// `breathingSource`/`breathingConfidence` are a shared pair spanning both breathing
    /// fields, distinct from the per-field slots. They track the last *accepted*
    /// breathing write: `updateBreathingFact` overwrites them unconditionally whenever
    /// arbitration lets the value through, so `agonal_breathing` from vision replaces
    /// `normal_breathing` provenance from STT. They are *not* first-write-wins -- that
    /// applies only to the unreachable `undefined` branch; see `SessionReducer`.
    /// Preserved because it is visible in serialised state.
    public struct ConfirmedFacts: Equatable, Sendable {
        public var responsive: FactSlot<Bool> = FactSlot()
        public var normalBreathing: FactSlot<Bool> = FactSlot()
        public var agonalBreathing: FactSlot<Bool> = FactSlot()
        public var breathingSource: String?
        public var breathingConfidence: Double?
        public var suspectedCardiacArrest: Bool = false
        /// Set when two observations disagree above the confidence floor. Freezes the
        /// stage and forces a re-ask rather than guessing. `nil` (not `false`) until
        /// the reducer's own default state seeds it explicitly to `false` -- the
        /// *other* JS `createInitialSessionState` (`domain/types.js`) never declares
        /// this key at all, so a fixture seeded from it must round-trip without it.
        public var recheckRequired: Bool?
        public var conflicts: [JSONValue] = []
        public var evidence: [JSONValue] = []

        /// ROSC marker. Deliberately *not* a `FactSlot`: the Node core writes a bare
        /// `true` plus a source and a timestamp, and never arbitrates or reverses it.
        /// See `SessionReducer` for why it must not touch `responsive`/`normalBreathing`.
        public var signsOfLife: Bool?
        public var signsOfLifeSource: String?
        public var signsOfLifeAt: String?

        /// Free-text chest observation (`"none"`, `"irregular"`, `"normal"`, ...).
        /// `Tristate` because the reducer writes an explicit null through unguarded --
        /// unlike the boolean facts, this one has no arbitration at all.
        public var chestMovement: Tristate<String> = .absent
        public var chestMovementSource: String?
        public var chestMovementConfidence: Double?

        public init() {}
    }

    /// `emergencyCallStatus` and `recordingStatus` are `String?`, not the closed
    /// `EmergencyCallStatus`/`RecordingStatus` enums, and not non-optional: the reducer
    /// copies `device_state.emergency_call_status` and `tool_result.status` through
    /// verbatim, including an explicit null, without validating either against the
    /// vocabulary. Typing them as enums would turn an off-table platform value into a
    /// decode failure mid-call.
    public struct ToolState: Equatable, Sendable {
        public var emergencyCallStatus: String? = "not_started"
        public var gpsAttached: Bool = false
        public var gpsAvailable: Bool?
        public var recordingStatus: String? = "not_started"
        public var handoverGenerated: Bool = false
        public var network: String?

        /// AED availability. Set from the `aed_available` intent and from metadata;
        /// `handoverReportGenerator.js:253` reads it for the report.
        public var aedStatus: String?
        public var aedSource: String?
        public var aedAvailableAt: String?
        /// A colloquial word the rescuer used for the AED. `aedSoftAlias` marks a
        /// low-confidence phonetic match, which `liveDriver.js:546` phrases differently.
        public var aedAlias: JSONValue?
        public var aedSoftAlias: Bool?

        public var emsStatus: String?
        public var emsArrivedAt: String?

        public init() {}
    }

    /// `totalCompressions` is `Double`, not `Int`, and `handPosition`/`armStraight`
    /// are `Tristate`, because the reducer copies these straight out of the event with
    /// no coercion: `compressions_delta` accumulates as JS arithmetic (so a fractional
    /// or negative delta lands verbatim), and an explicit null overwrites. The producer
    /// (`cprMetrics.js:314`) only ever emits `+= 1` from zero, so integral values are
    /// what actually occur -- but the reducer does not enforce that, and rounding here
    /// would diverge from Node on any event that does not come from vision.
    public struct CprState: Equatable, Sendable {
        public var started: Bool = false
        public var startedAt: String?
        public var totalCompressions: Double = 0
        public var currentRate: Double?
        public var averageRate: Double?
        public var qualityScore: Double?
        public var lastInterruptionSeconds: Double = 0
        public var lastCorrection: String?
        /// `JSONValue` rather than `HandPosition`/`Bool`: the reducer writes whatever the
        /// event carried, including a null or an off-vocabulary string, and
        /// `arm_straight` is only narrowed to a Bool when it arrives via `arm_posture`.
        public var handPosition: Tristate<JSONValue> = .absent
        public var armStraight: Tristate<JSONValue> = .absent
        public var qualitySource: String?
        public var qualityConfidence: Double?

        /// Whether `quality_source`/`quality_confidence` have ever been assigned
        /// (even to `nil`). `sessionReducer.js`'s own factory declares them as
        /// `null` upfront; `domain/types.js`'s factory does not declare them at
        /// all until `reduceCprQuality` fires for the first time. Mirrors
        /// `FactSlot.sourceConfidenceDeclared` — see its doc comment. Equality
        /// deliberately ignores it, matching the manual `==` there.
        public var qualityProvenanceDeclared: Bool = true

        public init() {}

        public static func == (lhs: CprState, rhs: CprState) -> Bool {
            lhs.started == rhs.started && lhs.startedAt == rhs.startedAt
                && lhs.totalCompressions == rhs.totalCompressions
                && lhs.currentRate == rhs.currentRate && lhs.averageRate == rhs.averageRate
                && lhs.qualityScore == rhs.qualityScore
                && lhs.lastInterruptionSeconds == rhs.lastInterruptionSeconds
                && lhs.lastCorrection == rhs.lastCorrection
                && lhs.handPosition == rhs.handPosition && lhs.armStraight == rhs.armStraight
                && lhs.qualitySource == rhs.qualitySource
                && lhs.qualityConfidence == rhs.qualityConfidence
        }
    }

    /// `aedStatus`/`aedAvailable` live here as well as on `ToolState` because
    /// `ruleFeedbackEngine.js:257` reads the rescuer copy when the event has no
    /// metadata. Both are `JSONValue` since an explicit null is written through.
    public struct RescuerState: Equatable, Sendable {
        public var emotion: Tristate<JSONValue> = .absent
        public var fatigueLevel: Tristate<JSONValue> = .absent
        public var hesitationSeconds: Tristate<JSONValue> = .known(.int(0))
        public var confidence: Tristate<JSONValue> = .absent
        public var source: String?
        public var aedStatus: Tristate<JSONValue> = .absent
        public var aedAvailable: Tristate<JSONValue> = .absent

        /// Whether `source` has ever been assigned (even to `nil`).
        /// `sessionReducer.js`'s own factory declares `rescuer_state.source` as
        /// `null` upfront; a fixture with `rescuer_state: {}` (seeded some other
        /// way, or cleared to a bare empty object) never declares it. Mirrors
        /// `FactSlot.sourceConfidenceDeclared` — see its doc comment. Equality
        /// deliberately ignores it, matching the manual `==` there.
        public var sourceDeclared: Bool = true

        public init() {}

        public static func == (lhs: RescuerState, rhs: RescuerState) -> Bool {
            lhs.emotion == rhs.emotion && lhs.fatigueLevel == rhs.fatigueLevel
                && lhs.hesitationSeconds == rhs.hesitationSeconds
                && lhs.confidence == rhs.confidence && lhs.source == rhs.source
                && lhs.aedStatus == rhs.aedStatus && lhs.aedAvailable == rhs.aedAvailable
        }
    }

    /// Tracks what has already been said, so the coach does not loop.
    public struct DialogueState: Equatable, Sendable {
        public var pendingQuestion: String?
        public var lastTtsIntent: Intent?
        public var lastTtsAt: String?
        public var repeatCount: Int = 0
        public var spokenIntents: [Intent] = []

        public init() {}
    }

    /// Per-throttle-key cooldowns backing `minIntervalMs` on guidance actions.
    public struct ActionControl: Equatable, Sendable {
        public var activePriority: Priority = .normal
        public var cooldowns: [String: JSONValue] = [:]

        public init() {}
    }

    /// `extra` carries keys the demo script invented that are not in the schema:
    /// `reduceDemoState` spreads the whole `event.demo_state` object in, so an unknown
    /// key lands on the state and shows up in serialised output. Modelling only the
    /// three known fields would silently drop them.
    public struct DemoState: Equatable, Sendable {
        public var scriptID: JSONValue?
        public var elapsedMs: JSONValue? = .int(0)
        public var currentStep: JSONValue?
        public var extra: [String: JSONValue] = [:]

        public init() {}
    }
}

// MARK: - FactSlot

/// A clinical fact together with where it came from and how sure we are.
///
/// The Node core stores these as three sibling keys built by string interpolation --
/// `responsive`, `responsive_source`, `responsive_confidence` (see
/// `updateConfirmedFact` in sessionReducer.js). Reproducing that with a dictionary
/// would lose type safety and make every read a stringly-typed lookup.
///
/// Instead the three travel together as a value, and `Codable` flattens them back
/// into sibling keys at the boundary. That flattening is what lets the conformance
/// corpus diff Swift output against Node output directly.
///
/// `value` is `Tristate` rather than `Bool?` because the reducer distinguishes
/// "never observed" from "observed but unresolved"; see `Tristate`.
public struct FactSlot<Value: Equatable & Sendable>: Equatable, Sendable {
    public var value: Tristate<Value>
    public var source: String?
    public var confidence: Double?

    /// Whether `source`/`confidence` have ever been assigned (even to `nil`).
    ///
    /// The two JS `createInitialSessionState` factories disagree on whether a
    /// never-touched slot's `_source`/`_confidence` keys exist at all:
    /// `sessionReducer.js`'s declares them upfront as `null`; `domain/types.js`'s
    /// does not declare `normal_breathing_source`/`agonal_breathing_source` (etc.)
    /// until `updateBreathingFact` assigns them for the first time. `Codable`
    /// reads this flag to decide `encodeIfPresent` vs. an unconditional `null`.
    /// Every write site that assigns `source`/`confidence` must also set this to
    /// `true`; equality deliberately ignores it below since it is
    /// presentation-only and two slots with the same resolved facts should
    /// compare equal regardless of which factory seeded them.
    public var sourceConfidenceDeclared: Bool

    public init(
        value: Tristate<Value> = .unknown,
        source: String? = nil,
        confidence: Double? = nil,
        sourceConfidenceDeclared: Bool = true
    ) {
        self.value = value
        self.source = source
        self.confidence = confidence
        self.sourceConfidenceDeclared = sourceConfidenceDeclared
    }

    public static func == (lhs: FactSlot, rhs: FactSlot) -> Bool {
        lhs.value == rhs.value && lhs.source == rhs.source && lhs.confidence == rhs.confidence
    }

    /// True when a resolved value is present. Distinct from `isPresent`: a slot the
    /// reducer has touched but could not resolve is present without being known.
    public var isKnown: Bool { value.isKnown }

    /// The resolved value, or nil when absent or unknown.
    public var resolved: Value? { value.value }
}
