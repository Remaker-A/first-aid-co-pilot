import Testing
import FirstAidDomain
@testable import FirstAidLiveCore

@Suite("Live UI state")
struct LiveUiStateTests {

    private func payload(
        mainText: String = "检查呼吸",
        button: JSONValue? = .object(["label": "无正常呼吸", "action": "mark_no_normal_breathing"])
    ) -> JSONValue {
        .object([
            "banner": "warning",
            "main_text": .string(mainText),
            "secondary_text": "偶尔大口喘或不动，都算没有呼吸",
            "status_tags": .array(["看胸口", "没有呼吸"]),
            "quality_score": .null,
            "primary_button": button ?? .null,
        ])
    }

    @Test("A delivered payload replaces the guidance fields")
    func appliesPayload() {
        let state = LiveUiState().applying(uiPayload: payload(), stage: .s3CheckBreathing)
        #expect(state.stage == .s3CheckBreathing)
        #expect(state.mainText == "检查呼吸")
        #expect(state.banner == "warning")
        #expect(state.statusTags == ["看胸口", "没有呼吸"])
        #expect(state.primaryButton == PrimaryButton(label: "无正常呼吸", action: .markNoNormalBreathing))
    }

    @Test("A turn with no action keeps the previous instruction on screen")
    func nilPayloadPreservesText() {
        // A throttled turn must not blank the screen: the last instruction is
        // still the one the rescuer should be following.
        let previous = LiveUiState().applying(uiPayload: payload(), stage: .s3CheckBreathing)
        let next = previous.applying(uiPayload: nil, stage: .s4SuspectedArrest)
        #expect(next.mainText == "检查呼吸")
        #expect(next.primaryButton == previous.primaryButton)
        // The stage still advances -- it is the text that is stale-by-design.
        #expect(next.stage == .s4SuspectedArrest)
    }

    @Test("An action with no button clears the previous one")
    func buttonIsNotSticky() {
        // The opposite of the rule above, and deliberately so: a button that
        // outlives its action would let the rescuer report a fact the engine is
        // no longer asking about.
        let previous = LiveUiState().applying(uiPayload: payload(), stage: .s3CheckBreathing)
        let next = previous.applying(uiPayload: payload(button: nil), stage: .s4SuspectedArrest)
        #expect(next.primaryButton == nil)
    }

    @Test("An unknown button action yields no button rather than a dead control")
    func unknownButtonIsDropped() {
        let unknown = JSONValue.object(["label": "做点什么", "action": "mark_something_new"])
        let state = LiveUiState().applying(
            uiPayload: payload(button: unknown), stage: .s3CheckBreathing
        )
        #expect(state.primaryButton == nil)
    }

    @Test("Transcript, mic, voice phase and report flags survive a guidance turn")
    func nonGuidanceFieldsSurvive() {
        var state = LiveUiState()
        state.partialTranscript = "他没有"
        state.micState = .listening
        state.voiceTurnPhase = .capturing
        state.handoverReportReady = true

        let next = state.applying(uiPayload: payload(), stage: .s3CheckBreathing)
        #expect(next.partialTranscript == "他没有")
        #expect(next.micState == .listening)
        #expect(next.voiceTurnPhase == .capturing)
        #expect(next.handoverReportReady)
    }

    // MARK: - Visual overlay

    /// `UiSink` has always delivered `visual_overlay`; nothing read it until the
    /// coach screen needed it to pick an attention mode.
    @Test("The visual overlay is read off the payload")
    func readsVisualOverlay() {
        var fields = payload().objectValue ?? [:]
        fields["visual_overlay"] = .object([
            "mode": "hand_position_feedback",
            "correction_arrow": "right",
        ])
        let state = LiveUiState().applying(uiPayload: .object(fields), stage: .s7CprLoop)
        #expect(state.visualOverlayMode == "hand_position_feedback")
        #expect(state.correctionArrow == "right")
    }

    /// An action carrying no overlay means "back to the coach layout", so the
    /// previous mode must not stick.
    @Test("An action with no overlay clears the previous one")
    func overlayIsNotStickyAcrossActions() {
        var fields = payload().objectValue ?? [:]
        fields["visual_overlay"] = .object(["mode": "cpr_loop"])
        let previous = LiveUiState().applying(uiPayload: .object(fields), stage: .s7CprLoop)
        #expect(previous.visualOverlayMode == "cpr_loop")

        let next = previous.applying(uiPayload: payload(), stage: .s7CprLoop)
        #expect(next.visualOverlayMode == nil)
        #expect(next.correctionArrow == nil)
    }

    /// The opposite rule, and the reason the early return matters: a throttled
    /// turn must not flicker the layout out of eyes-off and back.
    @Test("A throttled turn keeps the previous overlay")
    func overlaySurvivesAThrottledTurn() {
        var fields = payload().objectValue ?? [:]
        fields["visual_overlay"] = .object(["mode": "cpr_loop"])
        let previous = LiveUiState().applying(uiPayload: .object(fields), stage: .s7CprLoop)

        let next = previous.applying(uiPayload: nil, stage: .s7CprLoop)
        #expect(next.visualOverlayMode == "cpr_loop")
    }

    @Test("Fallback flags are read off the payload")
    func readsFallbackFlags() {
        var fields = payload().objectValue ?? [:]
        fields["fallback"] = .bool(true)
        fields["fallback_reason"] = .string("no_renderable_ui")
        let state = LiveUiState().applying(uiPayload: .object(fields), stage: .s2CheckResponse)
        #expect(state.isFallback)
        #expect(state.fallbackReason == "no_renderable_ui")
    }

    /// A payload predating these keys must not start reporting a fallback.
    @Test("A payload without the new keys is unchanged")
    func legacyPayloadDoesNotRegress() {
        let state = LiveUiState().applying(uiPayload: payload(), stage: .s3CheckBreathing)
        #expect(state.visualOverlayMode == nil)
        #expect(state.correctionArrow == nil)
        #expect(!state.isFallback)
        #expect(state.fallbackReason == nil)
        // And the fields that already worked still do.
        #expect(state.mainText == "检查呼吸")
    }
}
