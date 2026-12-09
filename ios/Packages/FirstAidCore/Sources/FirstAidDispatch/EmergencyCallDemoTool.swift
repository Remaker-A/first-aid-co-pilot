import FirstAidDomain

/// The mock 120 (emergency) call detail, ported from
/// `src/dispatch/sinks/emergencyCallDemoTool.js`.
///
/// This never dials a real number. It builds a structured description of what the
/// real Android/iOS integration would do (`android_intent`, TTS briefing, a
/// human-readable script, and an `audit_flags` block), so a reviewer can verify the
/// demo never auto-places a real call without reading device logs.
public enum EmergencyCallDemoTool {
    private static let defaultMode = "dial_only_fallback"
    private static let demoModes: Set<String> = [
        "test_auto_call", "accessibility_click_120", "dial_only_fallback",
    ]

    /// Builds the detail object attached to a `mock_emergency_call`/`emergency_call`
    /// tool delivery. `tool`/`action` are the opaque wire objects (matching
    /// `ActionValidator`'s pattern of reading JSON by key rather than a typed model).
    public static func buildEmergencyCallDemoDetail(
        tool: JSONValue, action: JSONValue, context: DispatchContext
    ) -> JSONValue {
        let config = normalizeConfig(context.emergencyCallDemo)
        var warnings: [String] = []
        let requestedTarget = normalizePhoneTarget(
            tool["target"]?.stringValue ?? config["target"]?.stringValue ?? "120"
        )
        let requestedMode = resolveRequestedMode(config)

        var mode = requestedMode.value
        if !demoModes.contains(mode) {
            warnings.append("emergency_call_demo_unsupported_mode:\(mode):dial_only_fallback")
            mode = defaultMode
        }

        var target = requestedTarget
        var wouldAutoClick = false
        var wouldPlaceCall = false
        var degraded = mode != requestedMode.value

        if mode == "test_auto_call" {
            // No env-var equivalent on iOS (JS falls back to
            // FIRSTAID_EMERGENCY_CALL_TEST_NUMBER); config is the only source here.
            let testNumber = normalizeOptionalPhoneTarget(
                config["testNumber"]?.stringValue ?? config["test_number"]?.stringValue
            )
            if testNumber.isEmpty {
                warnings.append("emergency_call_demo_missing_test_number:dial_only_fallback")
                mode = defaultMode
                degraded = true
            } else if isEmergency120(testNumber) {
                warnings.append("emergency_call_demo_test_number_must_not_be_120:dial_only_fallback")
                mode = defaultMode
                degraded = true
            } else {
                target = testNumber
                wouldPlaceCall = true
                if isEmergency120(requestedTarget) {
                    warnings.append("emergency_call_demo_replaced_120_with_test_number")
                } else if requestedTarget != testNumber {
                    warnings.append("emergency_call_demo_replaced_requested_target_with_test_number")
                }
            }
        }

        if mode == "accessibility_click_120" {
            let accessibilityAuthorized = config["accessibilityAuthorized"]?.boolValue == true
            let allowRealEmergencyTest = config["allowRealEmergencyTest"]?.boolValue == true
            if !accessibilityAuthorized || !allowRealEmergencyTest {
                warnings.append(
                    "emergency_call_demo_accessibility_click_requires_authorization_and_real_test_flag:dial_only_fallback"
                )
                mode = defaultMode
                degraded = true
            } else {
                wouldAutoClick = true
            }
        }

        let androidIntent = buildAndroidIntent(mode: mode, target: target, wouldAutoClick: wouldAutoClick)
        let accessibilityAuthorizedFlag = config["accessibilityAuthorized"]?.boolValue == true
        let allowRealEmergencyTestFlag = config["allowRealEmergencyTest"]?.boolValue == true

        return .object([
            "mode": .string(mode),
            "requested_mode": .string(requestedMode.value),
            "mode_source": .string(requestedMode.source),
            "target": .string(target),
            "requested_target": .string(requestedTarget),
            "android_intent": androidIntent,
            "speakerphone": .object([
                "requested": true,
                "demo_only": true,
                "android_hint": "Enable speakerphone after the call screen is active or the call is connected.",
            ]),
            "tts_briefing": buildTtsBriefing(action: action, mode: mode, target: target),
            "visible_script": buildVisibleScript(
                mode: mode, target: target, wouldAutoClick: wouldAutoClick, wouldPlaceCall: wouldPlaceCall
            ),
            "audit_flags": .object([
                "critical_tool": true,
                "demo_only": true,
                "no_real_dial_from_node": true,
                "critical_not_blocked": true,
                "degraded_to_fallback": .bool(degraded),
                "would_place_call": .bool(wouldPlaceCall),
                "would_auto_click": .bool(wouldAutoClick),
                "accessibility_authorized": .bool(accessibilityAuthorizedFlag),
                "allow_real_emergency_test": .bool(allowRealEmergencyTestFlag),
                "uses_test_number": .bool(mode == "test_auto_call"),
            ]),
            "warnings": .array(warnings.map(JSONValue.string)),
        ])
    }

    // MARK: - Mode resolution

    private static func resolveRequestedMode(_ config: JSONValue) -> (value: String, source: String) {
        if let contextMode = firstNonEmpty(
            config["mode"]?.stringValue, config["demoMode"]?.stringValue, config["demo_mode"]?.stringValue
        ) {
            return (contextMode, "context.emergencyCallDemo")
        }
        // JS also checks env.FIRSTAID_EMERGENCY_CALL_DEMO_MODE; there is no iOS
        // equivalent ambient config channel, and genConformance clears that env var
        // for determinism anyway, so this branch is always "default" here.
        return (defaultMode, "default")
    }

    private static func buildAndroidIntent(mode: String, target: String, wouldAutoClick: Bool) -> JSONValue {
        let uri = "tel:\(target)"
        switch mode {
        case "test_auto_call":
            return .object([
                "action": "Intent.ACTION_CALL",
                "uri": .string(uri),
                "action_call": "Android integration would place a call to the configured demo test number after CALL_PHONE permission checks.",
            ])
        case "accessibility_click_120":
            return .object([
                "action": "Intent.ACTION_DIAL",
                "uri": .string(uri),
                "action_dial": "Android integration would open the dialer on 120, then an authorized AccessibilityService would click the call control.",
                "accessibility_click": .object([
                    "would_auto_click": .bool(wouldAutoClick),
                    "target_button": "call",
                ]),
            ])
        default:
            return .object([
                "action": "Intent.ACTION_DIAL",
                "uri": .string(uri),
                "action_dial": "Android integration would open the dialer only; the user must press the call button.",
            ])
        }
    }

    private static func buildTtsBriefing(action: JSONValue, mode: String, target: String) -> JSONValue {
        let actionText = normalizeOptionalText(action["tts"]?["text"]?.stringValue)
        let fallbackText = mode == "test_auto_call"
            ? "Demo call mode: calling test number \(target). Keep the phone on speaker."
            : "Opening the dialer for \(target). Put the phone on speaker and continue CPR guidance."
        return .object([
            "source": .string(actionText.isEmpty ? "emergencyCallDemoTool.default" : "action.tts.text"),
            "text": .string(actionText.isEmpty ? fallbackText : actionText),
        ])
    }

    private static func buildVisibleScript(
        mode: String, target: String, wouldAutoClick: Bool, wouldPlaceCall: Bool
    ) -> JSONValue {
        var lines: [String] = []
        switch mode {
        case "test_auto_call":
            lines.append("Demo test call target: \(target)")
            lines.append(
                wouldPlaceCall
                    ? "Android ACTION_CALL path is described for demo testing."
                    : "No call will be placed."
            )
        case "accessibility_click_120":
            lines.append("Open dialer target: \(target)")
            lines.append(
                wouldAutoClick
                    ? "Authorized accessibility test would click the call control."
                    : "Accessibility auto-click is not authorized."
            )
        default:
            lines.append("Open dialer target: \(target)")
            lines.append("User must manually press the call button.")
        }
        lines.append("Keep emergency guidance visible and request speakerphone.")
        return .object(["title": "Emergency call demo", "lines": .array(lines.map(JSONValue.string))])
    }

    // MARK: - Normalisation helpers

    /// `context.emergencyCallDemo` may be a plain string (interpreted as `mode`), an
    /// object, or absent/null. JS:`normalizeConfig`.
    private static func normalizeConfig(_ value: JSONValue?) -> JSONValue {
        guard let value, value != .null else { return .object([:]) }
        if let text = value.stringValue {
            return .object(["mode": .string(normalizeOptionalText(text))])
        }
        if value.objectValue != nil { return value }
        return .object([:])
    }

    private static func normalizePhoneTarget(_ value: String?) -> String {
        let text = normalizeOptionalPhoneTarget(value)
        return text.isEmpty ? "120" : text
    }

    private static func normalizeOptionalPhoneTarget(_ value: String?) -> String {
        let text = normalizeOptionalText(value)
        guard !text.isEmpty else { return "" }
        return text.filter { !$0.isWhitespace }
    }

    private static func normalizeOptionalText(_ value: String?) -> String {
        guard let value else { return "" }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            let text = normalizeOptionalText(value)
            if !text.isEmpty { return text }
        }
        return nil
    }

    private static func isEmergency120(_ value: String) -> Bool {
        normalizeOptionalPhoneTarget(value).filter(\.isNumber) == "120"
    }
}
