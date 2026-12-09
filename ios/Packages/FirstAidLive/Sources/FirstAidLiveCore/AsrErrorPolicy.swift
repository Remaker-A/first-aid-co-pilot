import Foundation

/// What to do when `SFSpeechRecognitionTask` reports an error.
///
/// Split out of the recogniser because the distinction it draws is a safety
/// property, not plumbing: the previous code counted *every* error against a
/// three-strikes budget and stopped the microphone for the rest of the rescue
/// when the budget ran out. Two of the most common errors on a real phone are
/// not failures at all --
///
/// - **No speech detected.** The recogniser gives up on an utterance that never
///   came. A rescuer doing compressions in silence produces one of these every
///   time the endpoint timer expires; three of them killed voice input
///   permanently, with nothing on screen to say so.
/// - **Cancelled.** We cancel the in-flight task ourselves on every rotation,
///   and the cancellation comes back through the same error channel.
///
/// The third case is the one worth recovering from rather than merely
/// tolerating: the on-device model for the locale is missing. That is the
/// default state of a phone whose owner never enabled Chinese dictation, and
/// with `requiresOnDeviceRecognition = true` it produces an error per task and
/// no recognition, ever. Falling back to the server recogniser is worse for
/// privacy and useless without signal, but it is the difference between voice
/// input that degrades and voice input that does not exist.
public enum AsrErrorPolicy {

    public enum Action: Equatable, Sendable {
        /// An expected end-of-task. Rotate, and do not spend the failure budget.
        case rotateQuietly
        /// The on-device model is unusable. Retry the same audio path through
        /// the server recogniser instead of counting this against the budget.
        case fallBackToServer
        /// A real failure. Counts toward the budget that stops the microphone.
        case countAsFailure
    }

    /// Apple's speech stack reports through these two domains. Codes are only
    /// interpreted inside them; anything else (a URL error, say) is a failure by
    /// default, because an unrecognised error is not a safe thing to swallow.
    public static let assistantDomain = "kAFAssistantErrorDomain"
    public static let localSpeechDomain = "kLSRErrorDomain"

    /// Errors that mean "this task is over", not "recognition is broken".
    ///
    /// - `1110` — no speech detected. Silence, which is most of a resuscitation.
    /// - `216`, `301`, `1700` — the task was cancelled. We cancel on every
    ///   rotation, so these are self-inflicted by design.
    private static let expectedEndings: Set<Int> = [216, 301, 1110, 1700]

    /// Errors reported when the local recognition assets are missing or the
    /// speech process backing them died. Recoverable only by leaving the device.
    private static let onDeviceAssetFailures: Set<Int> = [1101, 1107]

    public static func action(domain: String, code: Int, isOnDevice: Bool) -> Action {
        guard domain == assistantDomain || domain == localSpeechDomain else {
            return .countAsFailure
        }
        if expectedEndings.contains(code) { return .rotateQuietly }
        // Only worth trying when there is somewhere else to go. The same code
        // arriving from a server task means the speech process itself is
        // unhealthy, and retrying it forever would hide that.
        if isOnDevice, onDeviceAssetFailures.contains(code) { return .fallBackToServer }
        return .countAsFailure
    }

    public static func action(for error: NSError, isOnDevice: Bool) -> Action {
        action(domain: error.domain, code: error.code, isOnDevice: isOnDevice)
    }

    /// A one-line description for the run log.
    ///
    /// Every error gets logged now, including the quiet ones. Before this the
    /// recogniser logged only successful finals, so a phone that produced
    /// nothing but errors produced an empty log as well -- indistinguishable, on
    /// a device with no console attached, from a microphone that was never
    /// receiving audio.
    public static func describe(domain: String, code: Int, message: String) -> String {
        "ASR error: \(domain) \(code) — \(message)"
    }
}
