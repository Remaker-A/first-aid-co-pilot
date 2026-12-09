import Foundation
import FirstAidDomain

/// Decides which final ASR results are allowed to become `PerceptionEvent`s.
///
/// Port of `LiveAsrFinalGate` in `android/.../live/LiveAsrFinalGate.kt`. Two
/// failure modes it exists to prevent, both observed on Android:
///
/// 1. **The coach hearing itself.** Speech guidance plays through the speaker
///    while the microphone is open. "他没有正常呼吸" spoken *by the app* comes
///    back as a recognition result and reduces as if the rescuer had said it.
/// 2. **Recogniser repeats.** `SFSpeechRecognizer` can emit the same final text
///    twice within a second or two (a result finalised, then re-finalised after
///    an endpoint correction). Reducing it twice writes the fact twice, which is
///    harmless for facts but not for `handoverTimeline` or throttle cooldowns.
///
/// The one deliberate hole in rule 1 is `criticalBypass`: at S2, a confident
/// "他没有反应" is let through even mid-playback. Blocking it would make the
/// rescuer wait for the coach to finish a sentence before the single most
/// time-critical fact in the protocol could be recorded.
public struct AsrFinalGate: Sendable {

    /// Kotlin `DEFAULT_DUPLICATE_WINDOW_MS`.
    public static let defaultDuplicateWindowMs: Int64 = 4_000

    /// Kotlin `CRITICAL_ASR_FINAL_CONFIDENCE`. Compared against the *ASR's*
    /// confidence, not the router's.
    public static let criticalConfidence: Double = 0.8

    private let duplicateWindowMs: Int64
    private var lastAcceptedText = ""
    private var lastAcceptedAtMs: Int64?

    public init(duplicateWindowMs: Int64 = AsrFinalGate.defaultDuplicateWindowMs) {
        self.duplicateWindowMs = duplicateWindowMs
    }

    /// Whether this final result may be reduced. Mutating: an accepted result
    /// becomes the incumbent for the duplicate window.
    public mutating func shouldAccept(
        text: String,
        micState: MicState,
        stage: AgentStage,
        nowMs: Int64,
        intent: Intent? = nil,
        confidence: Double? = nil
    ) -> Bool {
        let normalized = Self.normalize(text)
        if normalized.isEmpty { return false }

        let playbackBlocking = micState == .speaking
        if playbackBlocking,
           !Self.criticalBypass(stage: stage, intent: intent, confidence: confidence) {
            return false
        }

        // `nowMs >= lastAcceptedAtMs` guards a clock that jumped backwards: a
        // negative elapsed time would otherwise satisfy `<= window` and suppress
        // a legitimate result.
        if let lastAt = lastAcceptedAtMs,
           normalized == lastAcceptedText,
           nowMs >= lastAt,
           nowMs - lastAt <= duplicateWindowMs {
            return false
        }

        lastAcceptedText = normalized
        lastAcceptedAtMs = nowMs
        return true
    }

    public mutating func reset() {
        lastAcceptedText = ""
        lastAcceptedAtMs = nil
    }

    /// Kotlin `shouldBypassPlaybackForCriticalAsrFinal`. Exactly one
    /// stage/intent pair, at or above 0.8 -- narrow on purpose, because every
    /// bypass is also a chance for the coach to hear itself.
    static func criticalBypass(stage: AgentStage, intent: Intent?, confidence: Double?) -> Bool {
        stage == .s2CheckResponse
            && intent == .patientUnresponsive
            && (confidence ?? 0) >= criticalConfidence
    }

    /// Kotlin `normalizeAsrFinalForGate`: trim, lowercase, drop whitespace and
    /// punctuation/symbols.
    ///
    /// Comparing normalised forms is what makes "他没有反应。" and "他没有反应"
    /// one result rather than two -- the recogniser adds and removes terminal
    /// punctuation between passes.
    static func normalize(_ text: String) -> String {
        String(
            text.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .unicodeScalars
                .filter { scalar in
                    !CharacterSet.whitespacesAndNewlines.contains(scalar)
                        && !CharacterSet.punctuationCharacters.contains(scalar)
                        && !CharacterSet.symbols.contains(scalar)
                }
                .map(Character.init)
        )
    }
}
