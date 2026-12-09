/// An intent name: open vocabulary, backed by a raw string.
///
/// This is deliberately **not** a Swift enum, even though `knowledge/allowed_intents.json`
/// enumerates 59 intents across 12 stages and could be exhaustively listed.
///
/// Two reasons:
///
/// 1. **Gemma can emit anything.** `src/gemma/responseParser.js` is written to reject
///    unknown intents gracefully and fall back to the deterministic action. With an
///    enum, an off-table string becomes a decode failure -- turning a handled
///    validator rejection into a crash, mid-CPR.
/// 2. **The table is data, not code.** Stage/intent pairs live in the knowledge base
///    so they can be audited and revised without recompiling. Mirroring them into the
///    type system would create a second source of truth that silently drifts.
///
/// Validity is therefore a runtime question answered by `KnowledgeBase` and
/// `ActionValidator`, not a parse-time one. The static members below are spelling
/// insurance for intents referenced directly in rule code, not a closed set.
///
/// Note the vocabulary is wider than `allowed_intents.json`: that file governs
/// **Gemma's** output (`gemma_intents_by_stage`), while the fast router also
/// produces user-input intents such as `signs_of_life` and `compressions_reported`
/// that never appear there. `ActionValidator` checks the two namespaces separately.
public struct Intent: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public var description: String { rawValue }
}

extension Intent {
    // Scene and response assessment.
    public static let confirmSceneSafe: Intent = "confirm_scene_safe"
    public static let askResponseCheck: Intent = "ask_response_check"
    public static let patientUnresponsive: Intent = "patient_unresponsive"
    public static let patientResponsive: Intent = "patient_responsive"

    // Breathing assessment. Six granular values that `INTENT_ALIASES` in
    // src/voice/intentResolver.js folds into three on the wire -- conformance
    // comparisons must run *after* that normalisation.
    public static let askBreathingCheck: Intent = "ask_breathing_check"
    public static let normalBreathing: Intent = "normal_breathing"
    public static let noNormalBreathing: Intent = "no_normal_breathing"
    public static let normalBreathingPresent: Intent = "normal_breathing_present"
    public static let normalBreathingAbsent: Intent = "normal_breathing_absent"
    public static let breathingAbsent: Intent = "breathing_absent"
    public static let agonalBreathing: Intent = "agonal_breathing"
    public static let clarifyBreathing: Intent = "clarify_breathing"

    // Arrest, emergency call, CPR.
    public static let suspectedCardiacArrest: Intent = "suspected_cardiac_arrest"
    public static let emergencyCalled: Intent = "emergency_called"
    public static let askEmergencyCall: Intent = "ask_emergency_call"
    public static let startCpr: Intent = "start_cpr"
    public static let compressionsReported: Intent = "compressions_reported"
    public static let correctCompressionRate: Intent = "correct_compression_rate"
    public static let correctHandPosition: Intent = "correct_hand_position"
    public static let correctArmPosture: Intent = "correct_arm_posture"
    public static let correctInterruption: Intent = "correct_interruption"

    // ROSC. Consumed by the state machine to leave S7 and stop compressions;
    // these were missing from LiveFastIntentRouter.kt until the parity fix.
    public static let signsOfLife: Intent = "signs_of_life"
    public static let patientRecovered: Intent = "patient_recovered"

    // AED, assistance, handover.
    public static let aedAvailable: Intent = "aed_available"
    public static let askAedHelp: Intent = "ask_aed_help"
    public static let paramedicsArrived: Intent = "paramedics_arrived"
    public static let handoverReport: Intent = "handover_report"

    // Conversational.
    public static let askNextStep: Intent = "ask_next_step"
    public static let stepDone: Intent = "step_done"
    public static let unknown: Intent = "unknown"
}
