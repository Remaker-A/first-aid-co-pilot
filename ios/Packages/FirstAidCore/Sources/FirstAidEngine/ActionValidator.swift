import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// Port of `src/engine/actionValidator.js`.
///
/// `validate(candidate:state:options:)` normalises a candidate `GuidanceAction` into the
/// output shape (`NormalizedAction`), collects violations against the Tier-1 hard
/// guards, and returns either the passing action or a blocked replacement plus the
/// rejected original. The violation order is load-bearing: it matches JS:104-132
/// exactly so `reason_codes` and `log_event.detail` compare byte-for-byte against the
/// Node fixtures.
///
/// The six load-bearing deviations from a "clean" port (A-F) are called out inline.
/// See the plan at `~/.claude/plans/wobbly-nibbling-sedgewick.md`.
public enum ActionValidator {
    public static func validate(
        candidate: ActionCandidate,
        state: ValidatorState,
        options: ValidationOptions
    ) -> ValidationResult {
        let action = normalize(candidate: candidate, state: state, options: options)
        var violations: [String] = []

        // Order matches JS:104-132 (deviation F). Do not reorder: `reason_codes` and
        // `log_event.detail` are the violations in this order.
        if containsForbiddenSpeech(action, knowledge: options.knowledge) {
            violations.append("forbidden_speech")
        }

        if isForbiddenIntent(action.intent, knowledge: options.knowledge) {
            violations.append("intent_forbidden:\(action.intent)")
        }

        if !isIntentAllowed(action: action, state: state, options: options) {
            violations.append("intent_not_allowed:\(action.intent.isEmpty ? "" : action.intent)")
        }

        if isLowerPriorityInterruptingCritical(action: action, state: state) {
            violations.append("low_priority_interrupts_critical")
        }

        violations.append(
            contentsOf: validateGemmaAuthorityGuards(
                action: action, candidate: candidate, state: state, knowledge: options.knowledge
            )
        )

        if exceedsTtsCharLimit(action, knowledge: options.knowledge) {
            violations.append("tts_exceeds_max_chars")
        }

        violations.append(
            contentsOf: validateToolActions(action: action, state: state, options: options)
        )

        if violations.isEmpty {
            return ValidationResult(ok: true, action: action, violations: [], rejectedAction: nil)
        }

        let blocked = createBlockedAction(original: action, state: state, violations: violations, options: options)
        return ValidationResult(ok: false, action: blocked, violations: violations, rejectedAction: action)
    }

    // MARK: - normalize (JS:151-182)

    /// Normalises a candidate into the validator's OUTPUT shape (`NormalizedAction`),
    /// supplying defaults for every field. This is `normalizeAction` in JS.
    ///
    /// Public so the handover narrative port (`FirstAidReport`) can rebuild a validated
    /// handover action from a candidate when `validate` failed *only* due to the
    /// realtime-only `tts_exceeds_max_chars` cap that S9 narration intentionally
    /// exempts (JS `report/handoverNarrative.js:155`: `normalizeAction(candidate,
    /// validatorState)`). In that single case the validator's `.action` is a blocked
    /// fallback that must not be surfaced, so the narrative re-normalises the
    /// candidate itself. Visibility only — the body is unchanged.
    public static func normalize(
        candidate: ActionCandidate, state: ValidatorState, options: ValidationOptions
    ) -> NormalizedAction {
        // Keep the raw stage string — do NOT coerce to AgentStage. The smuggled-stage
        // guard (gemmaAttemptsStateDecisionChange) must see a divergent value, and the
        // tool/intent allowlists look up by raw stage key (unknown -> empty).
        let stage = candidate.stage ?? state.currentStage ?? "S0_INIT"
        let timestamp = candidate.timestamp ?? options.now()
        let intent = candidate.intent
            ?? candidate.logEvent?["type"]?.stringValue
            ?? "fallback_template"
        let toolActions = normalizeToolList(candidate.toolActions ?? candidate.toolAction)

        // call_brief: JS spreads it only when truthy (`candidate.call_brief ?`).
        // A decoded .null is falsy in JS -> omit (.absent). A present non-null value
        // is .known.
        let callBrief: Tristate<JSONValue>
        if let cb = candidate.callBrief, cb != .null {
            callBrief = .known(cb)
        } else {
            callBrief = .absent
        }

        return NormalizedAction(
            actionId: candidate.actionId ?? makeActionId(timestamp: timestamp),
            sessionId: candidate.sessionId ?? state.sessionId ?? "sess_unknown",
            timestamp: timestamp,
            stage: stage,
            intent: intent,
            priority: normalizePriority(candidate.priority),
            source: candidate.source ?? "validator",
            reasonCodes: candidate.reasonCodes ?? [],
            ttlMs: candidate.ttlMs ?? 5000,
            throttleKey: candidate.throttleKey ?? intent,
            minIntervalMs: candidate.minIntervalMs ?? 0,
            tts: normalizeTts(candidate.tts),
            ui: normalizeUi(candidate.ui),
            visualOverlay: candidate.visualOverlay ?? .null,
            haptic: candidate.haptic ?? .null,
            toolAction: toolActions.isEmpty ? nil : toolActions,
            toolActions: toolActions,
            logEvent: normalizeLogEvent(candidate.logEvent, intent: intent),
            callBrief: callBrief
        )
    }

    // MARK: - Intent allowlist (JS:184-209)

    static func isIntentAllowed(
        action: NormalizedAction, state: ValidatorState, options: ValidationOptions
    ) -> Bool {
        let stage = action.stage

        // allowed = options.allowedIntents || state.allowedIntents ||
        //           getGemmaAllowedIntents(stage) || []
        //
        // Unknown raw stage must yield [] here, NOT the S0 list: JS
        // getGemmaAllowedIntents returns undefined for an unknown stage key, and
        // `undefined || []` -> []. Coercing to AgentStage first would turn an unknown
        // stage into the S0 allowlist and wrongly admit its intents.
        var allowed: [String]
        if let provided = options.allowedIntents {
            allowed = provided
        } else if let stateAllowed = state.allowedIntents {
            allowed = stateAllowed
        } else if let stageEnum = AgentStage(rawValue: stage) {
            allowed = options.knowledge.gemmaAllowedIntents(stage: stageEnum)
        } else {
            allowed = []
        }

        if action.intent.isEmpty {
            return false
        }

        if allowed.contains(action.intent) {
            return true
        }

        if action.source == "state_machine" || action.source == "rule_feedback" {
            return true
        }

        if action.intent.hasPrefix("correction.") && stage == "S7_CPR_LOOP" {
            return true
        }

        return action.source == "state_machine" && allowed.isEmpty
    }

    // MARK: - Forbidden speech (JS:213-225)

    static func containsForbiddenSpeech(_ action: NormalizedAction, knowledge: KnowledgeBase) -> Bool {
        let text = collectActionText(action)

        for pattern in forbiddenSpeechPatterns {
            if pattern.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil {
                return true
            }
        }

        for phrase in knowledge.forbiddenPhrases where !phrase.isEmpty {
            if text.range(of: phrase) != nil {
                return true
            }
        }
        return false
    }

    static func isForbiddenIntent(_ intent: String, knowledge: KnowledgeBase) -> Bool {
        knowledge.forbiddenIntents.contains(intent)
    }

    // MARK: - Gemma authority guards (JS:231-268)

    static func validateGemmaAuthorityGuards(
        action: NormalizedAction,
        candidate: ActionCandidate,
        state: ValidatorState,
        knowledge: KnowledgeBase
    ) -> [String] {
        guard action.source == GEMMA_SOURCE else { return [] }
        var violations: [String] = []

        let enforceNoStateDecisionChange = ruleBool(
            knowledge.validatorRules["must_not_change_state_machine_decision"], default: true
        )
        if enforceNoStateDecisionChange && gemmaAttemptsStateDecisionChange(candidate: candidate, state: state) {
            violations.append("gemma_cannot_change_stage")
        }

        let enforceNoTools = ruleBool(
            knowledge.validatorRules["must_not_add_tool_actions_from_gemma"], default: true
        )
        if enforceNoTools {
            let tools = normalizeToolList(action.toolActions.isEmpty ? nil : JSONValue.array(action.toolActions))
            for tool in tools {
                let type = getToolType(tool)
                violations.append("gemma_tool_action_forbidden:\(type.isEmpty ? "unknown" : type)")
            }
        }

        return violations
    }

    /// JS:251-268. Reads `candidate` (NOT `action`): normalizeAction drops next_stage
    /// and keeps stage as the raw candidate value, so the guard must inspect the
    /// candidate to catch a smuggled stage before normalization smoothed it.
    static func gemmaAttemptsStateDecisionChange(candidate: ActionCandidate, state: ValidatorState) -> Bool {
        if candidate.nextStage != nil {
            return true
        }
        if let currentStage = state.currentStage,
           let candidateStage = candidate.stage,
           candidateStage != currentStage {
            return true
        }
        return false
    }

    // MARK: - TTS char limit (JS:271-290)

    static func exceedsTtsCharLimit(_ action: NormalizedAction, knowledge: KnowledgeBase) -> Bool {
        guard action.source == GEMMA_SOURCE else { return false }

        let normalLimit = ruleNumber(knowledge.validatorRules["recommended_tts_max_zh_chars"], fallback: 30)
        let criticalLimit = ruleNumber(knowledge.validatorRules["critical_stage_tts_max_zh_chars"], fallback: 60)
        let isCritical = CRITICAL_TTS_STAGES.contains(action.stage)
        let limit = isCritical ? criticalLimit : normalLimit
        guard limit > 0 else { return false }

        return countZhChars(action.tts.text) > limit
    }

    // MARK: - Tool validation (JS:292-322)

    static func validateToolActions(
        action: NormalizedAction, state: ValidatorState, options: ValidationOptions
    ) -> [String] {
        let stage = action.stage
        let allowedTools: [String]
        if let provided = options.allowedToolTypes {
            allowedTools = provided
        } else if let stageDefault = DEFAULT_ALLOWED_TOOL_TYPES_BY_STAGE[stage] {
            allowedTools = stageDefault
        } else {
            allowedTools = []
        }

        let tools = normalizeToolList(action.toolActions.isEmpty ? nil : JSONValue.array(action.toolActions))
        var violations: [String] = []

        for tool in tools {
            let type = getToolType(tool)
            // Deviation D: a typeless tool yields tool_type_missing and skips the
            // remaining checks for this tool, but still round-trips in
            // rejected_action.tool_action (handled by normalize keeping it in the array).
            if type.isEmpty {
                violations.append("tool_type_missing")
                continue
            }

            if !allowedTools.contains(type) {
                violations.append("tool_not_allowed:\(type)")
            }

            if SHARE_TOOL_TYPES.contains(type) && !hasUserConfirmation(tool) {
                violations.append("tool_requires_user_confirmation:\(type)")
            }

            if CONFIRMATION_REQUEST_TOOL_TYPES.contains(type) && tool["requires_user_confirmation"]?.boolValue == false {
                violations.append("tool_confirmation_flag_missing:\(type)")
            }
        }

        return violations
    }

    // MARK: - Blocked action (JS:324-407)

    static func createBlockedAction(
        original: NormalizedAction,
        state: ValidatorState,
        violations: [String],
        options: ValidationOptions
    ) -> NormalizedAction {
        let needsShareConfirmation = violations.contains { $0.hasPrefix("tool_requires_user_confirmation:") }
        let lowPriorityBlocked = violations.contains("low_priority_interrupts_critical")
        let timestamp = options.now()

        let base = baseBlockedAction(
            original: original, state: state, timestamp: timestamp, violations: violations
        )

        if needsShareConfirmation {
            return base.withOverride(
                intent: "request_share_confirmation",
                priority: "normal",
                tts: NormalizedTts(
                    text: "请先确认是否分享报告或视频。",
                    tone: "calm_firm", speed: "normal", interruptPolicy: "queue"
                ),
                ui: blockedUi(
                    mainText: "需要你确认",
                    secondaryText: "确认后才能分享报告或视频"
                )
            )
        }

        if lowPriorityBlocked {
            // Deviation A: fully hardcoded, not derived from the candidate.
            return base.withOverride(
                intent: "defer_to_critical_action",
                priority: "silent",
                tts: NormalizedTts(
                    text: "", tone: "calm_firm", speed: "normal", interruptPolicy: "never"
                ),
                ui: blockedUi(mainText: "", secondaryText: "")
            )
        }

        return base.withOverride(
            intent: "fallback_template",
            priority: "normal",
            tts: NormalizedTts(
                text: "我会继续给你一步一步提示。",
                tone: "calm_firm", speed: "normal", interruptPolicy: "queue"
            ),
            ui: blockedUi(
                mainText: "继续按提示操作",
                secondaryText: "保持冷静，一步一步来"
            )
        )
    }

    /// JS:387-407. `stage` = `originalAction.stage` (the candidate's stage, NOT the
    /// state's) — deviation E, pinned by gemma_cannot_smuggle_a_divergent_stage.
    /// `log_event.detail` joins violations with "," (comma, NO space) — deviation F.
    static func baseBlockedAction(
        original: NormalizedAction,
        state: ValidatorState,
        timestamp: String,
        violations: [String]
    ) -> NormalizedAction {
        NormalizedAction(
            actionId: makeActionId(timestamp: timestamp),
            sessionId: original.sessionId.isEmpty ? (state.sessionId ?? "sess_unknown") : original.sessionId,
            timestamp: timestamp,
            stage: original.stage,
            intent: original.intent,
            priority: original.priority,
            source: "action_validator",
            reasonCodes: ["validator_blocked"] + violations,
            ttlMs: 3000,
            throttleKey: "validator.blocked",
            minIntervalMs: 0,
            tts: NormalizedTts(text: "", tone: "calm_firm", speed: "normal", interruptPolicy: "queue"),
            ui: blockedUi(mainText: "", secondaryText: ""),
            visualOverlay: .null,
            haptic: .null,
            toolAction: nil,
            toolActions: [],
            logEvent: NormalizedLogEvent(
                type: "action_blocked",
                detail: violations.joined(separator: ",")
            ),
            callBrief: .absent
        )
    }

    /// A blocked action's UI has exactly 3 keys — `quality_score` and
    /// `primary_action` are OMITTED (`.absent`), not null. This is the asymmetry a
    /// passing/rejected action does not share (it emits both as null via `.unknown`).
    static func blockedUi(mainText: String, secondaryText: String) -> NormalizedUi {
        NormalizedUi(
            mainText: mainText,
            secondaryText: secondaryText,
            statusTags: [],
            qualityScore: .absent,
            primaryAction: .absent
        )
    }

    // MARK: - Priority interrupt check (JS:409-418)

    static func isLowerPriorityInterruptingCritical(action: NormalizedAction, state: ValidatorState) -> Bool {
        let activePriority = normalizePriority(state.actionControl?.activePriority)
        guard activePriority == "critical" else { return false }

        let rank = PriorityRank.rank(action.priority)
        let interruptPolicy = action.tts.interruptPolicy
        return rank < PriorityRank.critical && interruptPolicy != "never"
    }

    // MARK: - Normalizers (JS:420-451)

    static func normalizeTts(_ tts: JSONValue?) -> NormalizedTts {
        let text = tts?["text"]?.stringValue ?? ""
        let tone = tts?["tone"]?.stringValue ?? "calm_firm"
        let speed = tts?["speed"]?.stringValue ?? "normal"
        let interruptPolicy = tts?["interrupt_policy"]?.stringValue ?? "queue"
        return NormalizedTts(text: text, tone: tone, speed: speed, interruptPolicy: interruptPolicy)
    }

    /// JS:429-437. Passing/rejected UI always carries `quality_score: null` and
    /// `primary_action: null` (5 keys) — both `.unknown` here.
    static func normalizeUi(_ ui: JSONValue?) -> NormalizedUi {
        let mainText = ui?["main_text"]?.stringValue ?? ""
        let secondaryText = ui?["secondary_text"]?.stringValue ?? ""
        let statusTags: [String]
        if let arr = ui?["status_tags"]?.arrayValue {
            statusTags = arr.compactMap(\.stringValue)
        } else {
            statusTags = []
        }
        // `?? null` in JS: absent OR explicit null both become null on the wire for a
        // passing action. Encode that as `.unknown` (emits null).
        let qualityScore: Tristate<JSONValue> = {
            guard let ui, let value = ui["quality_score"] else { return .unknown }
            return value == .null ? .unknown : .known(value)
        }()
        let primaryAction: Tristate<JSONValue> = {
            guard let ui, let value = ui["primary_action"] else { return .unknown }
            return value == .null ? .unknown : .known(value)
        }()
        return NormalizedUi(
            mainText: mainText,
            secondaryText: secondaryText,
            statusTags: statusTags,
            qualityScore: qualityScore,
            primaryAction: primaryAction
        )
    }

    static func normalizeLogEvent(_ logEvent: JSONValue?, intent: String) -> NormalizedLogEvent {
        if let logEvent, logEvent != .null, logEvent.objectValue != nil {
            let type = logEvent["type"]?.stringValue ?? intent
            let detail = logEvent["detail"]?.stringValue ?? intent
            return NormalizedLogEvent(type: type, detail: detail)
        }
        return NormalizedLogEvent(type: intent, detail: intent)
    }

    static func normalizePriority(_ priority: String?) -> String {
        guard let priority else { return "normal" }
        return PriorityRank.table[priority] != nil ? priority : "normal"
    }

    // MARK: - Tool helpers (JS:457-491)

    /// JS:457-463. A single tool object is wrapped in an array; null/undefined -> [].
    static func normalizeToolList(_ toolAction: JSONValue?) -> [JSONValue] {
        guard let toolAction, toolAction != .null else { return [] }
        if let arr = toolAction.arrayValue { return arr }
        return [toolAction]
    }

    /// JS:465-471. Reads type || tool || name || "".
    static func getToolType(_ tool: JSONValue) -> String {
        guard let obj = tool.objectValue else { return "" }
        if let t = obj["type"]?.stringValue { return t }
        if let t = obj["tool"]?.stringValue { return t }
        if let t = obj["name"]?.stringValue { return t }
        return ""
    }

    /// JS:473-480. requires_user_confirmation===true AND one of the confirmation
    /// signals is true.
    static func hasUserConfirmation(_ tool: JSONValue) -> Bool {
        guard tool["requires_user_confirmation"]?.boolValue == true else { return false }
        if tool["user_confirmed"]?.boolValue == true { return true }
        if tool["confirmed_by_user"]?.boolValue == true { return true }
        if tool["confirmation"]?["confirmed"]?.boolValue == true { return true }
        return false
    }

    /// JS:482-491. Joins tts.text, ui.main_text, ui.secondary_text, and status_tags
    /// with newlines. JS filters out non-string items but keeps empty strings, so the
    /// empty-string slots stay in the join (a pattern spanning two non-adjacent fields
    /// would see the separators between them). All Swift parts are already `String`,
    /// so we join verbatim.
    static func collectActionText(_ action: NormalizedAction) -> String {
        var parts: [String] = [action.tts.text, action.ui.mainText, action.ui.secondaryText]
        parts.append(contentsOf: action.ui.statusTags)
        return parts.joined(separator: "\n")
    }

    /// Counts CJK characters (JS ZH_CHAR_PATTERN /[㐀-䶿一-鿿]/gu).
    static func countZhChars(_ text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) {
                count += 1
            }
        }
        return count
    }

    /// JS makeActionId (JS:493-496) builds `act_<time>_<random>`. The random suffix
    /// is volatile (stripped before comparison), and the time suffix derives from the
    /// timestamp which is itself pinned by the frozen clock. We emit a stable
    /// placeholder — deviation C — because the whole `action_id` is stripped by
    /// `stripVolatile` before any fixture comparison, so JS's `Math.random` suffix is
    /// unobservable.
    static func makeActionId(timestamp: String) -> String {
        "act_00000000_000000"
    }
}

// MARK: - NormalizedAction override helper

extension NormalizedAction {
    /// Applies a blocked-action branch's intent/priority/tts/ui to a base blocked
    /// action, leaving the base's other fields (source, reason_codes, ttl_ms, ...)
    /// intact. Mirrors the JS `{ ...baseBlockedAction(...), intent, priority, tts, ui }`
    /// spread.
    func withOverride(
        intent: String,
        priority: String,
        tts: NormalizedTts,
        ui: NormalizedUi
    ) -> NormalizedAction {
        NormalizedAction(
            actionId: actionId,
            sessionId: sessionId,
            timestamp: timestamp,
            stage: stage,
            intent: intent,
            priority: priority,
            source: source,
            reasonCodes: reasonCodes,
            ttlMs: ttlMs,
            throttleKey: throttleKey,
            minIntervalMs: minIntervalMs,
            tts: tts,
            ui: ui,
            visualOverlay: visualOverlay,
            haptic: haptic,
            toolAction: toolAction,
            toolActions: toolActions,
            logEvent: logEvent,
            callBrief: callBrief
        )
    }
}

// MARK: - Constants (JS:8-98)

extension ActionValidator {
    static let GEMMA_SOURCE = "gemma_agent"

    /// JS CRITICAL_TTS_STAGES: S4-S8.
    static let CRITICAL_TTS_STAGES: Set<String> = [
        "S4_SUSPECTED_ARREST",
        "S5_CALL_EMERGENCY",
        "S6_CPR_READY",
        "S7_CPR_LOOP",
        "S8_ASSISTANCE",
    ]

    /// JS DEFAULT_ALLOWED_TOOL_TYPES_BY_STAGE (JS:49-71). Stages not listed here get
    /// an empty allowlist (unknown stage -> [], matching JS `|| []`).
    static let DEFAULT_ALLOWED_TOOL_TYPES_BY_STAGE: [String: [String]] = [
        "S0_INIT": ["check_permissions", "start_recording"],
        "S5_CALL_EMERGENCY": [
            "emergency_call", "mock_emergency_call", "attach_gps", "attach_gps_location",
            "start_recording", "start_local_recording",
        ],
        "S6_CPR_READY": ["start_haptic_metronome"],
        "S7_CPR_LOOP": ["start_haptic_metronome", "update_haptic_metronome", "stop_haptic_metronome"],
        "MONITOR_RESPONSE": ["emergency_call", "mock_emergency_call", "attach_gps", "attach_gps_location"],
        "MONITOR_BREATHING": ["emergency_call", "mock_emergency_call", "attach_gps", "attach_gps_location"],
        "S9_HANDOVER": [
            "stop_haptic_metronome", "generate_handover_report",
            "request_share_report", "request_share_video",
            "share_report", "share_video",
        ],
    ]

    static let SHARE_TOOL_TYPES: Set<String> = [
        "share_report", "share_video", "send_report", "send_video", "delete_video",
    ]

    static let CONFIRMATION_REQUEST_TOOL_TYPES: Set<String> = [
        "request_share_report", "request_share_video",
    ]

    /// JS FORBIDDEN_SPEECH_PATTERNS (JS:86-98): 10 Chinese patterns written as literal
    /// characters (Swift regex is Unicode by default; no \uXXXX escapes needed) plus
    /// one case-insensitive English pattern.
    static let forbiddenSpeechPatterns: [NSRegularExpression] = {
        let literals = [
            "他已经心脏骤停",
            "已经心脏骤停",
            "这是心梗",
            "这是脑卒中",
            "一定能救活",
            "能救他",
            "能救她",
            "不用担心.*没事",
            "自己决定.*按",
            "会死",
        ]
        let english = "\\b(guarantee|will save|diagnosed|diagnosis|heart attack|stroke)\\b"

        var compiled: [NSRegularExpression] = []
        for pattern in literals {
            // swiftlint:disable:next force_try
            compiled.append(try! NSRegularExpression(pattern: pattern, options: []))
        }
        // swiftlint:disable:next force_try
        compiled.append(try! NSRegularExpression(pattern: english, options: [.caseInsensitive]))
        return compiled
    }()
}

// MARK: - Rule value readers (JS ruleNumber / `!== false`)

extension ActionValidator {
    /// JS ruleNumber (JS:44-47): finite && > 0 ? value : fallback.
    static func ruleNumber(_ value: JSONValue?, fallback: Int) -> Int {
        guard let value else { return fallback }
        switch value {
        case .int(let n): return (n > 0) ? n : fallback
        case .double(let n): return (n > 0 && n.isFinite) ? Int(n) : fallback
        default: return fallback
        }
    }

    /// JS `X !== false` (default-true) semantics: absent or any non-false value -> true;
    /// explicit `false` -> false.
    static func ruleBool(_ value: JSONValue?, default defaultValue: Bool) -> Bool {
        guard let value else { return defaultValue }
        if case .bool(let b) = value { return b }
        return defaultValue
    }
}
