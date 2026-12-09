import FirstAidDomain

/// Hand-authored `GuidanceAction` presets for the MVP demo screen.
///
/// The full decision engine (`RuleFeedbackEngine` / session state machine,
/// the `reduce_and_act` conformance kind) is not ported to Swift yet, so there
/// is no way to turn a spoken sentence into a real inferred action today.
/// These presets stand in for that: each is a hand-written action with the
/// same wire shape as the `dispatch_*.json` conformance fixtures in
/// `FirstAidCoreTests` (candidate `GuidanceAction` shape — `ui.primary_button`,
/// `tool_actions`), fed straight into the real, ported `GuidanceDispatcher`.
/// Mirrors Android's own `LiveSessionViewModel.injectDemoPreset()` /
/// `DemoInjectionDrawer`, which also bypass ASR+FSM for demo buttons.
public enum DemoActionCatalog {

    public struct Preset: Identifiable {
        public let id: String
        public let label: String
        public let action: JSONValue

        public init(id: String, label: String, action: JSONValue) {
            self.id = id
            self.label = label
            self.action = action
        }
    }

    public static let all: [Preset] = [
        startCprLoop,
        updateCprLoop,
        stopCprLoop,
        mockEmergencyCall,
        shareVideoUnconfirmed,
        unknownIntentFallback,
    ]

    // MARK: - Presets

    public static let startCprLoop = Preset(
        id: "start_cpr_loop",
        label: "开始按压",
        action: .object([
            "action_id": "demo_start_cpr",
            "intent": "start_cpr_loop",
            "priority": "critical",
            "session_id": "sess_demo",
            "stage": "S7_CPR_LOOP",
            "schema_version": "guidance_action.v0.1",
            "source": "state_machine",
            "haptic": .object([
                "enabled": true,
                "bpm": 110,
                "pattern": "metronome",
            ]),
            "tts": .object([
                "text": "现在开始胸外按压，跟着节拍快速有力地按。",
                "tone": "calm_firm",
                "speed": "normal",
                "interrupt_policy": "interrupt_lower_priority",
            ]),
            "ui": .object([
                "main_text": "开始按压",
                "secondary_text": "目标 100-120 次/分钟",
                "status_tags": .array(["快速有力", "跟着节拍"]),
                "quality_score": 32,
                "primary_button": .null,
            ]),
            "visual_overlay": .object([
                "mode": "prepare_cpr_position",
                "highlight_target": "chest_center",
            ]),
            "tool_actions": .array([
                .object(["type": "start_haptic_metronome", "bpm": 110, "requires_user_confirmation": false]),
            ]),
        ])
    )

    public static let updateCprLoop = Preset(
        id: "update_cpr_loop",
        label: "更新按压节奏",
        action: .object([
            "action_id": "demo_update_cpr",
            "intent": "update_cpr_loop",
            "priority": "high",
            "session_id": "sess_demo",
            "stage": "S7_CPR_LOOP",
            "schema_version": "guidance_action.v0.1",
            "source": "state_machine",
            "haptic": .object([
                "enabled": true,
                "bpm": 118,
                "pattern": "metronome",
            ]),
            "tts": .object([
                "text": "节奏有点慢，再快一点。",
                "tone": "calm_firm",
                "speed": "normal",
                "interrupt_policy": "interrupt_lower_priority",
            ]),
            "ui": .object([
                "main_text": "加快节奏",
                "secondary_text": "目标 100-120 次/分钟",
                "status_tags": .array(["再快一点"]),
                "quality_score": 58,
                "primary_button": .null,
            ]),
            "tool_actions": .array([
                .object(["type": "update_haptic_metronome", "bpm": 118, "requires_user_confirmation": false]),
            ]),
        ])
    )

    public static let stopCprLoop = Preset(
        id: "stop_cpr_loop",
        label: "停止按压",
        action: .object([
            "action_id": "demo_stop_cpr",
            "intent": "pause_cpr_loop",
            "priority": "normal",
            "session_id": "sess_demo",
            "stage": "S7_CPR_LOOP",
            "schema_version": "guidance_action.v0.1",
            "source": "state_machine",
            "tts": .object([
                "text": "好的，先停一下。",
                "tone": "calm_firm",
                "speed": "normal",
                "interrupt_policy": "queue",
            ]),
            "ui": .object([
                "main_text": "已暂停按压",
                "secondary_text": .null,
                "status_tags": .array([]),
                "quality_score": .null,
                "primary_button": .null,
            ]),
            "tool_actions": .array([
                .object(["type": "stop_haptic_metronome", "requires_user_confirmation": false]),
            ]),
        ])
    )

    public static let mockEmergencyCall = Preset(
        id: "mock_emergency_call",
        label: "呼叫120（演示）",
        action: .object([
            "action_id": "demo_call_120",
            "intent": "call_emergency_services",
            "priority": "critical",
            "session_id": "sess_demo",
            "stage": "S5_CALL_EMERGENCY",
            "schema_version": "guidance_action.v0.1",
            "source": "state_machine",
            "tts": .object([
                "text": "我现在帮你呼叫120，请保持冷静。",
                "tone": "calm_firm",
                "speed": "normal",
                "interrupt_policy": "interrupt_lower_priority",
            ]),
            "ui": .object([
                "main_text": "正在呼叫120（演示，不会真实拨号）",
                "secondary_text": "请说清楚地址和情况",
                "status_tags": .array(["紧急呼叫"]),
                "quality_score": .null,
                "primary_button": .null,
            ]),
            "tool_actions": .array([
                .object(["type": "mock_emergency_call", "requires_user_confirmation": false]),
            ]),
        ])
    )

    public static let shareVideoUnconfirmed = Preset(
        id: "share_video_unconfirmed",
        label: "分享视频（未确认）",
        action: .object([
            "action_id": "demo_share_video",
            "intent": "share_session_video",
            "priority": "normal",
            "session_id": "sess_demo",
            "stage": "S9_HANDOVER",
            "schema_version": "guidance_action.v0.1",
            "source": "state_machine",
            "ui": .object([
                "main_text": "是否分享救援视频给急救人员？",
                "secondary_text": .null,
                "status_tags": .array([]),
                "quality_score": .null,
                "primary_button": .null,
            ]),
            "tool_actions": .array([
                .object(["type": "share_video", "requires_user_confirmation": true]),
            ]),
        ])
    )

    public static let unknownIntentFallback = Preset(
        id: "unknown_intent_fallback",
        label: "未知意图兜底",
        action: .object([
            "action_id": "demo_unknown_intent",
            "intent": "totally_unrecognized_intent",
            "priority": "normal",
            "session_id": "sess_demo",
            "stage": "S1_SCENE_SAFE",
            "schema_version": "guidance_action.v0.1",
            "source": "state_machine",
        ])
    )
}
