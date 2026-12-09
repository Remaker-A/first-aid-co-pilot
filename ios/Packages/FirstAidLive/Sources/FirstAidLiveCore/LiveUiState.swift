import Foundation
import FirstAidDomain

/// What the microphone is doing. Also the input to `AsrFinalGate`'s
/// playback-blocking rule: recognition results arriving while the coach is
/// speaking are usually the coach hearing itself.
public enum MicState: String, Equatable, Sendable {
    case off
    case listening
    /// The coach is speaking. Recognition is paused (M2) but the state is still
    /// published so the UI can show why the mic indicator went quiet.
    case speaking
    case error
}

/// The button the current action offers, if any.
///
/// `action` is typed as `RescuerButton` rather than `String` so an action
/// carrying an unrecognised button name surfaces as "no button" instead of a
/// control that does nothing when tapped.
public struct PrimaryButton: Equatable, Sendable {
    public let label: String
    public let action: RescuerButton

    public init(label: String, action: RescuerButton) {
        self.label = label
        self.action = action
    }
}

/// Everything the coach screen renders, derived from one dispatched action.
///
/// A value type rebuilt per turn rather than a bag of independently-updated
/// `@Published` properties: the fields are only consistent as a set. A stage
/// that has advanced while `mainText` still shows the previous instruction is a
/// screen that lies to someone doing chest compressions.
public struct LiveUiState: Equatable, Sendable {
    public var stage: AgentStage
    public var mainText: String
    public var secondaryText: String
    public var statusTags: [String]
    /// `alert` | `warning` | `info` | `muted`, resolved by `UiSink` from priority.
    public var banner: String
    public var qualityScore: Double?
    public var primaryButton: PrimaryButton?
    /// The live (non-final) ASR hypothesis. Display only -- never reduced.
    public var partialTranscript: String
    public var micState: MicState
    /// Fine-grained half-duplex turn state for the VoiceDock. Unlike
    /// `micState`, this is presentation-only and never gates clinical input.
    public var voiceTurnPhase: VoiceTurnPhase
    /// True once the S9 report exists, so the UI can offer to show it.
    public var handoverReportReady: Bool

    /// Beats per minute the haptic channel last reported, or nil when stopped.
    ///
    /// Surfaced because "the metronome isn't working" was reported twice before it
    /// turned out to be running fine both times. A beat the rescuer can *see* makes
    /// that unfalsifiable claim falsifiable from across the room, and tells them
    /// whether to trust the rhythm they are feeling.
    public var metronomeBpm: Int?

    /// `visual_overlay.mode` from the dispatched action -- `cpr_loop`,
    /// `hand_position_feedback`, `aed_assistance` and friends.
    ///
    /// `UiSink` has always delivered this; nothing read it until the coach
    /// screen needed it. It is the only input to `CoachPresentation.attentionMode`
    /// besides the stage, which makes it the difference between the 34pt coach
    /// layout and the 62pt eyes-off one.
    public var visualOverlayMode: String?

    /// `visual_overlay.correction_arrow`: `left`, `right`, `up` or `down`.
    ///
    /// Which way the rescuer should move, as decided by `RuleFeedbackEngine`.
    /// Distinct from the arrow the hint glyph derives locally from
    /// `CprLiveMetrics`: this one is the engine's opinion and outranks it.
    public var correctionArrow: String?

    /// The turn produced nothing renderable and `UiSink` substituted its
    /// fallback copy. Surfaced so the log can say so; the rescuer is not told.
    public var isFallback: Bool

    /// Why the fallback fired, when one did.
    public var fallbackReason: String?

    public init(
        stage: AgentStage = .s0Init,
        mainText: String = "",
        secondaryText: String = "",
        statusTags: [String] = [],
        banner: String = "info",
        qualityScore: Double? = nil,
        primaryButton: PrimaryButton? = nil,
        partialTranscript: String = "",
        micState: MicState = .off,
        voiceTurnPhase: VoiceTurnPhase = .off,
        handoverReportReady: Bool = false,
        metronomeBpm: Int? = nil,
        visualOverlayMode: String? = nil,
        correctionArrow: String? = nil,
        isFallback: Bool = false,
        fallbackReason: String? = nil
    ) {
        self.metronomeBpm = metronomeBpm
        self.visualOverlayMode = visualOverlayMode
        self.correctionArrow = correctionArrow
        self.isFallback = isFallback
        self.fallbackReason = fallbackReason
        self.stage = stage
        self.mainText = mainText
        self.secondaryText = secondaryText
        self.statusTags = statusTags
        self.banner = banner
        self.qualityScore = qualityScore
        self.primaryButton = primaryButton
        self.partialTranscript = partialTranscript
        self.micState = micState
        self.voiceTurnPhase = voiceTurnPhase
        self.handoverReportReady = handoverReportReady
    }

    /// Folds one `UiSink` delivery payload into the screen state.
    ///
    /// Only the guidance-derived fields are replaced; `partialTranscript`,
    /// `micState`, `handoverReportReady` and `metronomeBpm` are owned by other
    /// subsystems and survive the turn.
    ///
    /// A turn that produces no action (throttled, or the state machine had
    /// nothing to say) must leave the text alone rather than blank it -- the
    /// previous instruction is still the current one. That is why the caller
    /// passes nil and this returns `self` unchanged, instead of the more obvious
    /// "build a fresh state from the payload".
    public func applying(uiPayload: JSONValue?, stage: AgentStage) -> LiveUiState {
        var next = self
        next.stage = stage
        guard let payload = uiPayload else { return next }

        next.mainText = payload["main_text"]?.stringValue ?? next.mainText
        next.secondaryText = payload["secondary_text"]?.stringValue ?? next.secondaryText
        next.banner = payload["banner"]?.stringValue ?? next.banner
        next.statusTags = payload["status_tags"]?.arrayValue?.compactMap(\.stringValue) ?? []
        next.qualityScore = payload["quality_score"]?.doubleValue
        next.primaryButton = Self.parseButton(payload["primary_button"])

        // The overlay decides the attention mode, so it is replaced on every
        // turn that produced an action -- including one that carries no overlay,
        // where nil is the correct answer and means "back to the coach layout".
        //
        // A throttled turn is different, and that difference is handled by the
        // early return above: it leaves the previous overlay in place, so the
        // layout does not flicker out of eyes-off and back for one silent turn.
        let overlay = payload["visual_overlay"]
        next.visualOverlayMode = overlay?["mode"]?.stringValue
        next.correctionArrow = overlay?["correction_arrow"]?.stringValue
        next.isFallback = payload["fallback"]?.boolValue ?? false
        next.fallbackReason = payload["fallback_reason"]?.stringValue
        return next
    }

    /// An unrecognised `action` string yields nil rather than a button that
    /// cannot be handled. The five known values are pinned by `RescuerButton`;
    /// anything else means the engine grew a button the app has not been taught.
    static func parseButton(_ value: JSONValue?) -> PrimaryButton? {
        guard let value, value != .null,
              let label = value["label"]?.stringValue,
              let raw = value["action"]?.stringValue,
              let action = RescuerButton(rawValue: raw)
        else { return nil }
        return PrimaryButton(label: label, action: action)
    }
}
