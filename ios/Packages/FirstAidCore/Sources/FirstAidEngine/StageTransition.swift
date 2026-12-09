import FirstAidDomain

/// The S0-S9 stage transition table.
///
/// Port of `getNextStage` in `src/engine/stateMachine.js`. Pure function of
/// `(state, event, decision)`; it never mutates state and never emits guidance.
///
/// The platform layer must never call anything that writes `currentStage` directly --
/// see docs/Android_Development_Prep.md §11. This function is the only authority on
/// stage progression.
public enum StageTransition {

    /// Computes the stage that should follow, given the current state and one event.
    ///
    /// Three cross-cutting guards run *before* the per-stage switch, and their order
    /// matters:
    ///
    /// 1. **Handover short-circuits everything.** Paramedics arriving outranks any
    ///    in-progress step; there is no stage from which handover is illegal.
    /// 2. **Unresolved conflict freezes the stage.** Returning `currentStage` keeps
    ///    the flow parked while the coach re-asks, rather than advancing on
    ///    contradictory facts.
    /// 3. **Out of scope freezes too**, for the same reason.
    public static func next(
        state: SessionState,
        event: PerceptionEvent?,
        decision: CprStartDecision
    ) -> AgentStage {
        let current = state.currentStage

        if isHandoverRequested(event) { return .s9Handover }
        if decision == .recheckOnConflict { return current }
        if decision == .outOfScope { return current }

        switch current {
        case .s0Init:
            return .s1SceneSafe

        case .s1SceneSafe:
            let safe = state.scope.sceneSafe.resolved == true
                || event?.metadata["scene_safe"]?.boolValue == true
            return safe ? .s2CheckResponse : .s1SceneSafe

        case .s2CheckResponse:
            // Three-way: responsive -> monitor, unresponsive -> assess breathing,
            // still unknown -> stay and re-ask. This is why `responsive` is a
            // Tristate and not a Bool.
            switch state.confirmedFacts.responsive.resolved {
            case .some(true): return .monitorResponse
            case .some(false): return .s3CheckBreathing
            case .none: return .s2CheckResponse
            }

        case .s3CheckBreathing:
            if state.confirmedFacts.normalBreathing.resolved == true {
                return .monitorBreathing
            }
            // Requires BOTH an actual breathing observation and a START_CPR decision.
            // Absence of a breathing report is not evidence of arrest, so a bare
            // START_CPR without an observation must not advance the funnel.
            if hasBreathingObservation(state.confirmedFacts), decision == .startCpr {
                return .s4SuspectedArrest
            }
            return .s3CheckBreathing

        case .s4SuspectedArrest:
            return decision == .startCpr ? .s5CallEmergency : current

        case .s5CallEmergency:
            return isEmergencyCallStarted(state.toolState, event) ? .s6CprReady : current

        case .s6CprReady:
            let compressing = state.cprState.started
                || CprEventGuards.isActionableCprQuality(event)
            return compressing ? .s7CprLoop : current

        case .s7CprLoop:
            // ROSC: the patient moved, woke, or started breathing. Stop compressions
            // and observe. Checked before assistance so a recovering patient is never
            // routed to a fatigue swap instead.
            if isSignsOfLife(event) { return .monitorBreathing }
            return isAssistanceNeeded(event) ? .s8Assistance : .s7CprLoop

        case .s8Assistance:
            let done = CprEventGuards.isActionableCprQuality(event)
                || isAssistanceComplete(event)
            return done ? .s7CprLoop : .s8Assistance

        case .monitorResponse, .monitorBreathing:
            // ROSC is reversible: a patient who regained circulation can arrest
            // again. Re-entry is deliberately low-threshold ("易开难停") -- resumed
            // compressions, a re-confirmed absence of breathing, a fresh
            // unresponsive report, or an explicit restart all re-enter the loop.
            return isCprRestart(event) ? .s7CprLoop : current

        case .s9Handover:
            return current
        }
    }

    // MARK: - Guards

    /// Handover outranks every other transition, so this is checked first.
    static func isHandoverRequested(_ event: PerceptionEvent?) -> Bool {
        guard let event else { return false }
        if event.eventType == .handoverRequested { return true }
        if event.metadata["ems_arrived"]?.boolValue == true { return true }
        let intent = event.userInput?.intent
        return intent == .paramedicsArrived || intent == Intent("emergency_team_arrived")
    }

    /// Whether breathing has actually been assessed, as opposed to merely not
    /// contradicted.
    ///
    /// `breathingSource != nil` is the load-bearing clause: it is set even when the
    /// observation resolved to unknown, which is what distinguishes "we looked and
    /// could not tell" from "nobody has looked". Only the former may advance S3.
    static func hasBreathingObservation(_ facts: SessionState.ConfirmedFacts) -> Bool {
        facts.breathingSource != nil
            || facts.normalBreathing.isKnown
            || facts.agonalBreathing.resolved == true
    }

    /// The call counts as underway from `started`, not only `connected` -- waiting for
    /// a connection before allowing compressions would cost chest-compression time.
    static func isEmergencyCallStarted(
        _ toolState: SessionState.ToolState,
        _ event: PerceptionEvent?
    ) -> Bool {
        if toolState.emergencyCallStatus == "started"
            || toolState.emergencyCallStatus == "connected" {
            return true
        }
        if event?.deviceState?["emergency_call_started"]?.boolValue == true { return true }
        return event?.userInput?.intent == .emergencyCalled
    }

    /// Signs of life during compressions. Recognised through the dedicated ROSC
    /// intents and also through the ordinary responsive / normal-breathing intents,
    /// so any "他动了 / 他醒了 / 又有呼吸了" utterance in S7 stops compressions.
    static let signsOfLifeIntents: Set<Intent> = [
        .signsOfLife, .patientRecovered, .patientResponsive,
        "responsive", .normalBreathing, .normalBreathingPresent,
    ]

    static func isSignsOfLife(_ event: PerceptionEvent?) -> Bool {
        guard let event else { return false }
        if let intent = event.userInput?.intent, signsOfLifeIntents.contains(intent) {
            return true
        }
        if event.metadata["signs_of_life"]?.boolValue == true { return true }
        return event.patientState?.signsOfLife.value == true
    }

    /// A second rescuer or an AED is needed: hand off compressions rather than let
    /// quality decay.
    static func isAssistanceNeeded(_ event: PerceptionEvent?) -> Bool {
        isFatigued(event) || isAedEvent(event)
    }

    static func isFatigued(_ event: PerceptionEvent?) -> Bool {
        let fatigue = event?.rescuerState?["fatigue_level"]?.stringValue
        return fatigue == "high" || fatigue == "exhausted"
    }

    static func isAedEvent(_ event: PerceptionEvent?) -> Bool {
        guard let event else { return false }
        // Five sources, ported from `isAedEvent` in src/engine/stateMachine.js:536-544.
        // Order matches JS: metadata.aed_available, metadata.aed_status, device_state,
        // rescuer_state, then the aed_available intent.
        if event.metadata["aed_available"]?.boolValue == true { return true }
        if event.metadata["aed_status"]?.stringValue == "available" { return true }
        if event.deviceState?["aed_available"]?.boolValue == true { return true }
        if event.rescuerState?["aed_available"]?.boolValue == true { return true }
        return event.userInput?.intent == .aedAvailable
    }

    static func isAssistanceComplete(_ event: PerceptionEvent?) -> Bool {
        guard let event else { return false }
        if event.eventType.rawValue == "assistance_completed" { return true }
        let intent = event.userInput?.intent
        return intent == Intent("assistance_completed") || intent == Intent("continue_cpr")
    }

    /// Re-entry from a MONITOR stage. Intentionally permissive: under-triggering here
    /// means a re-arrested patient goes uncompressed, which is far worse than
    /// resuming compressions a few seconds early on someone who recovered.
    static let cprRestartIntents: Set<Intent> = [
        "continue_cpr", .noNormalBreathing, .breathingAbsent,
        .agonalBreathing, .patientUnresponsive, "unresponsive",
        .compressionsReported,
    ]

    static func isCprRestart(_ event: PerceptionEvent?) -> Bool {
        guard let event else { return false }
        if let intent = event.userInput?.intent, cprRestartIntents.contains(intent) {
            return true
        }
        if event.metadata["cpr_restart"]?.boolValue == true { return true }
        return CprEventGuards.isActionableCprQuality(event)
    }
}
