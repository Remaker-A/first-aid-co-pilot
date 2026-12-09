import FirstAidDomain

/// How much of the rescuer's attention the screen may ask for right now.
///
/// Ported from Android `AttentionMode.kt`. The rescuer's eyes are the scarce
/// resource: during compressions they belong on the patient, so the screen
/// drops to one enormous instruction; while waiting for an AED they can be
/// spared for a checklist. The mode is derived, never stored -- it is a pure
/// function of the stage and the overlay the rule engine asked for, so it can
/// never disagree with the guidance on screen.
public enum AttentionMode: Equatable, Sendable {
    /// Regular guidance: instruction plus supporting detail.
    case coach
    /// Compressions underway. One instruction, as large as the screen allows.
    case eyesOff
    /// A glance is enough -- assistance and AED stages.
    case glanceable
}

/// Pure presentation decisions shared by the coach screen's views.
///
/// Lives in `FirstAidLiveCore` rather than the UI target on purpose: every
/// function here is a total function of its inputs, so the whole file tests on
/// macOS with `swift test` -- no simulator, no code signing. Anything that
/// needs a `Color` or a `Font` belongs in `FADesign` instead.
public enum CoachPresentation {

    // MARK: - Attention mode

    /// Folds the legacy spelling of the rate overlay.
    ///
    /// `cpr_quality_feedback` and `rate_feedback` are the same overlay under two
    /// names; the rule tables still emit both. Normalising here means every
    /// caller compares against one vocabulary.
    public static func normalizeOverlayMode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return raw == "cpr_quality_feedback" ? "rate_feedback" : raw
    }

    /// Overlays that mean "the rescuer is compressing right now".
    private static let eyesOffModes: Set<String> = [
        "cpr_loop",
        "continue_compressions",
        "rate_feedback",
        "arm_posture_feedback",
        "hand_position_feedback",
    ]

    /// Overlays that mean "someone else is doing something; glance and confirm".
    private static let glanceableModes: Set<String> = [
        "rescuer_assistance",
        "aed_assistance",
    ]

    /// The attention mode for a stage and overlay.
    ///
    /// The order of the two checks is load-bearing and must not be swapped:
    ///
    /// - **Glanceable is tested first and does not require a stage.** An AED
    ///   arriving mid-compression emits `aed_assistance` while the session is
    ///   still at S7; testing eyes-off first would keep the 62pt compression
    ///   headline on screen while the rescuer is being asked to attach pads.
    /// - **Eyes-off requires both S7 and a known CPR overlay.** An unrecognised
    ///   overlay string falls back to `.coach` rather than to the most
    ///   attention-hungry layout -- a mode the app has not been taught is not a
    ///   reason to hide the supporting text.
    public static func attentionMode(stage: AgentStage, overlayMode: String?) -> AttentionMode {
        let mode = normalizeOverlayMode(overlayMode)

        if stage == .s8Assistance || (mode.map(glanceableModes.contains) ?? false) {
            return .glanceable
        }
        if stage == .s7CprLoop, mode.map(eyesOffModes.contains) ?? false {
            return .eyesOff
        }
        return .coach
    }

    /// Whether the ambience layer should draw its rate sweep arc.
    public static func showsRateSweep(_ mode: String?) -> Bool {
        guard let mode = normalizeOverlayMode(mode) else { return false }
        return mode == "rate_feedback" || mode == "continue_compressions" || mode == "cpr_loop"
    }

    // MARK: - Stage naming

    /// The stage, in words a rescuer can read.
    ///
    /// Exists because the screen used to render `stage.rawValue`, which put
    /// `S7_CPR_LOOP` in front of someone doing chest compressions. Engine
    /// identifiers are for the log, never for the rescuer.
    public static func stageLabel(_ stage: AgentStage) -> String {
        switch stage {
        case .s0Init: return "待命"
        case .s1SceneSafe: return "安全"
        case .s2CheckResponse: return "反应"
        case .s3CheckBreathing: return "呼吸"
        case .s4SuspectedArrest: return "判定"
        case .s5CallEmergency: return "呼叫"
        case .s6CprReady: return "准备"
        case .s7CprLoop: return "按压"
        case .s8Assistance: return "协助"
        case .s9Handover: return "交接"
        case .monitorResponse, .monitorBreathing: return "观察"
        }
    }

    /// The nine segments of the progress rail, S1 through S9.
    ///
    /// Android's rail labels index 4 and 5 both read 「呼叫」, which makes two
    /// segments indistinguishable and reads as a stutter under VoiceOver. S4 is
    /// the arrest decision, so it is named for that.
    public static let railLabels = [
        "安全", "反应", "呼吸", "判定", "呼叫", "准备", "按压", "协助", "交接",
    ]

    /// Where `stage` sits on the rail: 1...9 for S1-S9, 0 before the flow
    /// starts, -1 for the off-rail monitor stages.
    ///
    /// **Do not reimplement this as `AgentStage.ordered.firstIndex(of:)`.**
    /// `ordered` begins at `.s0Init`, so every stage would come back one too
    /// high, and `.s9Handover` would return 9 against a nine-element
    /// `railLabels` -- an out-of-range crash at the last stage of a real
    /// resuscitation. The rail is 1-based because it counts *steps taken*, and
    /// S0 is the absence of one.
    public static func railIndex(_ stage: AgentStage) -> Int {
        switch stage {
        case .s0Init: return 0
        case .s1SceneSafe: return 1
        case .s2CheckResponse: return 2
        case .s3CheckBreathing: return 3
        case .s4SuspectedArrest: return 4
        case .s5CallEmergency: return 5
        case .s6CprReady: return 6
        case .s7CprLoop: return 7
        case .s8Assistance: return 8
        case .s9Handover: return 9
        case .monitorResponse, .monitorBreathing: return -1
        }
    }

    // MARK: - Compression quality

    /// The band a quality score falls in, or `pending` when the score is absent
    /// but a reading is expected.
    public enum QualityTone: Equatable, Sendable {
        case good
        case steady
        case adjust
        /// Compressions are underway but vision has not produced a score yet.
        case pending
    }

    /// Which band to render, or nil to hide the readout entirely.
    ///
    /// The `pending` case is the reason this returns an optional rather than a
    /// tone: outside the compression stages a missing score means "not
    /// applicable" and the readout should not be on screen at all, while inside
    /// them it means "measuring" and hiding the row would read as the camera
    /// having failed. What it must never do is coalesce a missing score to 0 --
    /// `CprQuality` reports nil precisely so that a gated frame is not mistaken
    /// for terrible technique.
    public static func qualityTone(score: Double?, stage: AgentStage) -> QualityTone? {
        guard let score else {
            switch stage {
            case .s6CprReady, .s7CprLoop, .s8Assistance: return .pending
            default: return nil
            }
        }
        if score >= 80 { return .good }
        if score >= 60 { return .steady }
        return .adjust
    }

    /// A one-character word for the tone, shown beside the number.
    ///
    /// Carries the same information as the colour, for a rescuer who cannot
    /// distinguish the green from the amber.
    public static func toneWord(_ tone: QualityTone) -> String {
        switch tone {
        case .good: return "好"
        case .steady: return "稳"
        case .adjust: return "调"
        case .pending: return "检测中"
        }
    }

    /// Target compression rate band, shown under the rate cell so the number has
    /// a reference without the rescuer having to remember one.
    public static let targetRateText = "100–120"

    // MARK: - Tools

    /// A human title for a tool prompt.
    ///
    /// The alert used to title itself with the raw tool type, so a share request
    /// announced itself as `share_recorded_video`.
    public static func toolTitle(_ type: String) -> String {
        switch type {
        case "share_recorded_video", "share_video": return "分享录像"
        case "generate_handover_report": return "生成交接报告"
        case "emergency_call": return "呼叫 120"
        default: return "需要确认"
        }
    }
}
