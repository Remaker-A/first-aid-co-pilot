// Closed protocol vocabularies, ported from src/domain/types.js.
//
// Every enum here is frozen by knowledge schema v0.1. Decoding an out-of-set value
// should fail loudly, which is what a Swift enum gives us for free.
//
// The deliberate exception is `Intent` (see Intent.swift): it is knowledge-driven,
// Gemma can emit strings outside the table, and `responseParser.js` exists to
// reject those gracefully. Modelling intent as an enum would convert a validator
// rejection into a crash.

/// Action urgency. Governs interruption arbitration and TTS length limits.
///
/// `silent` is never produced by the state machine or rule feedback — it is emitted
/// only by `createBlockedAction` in `src/engine/actionValidator.js` for the
/// `defer_to_critical_action` fallback that a lower-priority action is re-issued as
/// when it tries to interrupt a critical one (see conformance case
/// `low_priority_may_not_interrupt_a_critical_action.json`). It carries no
/// instruction; the dispatcher's `resolvePlaybackMode` maps it to `queue` and the
/// dispatcher suppresses its fallback injection for `priority == "silent"`.
/// `PRIORITY_RANK` in actionValidator.js is `{silent:0, low:1, normal:2, high:3,
/// critical:4}`; keep `priorityRank` in FirstAidEngine in that exact order.
public enum Priority: String, CaseIterable, Codable, Sendable {
    case critical
    case high
    case normal
    case low
    case silent
}

/// Who produced a `GuidanceAction`. Feeds `guidanceArbitration`'s priority ladder.
public enum ActionSource: String, CaseIterable, Codable, Sendable {
    case stateMachine = "state_machine"
    case ruleFeedback = "rule_feedback"
    case gemmaAgent = "gemma_agent"
    case demoScript = "demo_script"
    /// Default source applied by `ActionValidator.normalize` when the candidate omits
    /// one (JS `actionValidator.js:161`). Listed for vocabulary completeness; the
    /// validator itself compares raw `source` strings, not this enum.
    case validator
    /// Source stamped on every blocked action by `createBlockedAction`
    /// (JS `actionValidator.js:399`).
    case actionValidator = "action_validator"
}

/// Where a `PerceptionEvent` came from. Perception reports facts and confidence
/// only; it never makes medical decisions.
public enum EventSource: String, CaseIterable, Codable, Sendable {
    case stt
    case visionPatient = "vision_patient"
    case visionCpr = "vision_cpr"
    case visionRescuer = "vision_rescuer"
    case device
    case demoScript = "demo_script"
    /// On-device Gemma NLU (feature E). Activates the strong-confidence floor
    /// (0.75) in `SessionReducer.userConfidence`/`patientConfidence` for an
    /// unscored fact — previously dead code, because no event source produced
    /// the `"gemma_nlu"` string those functions compare against. Adding the case
    /// alone changes no observable behavior until a producer emits a
    /// `.gemmaNlu` event (Phase 4 orchestration).
    case gemmaNlu = "gemma_nlu"
    /// A safety-sensitive Gemma candidate that the rescuer explicitly accepted.
    /// These events carry confidence 1.0 plus the original model attribution.
    case userConfirmedGemma = "user_confirmed_gemma"
}

/// Session mode. `demoReplay` drives the scripted scenarios used as conformance
/// fixtures; `realPerception` is live sensors.
public enum Mode: String, CaseIterable, Codable, Sendable {
    case realPerception = "real_perception"
    case demoAssisted = "demo_assisted"
    case demoReplay = "demo_replay"
}

/// The kind of observation an event carries.
public enum EventType: String, CaseIterable, Codable, Sendable {
    case sessionStarted = "session_started"
    case userResponse = "user_response"
    case patientStateUpdate = "patient_state_update"
    case breathingUpdate = "breathing_update"
    case cprQualityUpdate = "cpr_quality_update"
    case rescuerStateUpdate = "rescuer_state_update"
    case deviceStateUpdate = "device_state_update"
    case toolResult = "tool_result"
    case handoverRequested = "handover_requested"
}

/// How a new utterance treats one already playing.
///
/// `queue` and `never` are emitted only by `createBlockedAction` in
/// `src/engine/actionValidator.js` (the validator-suppressed fallback actions),
/// never by the state machine or rule feedback. They must be representable on the
/// wire even though no approved guidance action uses them: a `GuidanceAction` that
/// the validator rejects is re-issued as a blocked action whose `tts.interrupt_policy`
/// is `queue` (stay in line) or `never` (silent defer), and the dispatcher's
/// `resolvePlaybackMode` branches on both.
public enum InterruptPolicy: String, CaseIterable, Codable, Sendable {
    case interruptLowerPriority = "interrupt_lower_priority"
    case doNotInterrupt = "do_not_interrupt"
    case doNotInterruptCritical = "do_not_interrupt_critical"
    case replaceSameIntent = "replace_same_intent"
    case queue
    case never
}

/// Delivery tone for TTS.
public enum TtsTone: String, CaseIterable, Codable, Sendable {
    case calmFirm = "calm_firm"
    case calmSoft = "calm_soft"
    case urgent
}

/// Delivery rate for TTS. On iOS these map onto multiples of
/// `AVSpeechUtteranceDefaultSpeechRate`, not onto raw sherpa ratios.
public enum TtsSpeed: String, CaseIterable, Codable, Sendable {
    case slow
    case normal
    case fast
}

/// Lifecycle of the 120 call. `userAlreadyCalled` matters because it lets S5
/// advance without the app placing a call.
public enum EmergencyCallStatus: String, CaseIterable, Codable, Sendable {
    case notStarted = "not_started"
    case prepared
    case started
    case connected
    case failed
    case userAlreadyCalled = "user_already_called"
}

/// The CPR go/no-go decision, ported from `src/engine/cprStartRule.js`.
///
/// This is the single source of the arrest decision and is deliberately a closed
/// enum: five outcomes, no others, never model-influenced.
public enum CprStartDecision: String, CaseIterable, Codable, Sendable {
    case startCpr = "START_CPR"
    case prepareEmergencyCall = "PREPARE_EMERGENCY_CALL"
    case monitorAndCallHelp = "MONITOR_AND_CALL_HELP"
    case outOfScope = "OUT_OF_SCOPE"
    case recheckOnConflict = "RECHECK_ON_CONFLICT"
}
