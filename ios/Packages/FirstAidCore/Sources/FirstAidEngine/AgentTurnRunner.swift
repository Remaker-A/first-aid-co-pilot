import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// Injectable call-brief builder. Lets the conformance test target (which
/// may depend on FirstAidReport) pass in the real `CallBrief.generateCallBrief`
/// without creating a dependency from FirstAidEngine on FirstAidReport.
public typealias CallBriefGenerator = (SessionState) -> JSONValue

/// Result of a single agent turn, mirroring JS `stepAgentTurn` return shape.
public struct AgentTurnResult: Sendable {
    public let state: SessionState
    public let action: NormalizedAction?
    public let source: String?
    public let validation: ValidationResult?
    public let transition: TransitionRecord
    /// The pre-validation action the state machine built, before `ActionValidator`
    /// normalised it.
    ///
    /// Exposed because normalisation is lossy in one specific, user-visible way:
    /// `buildStateAction` attaches the tap affordance as `ui.primary_button`, but
    /// `ActionValidator.normalizeUi` only ever reads `ui.primary_action` (JS
    /// `actionValidator.js:435` does the same, so this is parity, not a port bug).
    /// Nothing maps one to the other, so **every validated action loses its
    /// button** -- S5's 「已拨打120」 and S6's 「开始按压」 included.
    ///
    /// A host that renders buttons has to read them from here. Additive on
    /// purpose: no existing field changes, and the conformance corpus compares
    /// `state`/`action`, so this is invisible to it.
    public let candidate: GuidanceAction?
}

/// Stage-transition record for a single turn (JS `transition` field).
public struct TransitionRecord: Sendable {
    public let currentStage: AgentStage
    public let nextStage: AgentStage
    public let decision: CprStartDecision
}

/// Orchestrates one agent turn: reduce → advance state machine → validate →
/// throttle. Port of `stepAgentTurnRuleOnly` (runPipeline.js) + the
/// `advanceStateMachine` / `buildStateAction` / `applyTransition` chain
/// (stateMachine.js). Gemma supplement (`stepAgentTurnWithGemma`) is out of
/// scope — `reduce_and_act` conformance always runs rule-only.
public enum AgentTurnRunner {

    public static func run(
        state: SessionState?,
        event: PerceptionEvent,
        clock: Clock,
        idGenerator: IDGenerator,
        throttleStore: ThrottleStore,
        knowledge: KnowledgeBase = KnowledgeBaseLoader.shared,
        callBriefGenerator: CallBriefGenerator? = nil
    ) -> AgentTurnResult {
        let reducedState = SessionReducer.reduce(state, event, clock: clock)
        let decision = CprStartRule.decide(reducedState)
        let nextStage = StageTransition.next(state: reducedState, event: event, decision: decision)
        let current = reducedState.currentStage
        let record = TransitionRecord(currentStage: current, nextStage: nextStage, decision: decision)

        // advanceStateMachine: try rule feedback first in S7→S7 (no stage change).
        let candidate: GuidanceAction?
        if current == .s7CprLoop && nextStage == .s7CprLoop {
            candidate = RuleFeedbackEngine.createRuleFeedbackAction(
                state: reducedState, event: event, clock: clock, idGenerator: idGenerator
            ) ?? buildStateAction(state: reducedState, current: current, next: nextStage,
                                   decision: decision, event: event, clock: clock,
                                   idGenerator: idGenerator, callBriefGenerator: callBriefGenerator)
        } else {
            candidate = buildStateAction(state: reducedState, current: current, next: nextStage,
                                          decision: decision, event: event, clock: clock,
                                          idGenerator: idGenerator, callBriefGenerator: callBriefGenerator)
        }

        let nextState = applyTransition(reducedState, nextStage: nextStage, clock: clock)

        guard let candidate else {
            return AgentTurnResult(state: nextState, action: nil, source: nil,
                                    validation: nil, transition: record, candidate: nil)
        }

        guard let ac = try? ActionCandidate(from: candidate) else {
            return AgentTurnResult(state: nextState, action: nil, source: nil,
                                    validation: nil, transition: record, candidate: candidate)
        }
        let vs = ValidatorState.make(from: nextState)
        let opts = ValidationOptions(clock: clock, knowledge: knowledge)
        let validation = ActionValidator.validate(candidate: ac, state: vs, options: opts)
        let action = validation.action
        let now = event.timestamp

        if ThrottleChecker.isThrottled(action, state: nextState, now: now, store: throttleStore) {
            return AgentTurnResult(state: nextState, action: nil, source: "throttled",
                                    validation: validation, transition: record, candidate: candidate)
        }

        let delivered = ThrottleChecker.isRepeatTts(action, state: nextState, now: now, store: throttleStore)
            ? action.withBlankTts() : action
        ThrottleChecker.recordCooldown(delivered, state: nextState, now: now, store: throttleStore)
        return AgentTurnResult(state: nextState, action: delivered,
                                source: delivered.source, validation: validation,
                                transition: record, candidate: candidate)
    }

    // MARK: - buildStateAction (port of stateMachine.js:buildStateAction)

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    private static func buildStateAction(
        state: SessionState, current: AgentStage, next: AgentStage,
        decision: CprStartDecision, event: PerceptionEvent?,
        clock: Clock, idGenerator: IDGenerator,
        callBriefGenerator: CallBriefGenerator?
    ) -> GuidanceAction? {
        let rc = CprStartRule.reasonCodes(state)

        if decision == .outOfScope {
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: current, intent: "out_of_scope_adult_cpr", priority: .critical,
                reasonCodes: rc, ttsText: "本版本只支持成人 CPR 指导。请立即呼叫 120。",
                mainText: "请呼叫 120", secondaryText: "当前不属于成人 CPR 指导范围",
                statusTags: ["超出范围", "呼叫120"],
                toolActions: [emergencyCallTool()],
                logType: "out_of_scope", logDetail: "adult_scope_not_confirmed")
        }
        if decision == .recheckOnConflict {
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: current, intent: "recheck_conflicting_facts", priority: .high,
                reasonCodes: rc, throttleKey: "stage.recheck_conflict", minIntervalMs: 3000,
                ttsText: "请再确认，他是否有反应，是否有正常呼吸？",
                mainText: "请复查", secondaryText: "确认反应和正常呼吸",
                statusTags: ["复查", "反应", "呼吸"],
                logType: "recheck_requested", logDetail: "conflicting_facts")
        }

        switch next {
        case .s0Init:
            return nil

        case .s1SceneSafe:
            let isInit = current == .s0Init || event?.eventType == .sessionStarted
            let sceneSafeText = isInit
                ? "开始录制，先确认周围安全；安全后靠近患者。"
                : "先确认周围安全，再靠近患者。"
            let unsafe = state.scope.sceneSafe.resolved == false
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: unsafe ? "warn_scene_unsafe" : "ensure_scene_safe",
                priority: unsafe ? .critical : .normal, reasonCodes: ["session_started"],
                ttsText: unsafe ? "先保证自身安全，请呼叫 120。" : sceneSafeText,
                mainText: unsafe ? "先保证安全" : "确认现场安全",
                secondaryText: unsafe ? "不要进入危险区域" : "安全后靠近患者",
                statusTags: ["现场安全", "靠近患者"],
                primaryButton: .object(["label": "现场安全", "action": "mark_scene_safe"]),
                toolActions: unsafe ? [emergencyCallTool()] : [],
                logType: "scene_safety_check", logDetail: "ask_scene_safe")

        case .s2CheckResponse:
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: "ask_response_check", priority: .normal,
                reasonCodes: ["scene_safe"],
                ttsText: "请大声叫他，并轻拍双肩。",
                mainText: "检查反应", secondaryText: "呼叫并轻拍双肩",
                statusTags: ["呼叫", "拍肩"],
                primaryButton: .object(["label": "没有反应", "action": "mark_unresponsive"]),
                logType: "response_check_started", logDetail: "ask_response_check")

        case .monitorResponse:
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: "monitor_responsive_patient", priority: .normal,
                reasonCodes: ["patient_responsive"],
                ttsText: "他有反应，先不要做胸外按压。请呼叫 120 并持续观察。",
                mainText: "持续观察", secondaryText: "呼叫 120，不做胸外按压",
                statusTags: ["有反应", "观察", "呼叫120"],
                toolActions: [emergencyCallTool()],
                logType: "monitor_response", logDetail: "patient_responsive")

        case .s3CheckBreathing:
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: "ask_breathing_check", priority: .high,
                reasonCodes: ["unresponsive_or_uncertain"],
                ttsText: "看他的胸口。只是偶尔大口喘，或者完全不动，都算没有呼吸。",
                mainText: "检查呼吸", secondaryText: "偶尔大口喘或不动，都算没有呼吸",
                statusTags: ["看胸口", "没有呼吸"],
                primaryButton: .object(["label": "无正常呼吸", "action": "mark_no_normal_breathing"]),
                logType: "breathing_check_started", logDetail: "ask_breathing_check")

        case .monitorBreathing:
            let roscReentry = current == .s7CprLoop
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: roscReentry ? "monitor_after_rosc" : "monitor_breathing_patient",
                priority: .high,
                reasonCodes: roscReentry ? ["signs_of_life", "rosc_reentry"] : ["normal_breathing"],
                ttsText: roscReentry
                    ? "他有动静了，停止按压。把他翻成侧躺的复原姿势，盯着他的呼吸。他再没反应就立刻重新开始按压。"
                    : "他有正常呼吸，先不要做胸外按压。请呼叫 120 并持续观察。",
                mainText: roscReentry ? "停止按压 · 复原卧位" : "持续观察呼吸",
                secondaryText: roscReentry ? "盯住呼吸，再没反应立刻重新按压" : "呼叫 120，不做胸外按压",
                statusTags: roscReentry ? ["有生命迹象", "复原卧位", "随时可重启"] : ["正常呼吸", "观察", "呼叫120"],
                toolActions: roscReentry ? [] : [emergencyCallTool()],
                logType: roscReentry ? "monitor_after_rosc" : "monitor_breathing",
                logDetail: roscReentry ? "signs_of_life_reentry" : "normal_breathing")

        case .s4SuspectedArrest:
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: "state_suspected_arrest_handling", priority: .critical,
                reasonCodes: rc, throttleKey: "stage.suspected_arrest",
                ttsText: "请按疑似心脏骤停处理。现在准备胸外按压。",
                mainText: "疑似心脏骤停", secondaryText: "准备呼叫 120 和胸外按压",
                statusTags: ["无反应", "无正常呼吸", "CPR准备"],
                visualOverlay: .object(["mode": "prepare_cpr_position",
                                        "highlight_target": "chest_center"]),
                logType: "suspected_cardiac_arrest",
                logDetail: "unresponsive_and_no_normal_breathing")

        case .s5CallEmergency:
            let callBrief = callBriefGenerator?(state)
            let briefingScript = callBrief?["script"]?.stringValue
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: "start_emergency_call_and_cpr", priority: .critical,
                reasonCodes: rc, throttleKey: "stage.call_emergency",
                ttsText: "我将为你拨打 120，请保持手机免提。现在准备胸外按压。",
                mainText: "正在呼叫 120", secondaryText: "保持免提，准备胸外按压",
                statusTags: ["呼叫120", "GPS", "录制"],
                primaryButton: .object(["label": "已拨打120", "action": "mark_emergency_called"]),
                visualOverlay: .object(["mode": "prepare_cpr_position",
                                        "highlight_target": "chest_center"]),
                callBrief: callBrief,
                toolActions: [
                    emergencyCallTool(briefingScript: briefingScript),
                    GuidanceActionFactory.createStartRecordingToolAction(),
                    GuidanceActionFactory.createAttachGpsToolAction(),
                ],
                logType: "emergency_call_started", logDetail: "call_120_gps_recording")

        case .s6CprReady:
            let aedArrived = StageTransition.isAedEvent(event)
            let s6TtsText = aedArrived
                ? "AED 已经到了，可以先放在旁边准备；双手叠在他胸口中央，胳膊伸直。准备好就说\u{201C}开始\u{201D}，或点开始按压。"
                : "双手叠在他胸口中央，胳膊伸直。准备好就说\u{201C}开始\u{201D}，或点开始按压。"
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: "guide_cpr_position", priority: .critical,
                reasonCodes: aedArrived
                    ? ["emergency_call_started", "aed_available", "prepare_cpr"]
                    : ["emergency_call_started", "prepare_cpr"],
                ttsText: s6TtsText,
                mainText: aedArrived ? "AED 已到，准备按压" : "双手叠在胸口中央",
                secondaryText: aedArrived
                    ? "先别停在 AED，上手开始 CPR"
                    : "胳膊伸直，准备好就说\u{201C}开始\u{201D}",
                statusTags: aedArrived ? ["AED", "胸口中央", "开始按压"] : ["胸口中央", "胳膊伸直", "开始按压"],
                primaryButton: .object(["label": "开始按压", "action": "mark_cpr_ready"]),
                visualOverlay: .object(["mode": "prepare_cpr_position", "highlight_target": "chest_center"]),
                logType: "cpr_ready_guidance",
                logDetail: aedArrived
                    ? "aed_arrived_prepare_cpr_confirm_to_start"
                    : "hands_chest_center_arms_straight_confirm_to_start")

        case .s7CprLoop:
            let isCprStart = current == .s6CprReady || current == .monitorBreathing || current == .monitorResponse
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next,
                intent: isCprStart ? "start_cpr_loop" : "continue_cpr_loop",
                priority: isCprStart ? .critical : .normal,
                reasonCodes: ["cpr_loop"],
                throttleKey: isCprStart ? "stage.cpr_loop" : "stage.continue_cpr",
                minIntervalMs: isCprStart ? 0 : 8000,
                ttsText: isCprStart ? "现在开始按压，跟着节拍，用力快压。" : "继续保持这个节奏。",
                mainText: isCprStart ? "开始按压" : "持续 CPR",
                secondaryText: "目标 100-120 次/分钟", statusTags: ["快速有力", "跟着节拍"],
                qualityScore: state.cprState.qualityScore,
                haptic: HapticPayload(enabled: true, pattern: "metronome", bpm: 110),
                visualOverlay: .object(["mode": "cpr_loop", "highlight_target": "chest_center"]),
                toolActions: [.object(["type": "start_haptic_metronome", "bpm": 110, "requires_user_confirmation": false])],
                logType: isCprStart ? "cpr_started" : "cpr_continued", logDetail: "cpr_loop")

        case .s8Assistance:
            let aedEvt = StageTransition.isAedEvent(event)
            let fatigueEvt = StageTransition.isFatigued(event)
            let softAlias = isSoftAedAliasEvent(event)
            let s8Intent = aedEvt ? "assist_aed" : fatigueEvt ? "assist_rescuer_fatigue" : "continue_cpr"
            let s8Tts: String
            if aedEvt {
                s8Tts = softAlias
                    ? "如果这是 AED 或自动体外除颤器，打开它，跟着它的语音做；你先继续按压。分析或电击时所有人离开，结束后马上继续按压。"
                    : "AED 到了，让旁人打开它并跟着语音做；你先继续按压。分析或电击时所有人离开，结束后马上继续按压。"
            } else if fatigueEvt {
                s8Tts = "如果旁边有人，请准备换手。"
            } else {
                s8Tts = "继续按压，跟着节拍；AED 分析或电击时所有人离开。"
            }
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: s8Intent, priority: .normal,
                reasonCodes: aedEvt
                    ? [softAlias ? "aed_soft_alias_event" : "aed_event"]
                    : fatigueEvt ? ["rescuer_fatigue"] : ["assistance_continue_cpr"],
                throttleKey: aedEvt ? "assistance.aed" : fatigueEvt ? "assistance.fatigue" : "assistance.continue_cpr",
                minIntervalMs: (aedEvt || fatigueEvt) ? 15000 : 3000,
                ttsText: s8Tts,
                mainText: aedEvt ? (softAlias ? "疑似 AED 到达" : "AED 到达") : fatigueEvt ? "准备换手" : "继续按压",
                secondaryText: aedEvt
                    ? "打开 AED，分析/电击时所有人离开"
                    : fatigueEvt ? "继续胸外按压" : "跟着节拍，不要停",
                statusTags: aedEvt ? ["AED", "继续按压"] : fatigueEvt ? ["换手", "不要中断"] : ["继续按压", "AED"],
                haptic: HapticPayload(enabled: true, pattern: "metronome", bpm: 110),
                visualOverlay: .object(["mode": .string(aedEvt ? "aed_assistance" : fatigueEvt ? "rescuer_assistance" : "cpr_loop")]),
                logType: "assistance",
                logDetail: aedEvt ? "aed_event" : fatigueEvt ? "rescuer_fatigue" : "continue_cpr")

        case .s9Handover:
            if isHandoverReportGenerated(event) {
                return stateAction(state, clock: clock, idGenerator: idGenerator,
                    stage: next, intent: "explain_handover", priority: .normal,
                    reasonCodes: ["handover_report_generated"],
                    throttleKey: "stage.handover_ready", minIntervalMs: 0,
                    ttsText: "交接报告已生成，视频记录已本地保存。",
                    mainText: "报告已生成", secondaryText: "视频记录已本地保存，分享前需要你确认",
                    statusTags: ["报告已生成", "本地保存"],
                    logType: "report_displayed",
                    logDetail: "handover_report_and_local_video_ready")
            }
            // S9 is terminal and its entry action is one-shot. Inputs can still
            // finish arriving while the app tears down speech/camera/device work;
            // once already in S9 they must not announce arrival or generate the
            // report again. The report-ready event above is the only post-entry
            // action S9 accepts.
            if current == .s9Handover { return nil }

            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: "generate_handover_report", priority: .critical,
                reasonCodes: ["handover_requested"], throttleKey: "stage.handover",
                ttsText: "急救员到达，把位置让给他们，后面听他们的。我在生成交接报告。",
                mainText: "交给急救员", secondaryText: "让位并听从急救员，生成交接报告",
                statusTags: ["交接报告", "听急救员"],
                toolActions: [
                    .object(["type": "stop_haptic_metronome", "requires_user_confirmation": false]),
                    .object(["type": "generate_handover_report", "requires_user_confirmation": false]),
                ],
                logType: "handover_requested", logDetail: "generate_handover_report")

        default:
            return stateAction(state, clock: clock, idGenerator: idGenerator,
                stage: next, intent: "noop", priority: .low,
                reasonCodes: ["no_transition"],
                ttsText: "", ttsTone: .calmSoft,
                mainText: "", secondaryText: "", statusTags: [],
                logType: "noop", logDetail: "no_transition")
        }
    }

    // MARK: - applyTransition (port of stateMachine.js:applyTransition)

    private static func applyTransition(
        _ state: SessionState, nextStage: AgentStage, clock: Clock
    ) -> SessionState {
        var next = state
        next.previousStage = state.currentStage
        next.currentStage = nextStage
        next.updatedAt = clock.nowISO8601()
        let arrestStages: Set<AgentStage> = [.s4SuspectedArrest, .s5CallEmergency, .s6CprReady, .s7CprLoop, .s8Assistance]
        if arrestStages.contains(nextStage) {
            next.confirmedFacts.suspectedCardiacArrest = true
        }
        if nextStage == .s9Handover {
            next.toolState.handoverGenerated = true
        }
        return next
    }

    // MARK: - stateAction helper (port of stateMachine.js:action)

    private static func stateAction(
        _ state: SessionState, clock: Clock, idGenerator: IDGenerator,
        stage: AgentStage, intent: String,
        priority: Priority = .normal, reasonCodes: [String] = [],
        throttleKey: String? = nil, minIntervalMs: Int = 0,
        ttsText: String = "", ttsTone: TtsTone = .calmFirm,
        mainText: String = "", secondaryText: String = "", statusTags: [String] = [],
        qualityScore: Double? = nil, primaryButton: JSONValue? = nil,
        haptic: HapticPayload = HapticPayload(),
        visualOverlay: JSONValue? = nil, callBrief: JSONValue? = nil,
        toolActions: [JSONValue] = [],
        logType: String, logDetail: String
    ) -> GuidanceAction {
        GuidanceActionFactory.createGuidanceAction(
            GuidanceActionInput(
                sessionID: state.sessionID, timestamp: state.updatedAt,
                stage: stage, intent: Intent(rawValue: intent) ?? .unknown,
                priority: priority, source: .stateMachine,
                reasonCodes: reasonCodes, ttlMs: 5000,
                throttleKey: throttleKey, minIntervalMs: minIntervalMs,
                tts: TtsPayload(text: ttsText, tone: ttsTone, speed: .normal,
                                interruptPolicy: .doNotInterruptCritical),
                ui: UiPayload(mainText: mainText, secondaryText: secondaryText,
                              statusTags: statusTags, qualityScore: qualityScore,
                              primaryButton: primaryButton),
                haptic: haptic, visualOverlay: visualOverlay, callBrief: callBrief,
                toolActions: toolActions,
                logEvent: LogEventInput(type: logType, detail: logDetail)
            ),
            clock: clock, idGenerator: idGenerator
        )
    }

    // MARK: - Small guards (port of private helpers in stateMachine.js)

    private static func isSoftAedAliasEvent(_ event: PerceptionEvent?) -> Bool {
        guard let event else { return false }
        if event.metadata["aed_soft_alias"]?.boolValue == true { return true }
        if let transcript = event.userInput?.transcript,
           transcript.contains("起搏器") { return true }
        return false
    }

    private static func isHandoverReportGenerated(_ event: PerceptionEvent?) -> Bool {
        guard let event else { return false }
        return event.eventType == .toolResult
            && event.metadata["handover_report_generated"]?.boolValue == true
    }

    /// Port of `stateMachine.js`'s local `emergencyCallTool()` helper — NOT the
    /// same as `GuidanceActionFactory.createEmergencyCallToolAction()`, which
    /// backs a different call site (`actionFactories.js`) and always includes a
    /// `demo_safe` key. The state-machine's own emergency-call tool action omits
    /// `demo_safe` entirely; conformance fixtures pin that omission.
    private static func emergencyCallTool(briefingScript: String? = nil) -> JSONValue {
        var briefing: [String: JSONValue] = [
            "mode": "speaker_tts_best_effort",
            "repeat_interval_seconds": .int(12),
            "visible_script_required": .bool(true),
        ]
        if let briefingScript { briefing["script"] = .string(briefingScript) }
        return .object([
            "type": "emergency_call",
            "target": "120",
            "mode": "demo_configured",
            "demo_modes": .array(["test_auto_call", "accessibility_click_120", "dial_only_fallback"]),
            "cancel_window_seconds": .int(3),
            "requires_user_confirmation": .bool(false),
            "speakerphone": .bool(true),
            "visible_script_required": .bool(true),
            "briefing": .object(briefing),
            "audit": .object([
                "demo_hack": .bool(true),
                "real_emergency_test_requires_manual_approval": .bool(true),
            ]),
        ])
    }
}

// MARK: - ActionCandidate bridge

extension ActionCandidate {
    /// Bridge from `GuidanceAction` (candidate shape) → `ActionCandidate` via
    /// JSON encode/decode. Both types have identical wire shapes; this round-trip
    /// is the simplest bridge that can't silently drift.
    init(from action: GuidanceAction) throws {
        let data = try JSONEncoder().encode(action)
        self = try JSONDecoder().decode(ActionCandidate.self, from: data)
    }
}

// MARK: - NormalizedAction helpers

extension NormalizedAction {
    /// Returns a copy with `tts.text == ""`. Used by the repeat-TTS suppression
    /// path: UI/haptic channels still deliver, only speech is dropped.
    func withBlankTts() -> NormalizedAction {
        NormalizedAction(
            actionId: actionId, sessionId: sessionId, timestamp: timestamp,
            stage: stage, intent: intent, priority: priority, source: source,
            reasonCodes: reasonCodes, ttlMs: ttlMs, throttleKey: throttleKey,
            minIntervalMs: minIntervalMs,
            tts: NormalizedTts(text: "", tone: tts.tone, speed: tts.speed,
                               interruptPolicy: tts.interruptPolicy),
            ui: ui, visualOverlay: visualOverlay, haptic: haptic,
            toolAction: toolAction, toolActions: toolActions,
            logEvent: logEvent, callBrief: callBrief
        )
    }
}

// MARK: - ValidatorState factory

extension ValidatorState {
    /// Builds the minimal `ValidatorState` from a `SessionState`.
    /// `ActionValidator` reads only `sessionId`, `currentStage`, and
    /// `actionControl.activePriority`; `allowedIntents`/`allowedToolTypes`
    /// are left nil so the validator uses the knowledge base for the stage.
    static func make(from state: SessionState) -> ValidatorState {
        ValidatorState(
            sessionId: state.sessionID,
            currentStage: state.currentStage.rawValue,
            allowedIntents: nil,
            allowedToolTypes: nil,
            actionControl: ValidatorState.ActionControl(
                activePriority: state.actionControl.activePriority.rawValue
            )
        )
    }
}
