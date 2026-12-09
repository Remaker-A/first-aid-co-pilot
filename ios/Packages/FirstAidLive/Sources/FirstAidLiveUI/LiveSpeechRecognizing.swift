#if os(iOS)
import FirstAidLiveCore
import Foundation

/// Platform recognition availability without tying the session orchestrator to
/// `SpeechRecognizerService` itself.
public enum SpeechRecognitionAvailability: Equatable, Sendable {
    case ready
    case denied(String)
    case unavailable(String)
}

/// The narrow half-duplex contract consumed by `LiveSessionViewModel`.
///
/// Keeping AVFoundation and Speech framework objects behind this seam lets the
/// response acknowledgement rules be exercised with a deterministic fake.
@MainActor
public protocol LiveSpeechRecognizing: AnyObject {
    var onPartial: ((String) -> Void)? { get set }
    var onFinal: ((SpeechRecognitionFinal) -> Void)? { get set }
    var onPhaseChange: ((VoiceTurnPhase) -> Void)? { get set }
    var onRecoverableTurnFailure: ((UInt64, SpeechRecoverableFailureReason) -> Void)? { get set }
    var onStateChange: ((MicState) -> Void)? { get set }
    var onDiagnostic: ((String) -> Void)? { get set }
    var onFailure: ((String) -> Void)? { get set }

    var audioFlow: SpeechAudioFlow { get }
    var isMutedForPlayback: Bool { get }
    var isOnDevice: Bool { get }

    func authorize() async -> SpeechRecognitionAvailability
    func start()
    func stop()
    func setCoachSpeaking(_ speaking: Bool)
    func setInteractionSuspended(_ suspended: Bool)
    func markResponseReady(for turnID: UInt64)
    func cancelCurrentTurn(reason: SpeechTurnCancellationReason)
}
#endif
