/// The twelve protocol stages of the adult cardiac-arrest flow.
///
/// Closed enum, ported from `src/domain/stages.js`. The vocabulary is frozen at
/// knowledge schema v0.1, so a value outside this set is a bug rather than an
/// input to tolerate -- a decode failure here is the desired behaviour.
///
/// Contrast with `Intent`, which is knowledge-driven and open: Gemma can emit an
/// out-of-table intent string and `ActionValidator` is written to reject it
/// gracefully. Stages never arrive from the model.
public enum AgentStage: String, CaseIterable, Codable, Sendable {
    case s0Init = "S0_INIT"
    case s1SceneSafe = "S1_SCENE_SAFE"
    case s2CheckResponse = "S2_CHECK_RESPONSE"
    case s3CheckBreathing = "S3_CHECK_BREATHING"
    case s4SuspectedArrest = "S4_SUSPECTED_ARREST"
    case s5CallEmergency = "S5_CALL_EMERGENCY"
    case s6CprReady = "S6_CPR_READY"
    case s7CprLoop = "S7_CPR_LOOP"
    case s8Assistance = "S8_ASSISTANCE"
    case s9Handover = "S9_HANDOVER"
    case monitorResponse = "MONITOR_RESPONSE"
    case monitorBreathing = "MONITOR_BREATHING"
}

extension AgentStage {
    /// Linear protocol order, S0 through S9 followed by the two monitor stages.
    /// Mirrors `AgentStageOrder`; the monitor stages sit at the end because they
    /// are off the main line, not because they follow S9.
    public static let ordered: [AgentStage] = [
        .s0Init, .s1SceneSafe, .s2CheckResponse, .s3CheckBreathing,
        .s4SuspectedArrest, .s5CallEmergency, .s6CprReady, .s7CprLoop,
        .s8Assistance, .s9Handover, .monitorResponse, .monitorBreathing,
    ]

    /// Stages where the rescuer is past the arrest decision, so compressions are
    /// either underway or imminent. Mirrors `isCprStartStage` in
    /// LocalAgentTransport.kt.
    public var isCprStage: Bool {
        switch self {
        case .s4SuspectedArrest, .s5CallEmergency, .s6CprReady, .s7CprLoop, .s8Assistance:
            return true
        default:
            return false
        }
    }

    /// Stages that drive the metronome. Mirrors `isMetronomeStage`.
    public var isMetronomeStage: Bool {
        self == .s7CprLoop || self == .s8Assistance
    }

    /// Post-ROSC observation stages, reachable when signs of life return.
    public var isMonitorStage: Bool {
        self == .monitorResponse || self == .monitorBreathing
    }
}

/// The legal stage graph, ported from `StageTransitions`.
///
/// Two properties here are easy to lose in translation and both are load-bearing:
///
/// - S1 and S7 include **themselves** as legal successors, because re-emitting the
///   same stage is how the agent stays put while re-prompting.
/// - The MONITOR stages are **reversible** back into `S7_CPR_LOOP`: a patient who
///   regained circulation can deteriorate, and the rescuer must be able to restart
///   compressions. Dropping that edge would trap the session in monitoring.
public enum StageTransitions {
    public static let allowed: [AgentStage: Set<AgentStage>] = [
        .s0Init: [.s1SceneSafe],
        .s1SceneSafe: [.s1SceneSafe, .s2CheckResponse],
        .s2CheckResponse: [.s3CheckBreathing, .monitorResponse],
        .s3CheckBreathing: [.s4SuspectedArrest, .monitorBreathing],
        .s4SuspectedArrest: [.s5CallEmergency],
        .s5CallEmergency: [.s6CprReady],
        .s6CprReady: [.s7CprLoop],
        // ROSC from the CPR loop stops compressions and moves to monitoring.
        .s7CprLoop: [.s7CprLoop, .s8Assistance, .s9Handover, .monitorBreathing],
        .s8Assistance: [.s7CprLoop],
        .s9Handover: [],
        .monitorResponse: [.s7CprLoop],
        .monitorBreathing: [.s7CprLoop],
    ]

    /// Whether `to` is a legal successor of `from`.
    public static func isAllowed(from: AgentStage, to: AgentStage) -> Bool {
        allowed[from]?.contains(to) ?? false
    }

    /// The legal successors of `stage`, in protocol order for stable output.
    public static func nextStages(from stage: AgentStage) -> [AgentStage] {
        let set = allowed[stage] ?? []
        return AgentStage.ordered.filter(set.contains)
    }
}
