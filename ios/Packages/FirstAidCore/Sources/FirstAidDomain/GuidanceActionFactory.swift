import Foundation

/// Constructors for the candidate `GuidanceAction` produced by the state machine
/// and rule-feedback engine.
///
/// Port of `src/domain/actionFactories.js`. Where the JS reads the ambient
/// `nowIso()` and `createId()`, this injects `Clock` and `IDGenerator` — the same
/// determinism contract `SessionReducer` already follows — so a conformance replay
/// produces byte-identical timestamps and IDs instead of wall-clock / UUID noise.
///
/// **Two action shapes exist on purpose; do not collapse them.** This file builds
/// the *candidate* shape (`schema_version` present, `ui.primary_button`,
/// `tool_actions` only, rich `log_event` with `schema_version`/`log_event_id`).
/// `ActionValidator` re-normalises that candidate into the *output* shape
/// (no `schema_version`, `ui.primary_action`, both `tool_action` and `tool_actions`,
/// `log_event` reduced to `{type, detail}`) — see `NormalizedAction` in
/// FirstAidEngine. The conformance corpus snapshots the output shape, which is why
/// `GuidanceAction` itself is never what the runner compares.
public enum GuidanceActionFactory {

    /// `session_log_event.v0.1`, matching `LOG_EVENT_SCHEMA_VERSION` in types.js.
    public static let logEventSchemaVersion = "session_log_event.v0.1"

    // MARK: - Log event

    /// Port of `createLogEvent`. Produces the rich log-event object attached to a
    /// candidate action. The validator later reduces it to `{type, detail}`.
    ///
    /// `logEventId` is generated via `idGenerator` (JS `createId("log")`); the
    /// conformance runner strips it as volatile before comparison.
    public static func createLogEvent(
        _ input: LogEventInput,
        clock: Clock,
        idGenerator: IDGenerator
    ) -> JSONValue {
        let timestamp = input.timestamp ?? clock.nowISO8601()
        let source = input.source ?? ActionSource.stateMachine.rawValue
        let reasonCodes = input.reasonCodes ?? []

        var metadata = input.metadata ?? .object([:])
        // cloneJson(metadata ?? {}): a default empty object, and a defensive copy.
        if case .object = metadata {} else { metadata = .object([:]) }

        return .object([
            "schema_version": .string(logEventSchemaVersion),
            "log_event_id": .string(input.logEventId ?? idGenerator.next(prefix: "log")),
            "session_id": input.sessionID.map { .string($0) } ?? .null,
            "timestamp": .string(timestamp),
            "stage": input.stage.map { .string($0.rawValue) } ?? .null,
            "intent": input.intent.map { .string($0.rawValue) } ?? .null,
            "source": .string(source),
            "type": .string(input.type ?? "event"),
            "detail": input.detail.map { .string($0) } ?? .null,
            "reason_codes": .array(reasonCodes.map { .string($0) }),
            "metadata": metadata,
        ])
    }

    // MARK: - Guidance action

    /// Port of `createGuidanceAction`. Fills the deterministic identity fields
    /// (`action_id`, `timestamp`), normalises `tts`/`ui`/`haptic` to their defaults,
    /// and expands a partial `logEvent` into a full one merged with the action's
    /// session/timestamp/stage/intent/source/reasonCodes.
    public static func createGuidanceAction(
        _ input: GuidanceActionInput,
        clock: Clock,
        idGenerator: IDGenerator
    ) -> GuidanceAction {
        let timestamp = input.timestamp ?? clock.nowISO8601()
        let sessionID = input.sessionID
        let stage = input.stage
        let intent = input.intent
        let source = input.source
        let reasonCodes = input.reasonCodes
        let inputToolActions = input.toolActions

        let logEvent: JSONValue?
        if let logInput = input.logEvent {
            // Merge: the action's own session/timestamp/stage/intent/source/reasonCodes
            // fill the log event's gaps, exactly as the JS spreads them in. reasonCodes
            // falls back to the log event's own reasonCodes when the action has none.
            let merged = LogEventInput(
                logEventId: logInput.logEventId,
                sessionID: logInput.sessionID ?? sessionID,
                timestamp: logInput.timestamp ?? timestamp,
                stage: logInput.stage ?? stage,
                intent: logInput.intent ?? intent,
                source: logInput.source ?? source.rawValue,
                type: logInput.type,
                detail: logInput.detail,
                reasonCodes: reasonCodes.isEmpty ? logInput.reasonCodes : reasonCodes,
                metadata: logInput.metadata
            )
            logEvent = createLogEvent(merged, clock: clock, idGenerator: idGenerator)
        } else {
            logEvent = nil
        }

        // cloneJson(toolActions): a defensive copy of each opaque tool object, matching
        // the JS `toolActions.map(cloneJson)`. JSONValue is a value type, so the copy
        // is free here; the call stays to make the parity explicit.
        let toolActions = inputToolActions.map { tool -> JSONValue in
            if case .object(let o) = tool { return .object(o) }
            return tool
        }

        return GuidanceAction(
            actionID: input.actionID ?? idGenerator.next(prefix: "act"),
            sessionID: sessionID,
            timestamp: timestamp,
            stage: stage,
            intent: intent,
            priority: input.priority,
            source: source,
            reasonCodes: reasonCodes,
            ttlMs: input.ttlMs,
            throttleKey: input.throttleKey,
            minIntervalMs: input.minIntervalMs,
            tts: input.tts,
            ui: input.ui,
            haptic: input.haptic,
            visualOverlay: input.visualOverlay,
            callBrief: input.callBrief,
            toolActions: toolActions,
            logEvent: logEvent
        )
    }

    // MARK: - Patch

    /// Port of `createGuidanceActionPatch`. The narrow object Gemma may emit.
    public static func createGuidanceActionPatch(
        intent: Intent = .unknown,
        ttsText: String = "",
        ttsTone: TtsTone = .calmFirm,
        uiMainText: String = "",
        uiSecondaryText: String = "",
        reason: String? = nil
    ) -> GuidanceActionPatch {
        GuidanceActionPatch(
            intent: intent,
            tts: .init(text: ttsText, tone: ttsTone),
            ui: .init(mainText: uiMainText, secondaryText: uiSecondaryText),
            reason: reason
        )
    }

    // MARK: - Tool actions

    /// Port of `createEmergencyCallToolAction`. The S5 emergency-call tool with its
    /// demo-mode wiring, briefing loop, and audit flags.
    public static func createEmergencyCallToolAction(
        target: String = "120",
        mode: String = "demo_configured",
        demoModes: [String] = ["test_auto_call", "accessibility_click_120", "dial_only_fallback"],
        cancelWindowSeconds: Int = 3,
        requiresUserConfirmation: Bool = false,
        speakerphone: Bool = true,
        visibleScriptRequired: Bool = true,
        briefingMode: String = "speaker_tts_best_effort",
        briefingRepeatIntervalSeconds: Int = 12,
        briefingVisibleScriptRequired: Bool = true,
        auditDemoHack: Bool = true,
        auditRealEmergencyTestRequiresManualApproval: Bool = true,
        demoSafe: Bool = false,
        script: String? = nil
    ) -> JSONValue {
        // The emergency-call tool is a heterogeneous object (target/mode/briefing/audit
        // are not the generic ToolAction {type, requires_user_confirmation, payload}
        // shape), so it is built as a JSONValue to preserve the exact wire layout the
        // conformance corpus snapshots and the ToolSink dispatches on.
        var briefing: [String: JSONValue] = [
            "mode": .string(briefingMode),
            "repeat_interval_seconds": .int(briefingRepeatIntervalSeconds),
            "visible_script_required": .bool(briefingVisibleScriptRequired),
        ]
        if let script { briefing["script"] = .string(script) }

        return .object([
            "type": .string("emergency_call"),
            "target": .string(target),
            "mode": .string(mode),
            "demo_modes": .array(demoModes.map { .string($0) }),
            "cancel_window_seconds": .int(cancelWindowSeconds),
            "requires_user_confirmation": .bool(requiresUserConfirmation),
            "speakerphone": .bool(speakerphone),
            "visible_script_required": .bool(visibleScriptRequired),
            "briefing": .object(briefing),
            "audit": .object([
                "demo_hack": .bool(auditDemoHack),
                "real_emergency_test_requires_manual_approval": .bool(auditRealEmergencyTestRequiresManualApproval),
            ]),
            "demo_safe": .bool(demoSafe),
        ])
    }

    /// Port of `createStartRecordingToolAction`.
    public static func createStartRecordingToolAction(
        requiresUserConfirmation: Bool = false
    ) -> JSONValue {
        ToolAction(type: "start_local_recording", requiresUserConfirmation: requiresUserConfirmation).jsonValue
    }

    /// Port of `createAttachGpsToolAction`.
    public static func createAttachGpsToolAction(
        requiresUserConfirmation: Bool = false
    ) -> JSONValue {
        ToolAction(type: "attach_gps_location", requiresUserConfirmation: requiresUserConfirmation).jsonValue
    }

    /// Port of `createMetronomeHaptic`. The CPR metronome declaration.
    public static func createMetronomeHaptic(
        pattern: String = "metronome",
        bpm: Int = 110
    ) -> HapticPayload {
        HapticPayload(enabled: true, pattern: pattern, bpm: bpm)
    }

    /// Port of `createStartEmergencyAndCprAction`. The full S5 critical action:
    /// emergency call + recording + GPS, the prepare-CPR visual overlay, and the
    /// suspected-arrest log event.
    public static func createStartEmergencyAndCprAction(
        _ input: StartEmergencyAndCprInput,
        clock: Clock,
        idGenerator: IDGenerator
    ) -> GuidanceAction {
        createGuidanceAction(
            GuidanceActionInput(
                actionID: input.actionID,
                sessionID: input.sessionID,
                timestamp: input.timestamp,
                stage: input.stage ?? .s5CallEmergency,
                intent: input.intent ?? Intent("start_emergency_call_and_cpr"),
                priority: input.priority ?? .critical,
                source: input.source ?? .stateMachine,
                reasonCodes: input.reasonCodes ?? ["adult_scope", "unresponsive", "no_normal_breathing"],
                ttlMs: input.ttlMs,
                throttleKey: input.throttleKey ?? "stage.start_cpr",
                minIntervalMs: input.minIntervalMs,
                tts: input.tts ?? TtsPayload(
                    text: "Use suspected cardiac arrest handling. Start emergency call and prepare chest compressions.",
                    tone: .calmFirm,
                    speed: .normal,
                    interruptPolicy: .interruptLowerPriority
                ),
                ui: input.ui ?? UiPayload(
                    mainText: "Suspected cardiac arrest",
                    secondaryText: "Calling emergency services and preparing CPR",
                    statusTags: ["unresponsive", "no_normal_breathing", "cpr_ready"],
                    primaryButton: .object([
                        "label": .string("Emergency call done"),
                        "action": .string("mark_emergency_called"),
                    ])
                ),
                haptic: input.haptic ?? HapticPayload(enabled: false),
                visualOverlay: input.visualOverlay ?? .object([
                    "mode": .string("prepare_cpr_position"),
                    "highlight_target": .string("chest_center"),
                ]),
                callBrief: input.callBrief,
                toolActions: input.toolActions ?? [
                    GuidanceActionFactory.createEmergencyCallToolAction(),
                    createStartRecordingToolAction(),
                    createAttachGpsToolAction(),
                ],
                logEvent: input.logEvent ?? LogEventInput(
                    type: "suspected_cardiac_arrest",
                    detail: "unresponsive_and_no_normal_breathing"
                )
            ),
            clock: clock,
            idGenerator: idGenerator
        )
    }
}

// MARK: - Inputs

/// Optional-overrides input for `createLogEvent`, mirroring the JS `input = {}`.
public struct LogEventInput: Sendable {
    public var logEventId: String?
    public var sessionID: String?
    public var timestamp: String?
    public var stage: AgentStage?
    public var intent: Intent?
    public var source: String?
    public var type: String?
    public var detail: String?
    public var reasonCodes: [String]?
    public var metadata: JSONValue?

    public init(
        logEventId: String? = nil,
        sessionID: String? = nil,
        timestamp: String? = nil,
        stage: AgentStage? = nil,
        intent: Intent? = nil,
        source: String? = nil,
        type: String? = nil,
        detail: String? = nil,
        reasonCodes: [String]? = nil,
        metadata: JSONValue? = nil
    ) {
        self.logEventId = logEventId
        self.sessionID = sessionID
        self.timestamp = timestamp
        self.stage = stage
        self.intent = intent
        self.source = source
        self.type = type
        self.detail = detail
        self.reasonCodes = reasonCodes
        self.metadata = metadata
    }
}

/// Optional-overrides input for `createGuidanceAction`, mirroring the JS `input = {}`.
///
/// The defaults match `normalizeTts`/`normalizeUi`/`normalizeHaptic` in
/// actionFactories.js, which in turn match the `GuidanceAction` struct defaults —
/// so an unset `tts`/`ui`/`haptic` lands on the same wire value as the JS.
public struct GuidanceActionInput: Sendable {
    public var actionID: String?
    public var sessionID: String?
    public var timestamp: String?
    public var stage: AgentStage
    public var intent: Intent
    public var priority: Priority
    public var source: ActionSource
    public var reasonCodes: [String]
    public var ttlMs: Int
    public var throttleKey: String?
    public var minIntervalMs: Int
    public var tts: TtsPayload
    public var ui: UiPayload
    public var haptic: HapticPayload
    public var visualOverlay: JSONValue?
    public var callBrief: JSONValue?
    public var toolActions: [JSONValue]
    public var logEvent: LogEventInput?

    public init(
        actionID: String? = nil,
        sessionID: String? = nil,
        timestamp: String? = nil,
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
        logEvent: LogEventInput? = nil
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
}

/// Optional-overrides input for `createStartEmergencyAndCprAction`.
public struct StartEmergencyAndCprInput: Sendable {
    public var actionID: String?
    public var sessionID: String?
    public var timestamp: String?
    public var stage: AgentStage?
    public var intent: Intent?
    public var priority: Priority?
    public var source: ActionSource?
    public var reasonCodes: [String]?
    public var ttlMs: Int
    public var throttleKey: String?
    public var minIntervalMs: Int
    public var tts: TtsPayload?
    public var ui: UiPayload?
    public var haptic: HapticPayload?
    public var visualOverlay: JSONValue?
    public var callBrief: JSONValue?
    public var toolActions: [JSONValue]?
    public var logEvent: LogEventInput?

    public init(
        actionID: String? = nil,
        sessionID: String? = nil,
        timestamp: String? = nil,
        stage: AgentStage? = nil,
        intent: Intent? = nil,
        priority: Priority? = nil,
        source: ActionSource? = nil,
        reasonCodes: [String]? = nil,
        ttlMs: Int = 5000,
        throttleKey: String? = nil,
        minIntervalMs: Int = 0,
        tts: TtsPayload? = nil,
        ui: UiPayload? = nil,
        haptic: HapticPayload? = nil,
        visualOverlay: JSONValue? = nil,
        callBrief: JSONValue? = nil,
        toolActions: [JSONValue]? = nil,
        logEvent: LogEventInput? = nil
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
}
