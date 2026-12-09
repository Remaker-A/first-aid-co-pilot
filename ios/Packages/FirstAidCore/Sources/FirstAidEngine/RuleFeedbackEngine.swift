import FirstAidDomain

/// CPR-quality corrections in real time, ported from
/// `src/engine/ruleFeedbackEngine.js`.
///
/// Pure function of `(state, event)` — no side effects, no I/O. Only fires
/// when the session is in `S7_CPR_LOOP` and the current + next stage are both
/// `S7_CPR_LOOP` (i.e. no real stage transition is happening this turn). When it
/// returns a non-nil action, `AgentTurnRunner` uses that action and skips the
/// `buildStateAction` switch entirely.
public enum RuleFeedbackEngine {

    static let targetBpm = 110
    static let rateLow = 100.0
    static let rateHigh = 120.0
    static let interruptionSeconds = 2.0

    public static func createRuleFeedbackAction(
        state: SessionState,
        event: PerceptionEvent?,
        clock: Clock,
        idGenerator: IDGenerator
    ) -> GuidanceAction? {
        guard state.currentStage == .s7CprLoop else { return nil }
        let feedback = selectRuleFeedback(state: state, event: event)
        guard let feedback else { return nil }
        return buildFeedbackAction(state: state, feedback: feedback, event: event,
                                   clock: clock, idGenerator: idGenerator)
    }

    // MARK: - Feedback selection

    private static func selectRuleFeedback(state: SessionState, event: PerceptionEvent?) -> FeedbackSpec? {
        let m = readMetrics(state: state, event: event)

        // 1. Interruption — safety-first, checked before any quality correction.
        let hasActionableFreshRate: Bool
        if let rate = m.compressionRate {
            hasActionableFreshRate = m.hasFreshCompressionRate && (rate < rateLow || rate > rateHigh)
        } else {
            hasActionableFreshRate = false
        }
        if m.interruptionSeconds >= interruptionSeconds && !hasActionableFreshRate {
            return FeedbackSpec(
                intent: "correct_compression_interruption",
                priority: .critical,
                reasonCodes: ["compression_interrupted",
                              "interruption_\(Int(m.interruptionSeconds.rounded()))s"],
                throttleKey: "correction.interruption",
                minIntervalMs: 5000,
                tts: ("不要停，继续按压。", .urgent),
                ui: ("继续按压", "中断时间过长", ["不要停", "继续按压"]),
                visualOverlay: .object(["mode": "continue_compressions"]),
                logDetail: "compression_interrupted"
            )
        }

        // 2. Hand position
        if let hp = getHandPositionFeedback(m.handPosition) {
            return hp
        }

        // 3. Rate low
        if let rate = m.compressionRate, rate < rateLow {
            return FeedbackSpec(
                intent: "correct_compression_rate",
                priority: .high,
                reasonCodes: ["compression_rate_low",
                              "rate_\(Int(rate.rounded()))_per_min"],
                throttleKey: "correction.rate_low",
                minIntervalMs: 8000,
                tts: ("再快一点，跟着节拍按。", .calmFirm),
                ui: ("按压偏慢", "目标 100-120 次/分钟", ["偏慢", "跟着节拍"]),
                visualOverlay: .object(["mode": "rate_feedback"]),
                logDetail: "compression_rate_low"
            )
        }

        // 4. Rate high
        if let rate = m.compressionRate, rate > rateHigh {
            return FeedbackSpec(
                intent: "correct_compression_rate",
                priority: .high,
                reasonCodes: ["compression_rate_high",
                              "rate_\(Int(rate.rounded()))_per_min"],
                throttleKey: "correction.rate_high",
                minIntervalMs: 8000,
                tts: ("稍微慢一点，跟着节拍按。", .calmFirm),
                ui: ("按压偏快", "目标 100-120 次/分钟", ["偏快", "跟着节拍"]),
                visualOverlay: .object(["mode": "rate_feedback"]),
                logDetail: "compression_rate_high"
            )
        }

        // 5. Arm bent
        if m.armBent {
            return FeedbackSpec(
                intent: "correct_arm_posture",
                priority: .high,
                reasonCodes: ["arm_bent"],
                throttleKey: "correction.arm_bent",
                minIntervalMs: 8000,
                tts: ("手臂伸直，用上半身向下压。", .calmFirm),
                ui: ("手臂伸直", "用上半身向下压", ["手臂伸直", "向下压"]),
                visualOverlay: .object(["mode": "arm_posture_feedback"]),
                logDetail: "arm_bent"
            )
        }

        // 6. Fatigue
        if m.fatigueLevel == "high" || m.fatigueLevel == "exhausted" {
            return FeedbackSpec(
                intent: "assist_rescuer_fatigue",
                priority: .normal,
                reasonCodes: ["rescuer_fatigue_\(m.fatigueLevel ?? "")"],
                throttleKey: "assistance.fatigue",
                minIntervalMs: 15000,
                tts: ("如果旁边有人，请准备换手。", .calmFirm),
                ui: ("准备换手", "尽量保持按压不中断", ["疲劳提醒", "准备换手"]),
                visualOverlay: .object(["mode": "rescuer_assistance"]),
                logDetail: "rescuer_fatigue"
            )
        }

        // 7. AED
        if m.aedAvailable == true || m.aedStatus == "available" {
            return FeedbackSpec(
                intent: "assist_aed",
                priority: .normal,
                reasonCodes: ["aed_available"],
                throttleKey: "assistance.aed",
                minIntervalMs: 15000,
                tts: ("打开 AED，跟着它的语音做，先继续按压。", .calmFirm),
                ui: ("AED 到达", "继续胸外按压", ["AED", "继续按压"]),
                visualOverlay: .object(["mode": "aed_assistance"]),
                logDetail: "aed_available"
            )
        }

        // 8. Encouragement (only when the event explicitly requests it)
        if event?.metadata["encourage_tick"]?.boolValue == true {
            return FeedbackSpec(
                intent: "encourage_rescuer",
                priority: .normal,
                reasonCodes: ["encourage_tick"],
                throttleKey: "encourage.s7",
                minIntervalMs: 20000,
                tts: ("你做得很好，跟着节拍继续。", .calmSoft),
                ui: ("保持节拍", "你做得很好", ["鼓励", "跟着节拍"]),
                visualOverlay: .object(["mode": "rescuer_assistance"]),
                logDetail: "encourage_tick",
                hapticOverride: HapticPayload(enabled: false),
                logEventType: "encouragement"
            )
        }

        return nil
    }

    // MARK: - Hand position sub-switch

    private static func getHandPositionFeedback(_ handPosition: String?) -> FeedbackSpec? {
        guard let hp = handPosition else { return nil }
        switch hp {
        case "left", "left_offset", "too_left":
            return FeedbackSpec(
                intent: "correct_hand_position",
                priority: .high,
                reasonCodes: ["hand_position_left_offset"],
                throttleKey: "correction.hand_position",
                minIntervalMs: 8000,
                tts: ("往右一点，胸口中央。", .calmFirm),
                ui: ("位置偏左", "往右一点，胸口中央", ["位置偏左", "往右一点"]),
                visualOverlay: .object(["mode": "hand_position_feedback",
                                        "highlight_target": "chest_center",
                                        "correction_arrow": "right"]),
                logDetail: "hand_position_left_offset"
            )
        case "right", "right_offset", "too_right":
            return FeedbackSpec(
                intent: "correct_hand_position",
                priority: .high,
                reasonCodes: ["hand_position_right_offset"],
                throttleKey: "correction.hand_position",
                minIntervalMs: 8000,
                tts: ("位置向左一点。", .calmFirm),
                ui: ("位置偏右", "向左调整一点", ["位置偏右", "向左一点"]),
                visualOverlay: .object(["mode": "hand_position_feedback",
                                        "highlight_target": "chest_center",
                                        "correction_arrow": "left"]),
                logDetail: "hand_position_right_offset"
            )
        case "too_high", "upper_offset":
            return FeedbackSpec(
                intent: "correct_hand_position",
                priority: .high,
                reasonCodes: ["hand_position_too_high"],
                throttleKey: "correction.hand_position",
                minIntervalMs: 8000,
                tts: ("手再往下一点。", .calmFirm),
                ui: ("位置偏高", "往下调整一点", ["位置偏高", "往下一点"]),
                visualOverlay: .object(["mode": "hand_position_feedback",
                                        "highlight_target": "chest_center",
                                        "correction_arrow": "down"]),
                logDetail: "hand_position_too_high"
            )
        case "too_low", "lower_offset":
            return FeedbackSpec(
                intent: "correct_hand_position",
                priority: .high,
                reasonCodes: ["hand_position_too_low"],
                throttleKey: "correction.hand_position",
                minIntervalMs: 8000,
                tts: ("手再往上一点。", .calmFirm),
                ui: ("位置偏低", "往上调整一点", ["位置偏低", "往上一点"]),
                visualOverlay: .object(["mode": "hand_position_feedback",
                                        "highlight_target": "chest_center",
                                        "correction_arrow": "up"]),
                logDetail: "hand_position_too_low"
            )
        case "off_center", "wrong_position":
            return FeedbackSpec(
                intent: "correct_hand_position",
                priority: .high,
                reasonCodes: ["hand_position_off_center"],
                throttleKey: "correction.hand_position",
                minIntervalMs: 8000,
                tts: ("双手掌根放回胸口中央。", .calmFirm),
                ui: ("回到胸口中央", "双手掌根按压", ["胸口中央", "继续按压"]),
                visualOverlay: .object(["mode": "hand_position_feedback",
                                        "highlight_target": "chest_center"]),
                logDetail: "hand_position_off_center"
            )
        default:
            return nil
        }
    }

    // MARK: - Metrics

    private struct Metrics {
        let handPosition: String?
        let compressionRate: Double?   // nil when no rate data — JS guards `!== null`
        let hasFreshCompressionRate: Bool
        let interruptionSeconds: Double
        let armBent: Bool
        let fatigueLevel: String?
        let aedStatus: String?
        let aedAvailable: Bool?
    }

    private static func readMetrics(state: SessionState, event: PerceptionEvent?) -> Metrics {
        let quality: JSONValue? = (event != nil && CprEventGuards.isActionableCprQuality(event))
            ? event!.cprQuality : nil

        // Merge rescuerState: event overrides state (JS spread order)
        let evtRescuer = event?.rescuerState
        let stateRescuer = state.rescuerState

        let eventCompRate = firstNumber(
            quality?["compression_rate"]?.doubleValue,
            quality?["compression_rate_bpm"]?.doubleValue,
            quality?["current_rate"]?.doubleValue,
            quality?["rate"]?.doubleValue
        )

        let comprRate: Double? = eventCompRate ?? state.cprState.currentRate
        let hasFreshRate = eventCompRate != nil
            && eventCompRate != 0
            && quality?["compressions_started"]?.boolValue != false

        let interruptSec = firstNumber(
            quality?["interruption_seconds"]?.doubleValue,
            quality?["last_interruption_seconds"]?.doubleValue,
            state.cprState.lastInterruptionSeconds
        ) ?? 0.0

        let handPos = firstString(
            quality?["hand_position"]?.stringValue,
            state.cprState.handPosition.value?.stringValue
        )

        let armBentVal = quality?["arm_straight"]?.boolValue == false
            || quality?["arms_straight"]?.boolValue == false
            || quality?["arm_bent"]?.boolValue == true
            || quality?["elbow_bent"]?.boolValue == true
            || quality?["arm_posture"]?.stringValue == "bent"
            || state.cprState.armStraight.value?.boolValue == false

        let fatigue = firstString(
            evtRescuer?["fatigue_level"]?.stringValue,
            stateRescuer.fatigueLevel.value?.stringValue
        )

        let aedStatus = firstString(
            event?.metadata["aed_status"]?.stringValue,
            event?.deviceState?["aed_status"]?.stringValue,
            evtRescuer?["aed_status"]?.stringValue,
            stateRescuer.aedStatus.value?.stringValue
        )

        let aedAvail: Bool? = event?.metadata["aed_available"]?.boolValue
            ?? event?.deviceState?["aed_available"]?.boolValue
            ?? evtRescuer?["aed_available"]?.boolValue
            ?? stateRescuer.aedAvailable.value?.boolValue

        return Metrics(
            handPosition: handPos,
            compressionRate: comprRate,
            hasFreshCompressionRate: hasFreshRate,
            interruptionSeconds: interruptSec,
            armBent: armBentVal,
            fatigueLevel: fatigue,
            aedStatus: aedStatus,
            aedAvailable: aedAvail
        )
    }

    // MARK: - Action builder

    private static func buildFeedbackAction(
        state: SessionState,
        feedback: FeedbackSpec,
        event: PerceptionEvent?,
        clock: Clock,
        idGenerator: IDGenerator
    ) -> GuidanceAction {
        let interruptPolicy: InterruptPolicy = feedback.priority == .critical
            ? .interruptLowerPriority : .doNotInterruptCritical

        let haptic = feedback.hapticOverride
            ?? HapticPayload(enabled: true, pattern: "metronome", bpm: targetBpm)

        let (ttsText, ttsTone) = feedback.tts
        let (mainText, secondaryText, statusTags) = feedback.ui

        return GuidanceActionFactory.createGuidanceAction(
            GuidanceActionInput(
                sessionID: state.sessionID,
                timestamp: event?.timestamp ?? state.updatedAt,
                stage: .s7CprLoop,
                intent: Intent(feedback.intent),
                priority: feedback.priority,
                source: .ruleFeedback,
                reasonCodes: feedback.reasonCodes,
                ttlMs: 3000,
                throttleKey: feedback.throttleKey,
                minIntervalMs: feedback.minIntervalMs,
                tts: TtsPayload(
                    text: ttsText,
                    tone: ttsTone,
                    speed: .normal,
                    interruptPolicy: interruptPolicy
                ),
                ui: UiPayload(
                    mainText: mainText,
                    secondaryText: secondaryText,
                    statusTags: statusTags,
                    qualityScore: state.cprState.qualityScore
                ),
                haptic: haptic,
                visualOverlay: feedback.visualOverlay,
                toolActions: [],
                logEvent: LogEventInput(
                    type: feedback.logEventType ?? "correction",
                    detail: feedback.logDetail
                )
            ),
            clock: clock,
            idGenerator: idGenerator
        )
    }

    // MARK: - Helpers

    private struct FeedbackSpec {
        let intent: String
        let priority: Priority
        let reasonCodes: [String]
        let throttleKey: String
        let minIntervalMs: Int
        let tts: (String, TtsTone)
        let ui: (String, String, [String])
        let visualOverlay: JSONValue?
        let logDetail: String
        let hapticOverride: HapticPayload?
        let logEventType: String?

        init(intent: String, priority: Priority, reasonCodes: [String],
             throttleKey: String, minIntervalMs: Int,
             tts: (String, TtsTone), ui: (String, String, [String]),
             visualOverlay: JSONValue?, logDetail: String,
             hapticOverride: HapticPayload? = nil, logEventType: String? = nil) {
            self.intent = intent
            self.priority = priority
            self.reasonCodes = reasonCodes
            self.throttleKey = throttleKey
            self.minIntervalMs = minIntervalMs
            self.tts = tts
            self.ui = ui
            self.visualOverlay = visualOverlay
            self.logDetail = logDetail
            self.hapticOverride = hapticOverride
            self.logEventType = logEventType
        }
    }

    private static func firstNumber(_ values: Double?...) -> Double? {
        for v in values { if let v { return v } }
        return nil
    }

    private static func firstString(_ values: String?...) -> String? {
        for v in values { if let v { return v } }
        return nil
    }
}
