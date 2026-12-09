import Foundation

/// Presentation state for one half-duplex voice turn.
///
/// Kept separate from `MicState`: the latter is a clinical self-hearing gate,
/// while this enum explains whether a live microphone is capturing, finalising
/// or waiting for the coach to finish its response.
public enum VoiceTurnPhase: String, Equatable, Sendable {
    case off
    case listening
    case capturing
    case finalizing
    case awaitingResponse
    case speaking
    case cooldown
    case error
}

public enum SpeechRecognitionFinalOrigin: String, Equatable, Sendable {
    case systemFinal = "system_final"
    case terminalPartialRecovery = "terminal_partial_recovery"
}

public struct SpeechRecognitionFinal: Equatable, Sendable {
    public let turnID: UInt64
    public let text: String
    public let confidence: Double?
    public let origin: SpeechRecognitionFinalOrigin

    public init(
        turnID: UInt64,
        text: String,
        confidence: Double?,
        origin: SpeechRecognitionFinalOrigin = .systemFinal
    ) {
        self.turnID = turnID
        self.text = text
        self.confidence = confidence
        self.origin = origin
    }
}

public struct SpeechEndpointConfiguration: Equatable, Sendable {
    public var trailingSilenceMs: Int
    public var minimumCapturedAudioMs: Int
    public var minimumVoicedBurstMs: Int
    public var finalizationTimeoutMs: Int
    public var responseStartGraceMs: Int
    public var responseWatchdogMs: Int
    public var playbackTailMs: Int

    public init(
        trailingSilenceMs: Int = 1_000,
        minimumCapturedAudioMs: Int = 250,
        minimumVoicedBurstMs: Int = 160,
        finalizationTimeoutMs: Int = 1_500,
        responseStartGraceMs: Int = 300,
        responseWatchdogMs: Int = 3_000,
        playbackTailMs: Int = 400
    ) {
        self.trailingSilenceMs = max(0, trailingSilenceMs)
        self.minimumCapturedAudioMs = max(0, minimumCapturedAudioMs)
        self.minimumVoicedBurstMs = max(0, minimumVoicedBurstMs)
        self.finalizationTimeoutMs = max(0, finalizationTimeoutMs)
        self.responseStartGraceMs = max(0, responseStartGraceMs)
        self.responseWatchdogMs = max(0, responseWatchdogMs)
        self.playbackTailMs = max(0, playbackTailMs)
    }

    public static let `default` = SpeechEndpointConfiguration()
}

/// Pure activity policy used by the iOS audio bridge.
///
/// A non-empty partial is the semantic gate: sound alone can never create a
/// turn. RMS only protects a continuing speaker when Speech temporarily stops
/// revising its partial. A voiced burst must be sustained long enough that the
/// app's fourteen-millisecond CPR click cannot keep the turn open.
public struct SpeechEndpointDetector: Equatable, Sendable {
    private let configuration: SpeechEndpointConfiguration
    private var capturedAudioMs = 0
    private var hasPartial = false
    private var lastPartial = ""
    private var lastPartialChangeMs: Int64?
    private var lastActivityMs: Int64?
    private var lastAudioAtMs: Int64?
    private var voicedBurstMs = 0
    private var noiseFloorRms = 0.005
    private var endpointFired = false

    public init(configuration: SpeechEndpointConfiguration = .default) {
        self.configuration = configuration
    }

    public mutating func noteAudio(rms: Double, durationMs: Int, atMs nowMs: Int64) {
        let duration = max(0, durationMs)
        capturedAudioMs += duration

        // A discontinuity means this sample cannot extend the previous voiced
        // burst. Normal 1024-frame buffers arrive roughly 20–25 ms apart.
        if let previous = lastAudioAtMs, nowMs - previous > 100 {
            voicedBurstMs = 0
        }
        lastAudioAtMs = nowMs

        let level = rms.isFinite ? max(0, rms) : 0

        let startThreshold = max(0.012, noiseFloorRms * 2.5)
        let continuationThreshold = max(0.008, noiseFloorRms * 1.6)
        let threshold = voicedBurstMs > 0 ? continuationThreshold : startThreshold
        if level >= threshold {
            voicedBurstMs += duration
            // A real iPhone's AGC can hold a quiet room above the initial
            // absolute floor. Do not learn a brief initial utterance as noise;
            // only bootstrap the EMA after the elevated level has remained
            // stable longer than a plausible click or transient and Speech has
            // still not produced a partial.
            if !hasPartial,
               voicedBurstMs >= max(320, configuration.minimumVoicedBurstMs * 2)
            {
                noiseFloorRms = noiseFloorRms * 0.95 + level * 0.05
            }
            if voicedBurstMs >= configuration.minimumVoicedBurstMs {
                lastActivityMs = nowMs
            }
        } else {
            voicedBurstMs = 0
            if !hasPartial {
                noiseFloorRms = noiseFloorRms * 0.95 + level * 0.05
            }
        }
    }

    public var capturedAudioDurationMs: Int { capturedAudioMs }
    public var estimatedNoiseFloorRms: Double { noiseFloorRms }

    public func lastActivityAgeMs(atMs nowMs: Int64) -> Int? {
        guard let lastActivityMs, nowMs >= lastActivityMs else { return nil }
        return Int(nowMs - lastActivityMs)
    }

    public mutating func notePartial(_ text: String, atMs nowMs: Int64) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        hasPartial = true
        if trimmed != lastPartial {
            lastPartial = trimmed
            lastPartialChangeMs = nowMs
            lastActivityMs = nowMs
        }
    }

    public mutating func shouldFinish(atMs nowMs: Int64, isEligible: Bool) -> Bool {
        guard isEligible, !endpointFired, hasPartial,
              capturedAudioMs >= configuration.minimumCapturedAudioMs,
              let lastActivityMs,
              let lastPartialChangeMs,
              nowMs >= lastActivityMs,
              nowMs >= lastPartialChangeMs
        else { return false }

        let reachedTrailingSilence =
            nowMs - lastActivityMs >= Int64(configuration.trailingSilenceMs)

        // RMS is deliberately only a short protection for speech that continues
        // while Apple's partial text pauses. It is not allowed to hold the turn
        // forever: AGC can leave a real phone's quiet-room floor above the
        // amplitude threshold, especially when the rescuer speaks immediately
        // after listening starts and there was no calibration window. Five
        // minimum voiced bursts, with a one-second floor, preserve genuine
        // continuation while bounding an unchanged partial at two seconds.
        let maximumRmsProtectionMs = max(
            1_000, configuration.minimumVoicedBurstMs * 5
        )
        let reachedPartialInactivityLimit =
            nowMs - lastPartialChangeMs
                >= Int64(configuration.trailingSilenceMs + maximumRmsProtectionMs)

        guard reachedTrailingSilence || reachedPartialInactivityLimit else {
            return false
        }

        endpointFired = true
        return true
    }
}

public enum SpeechRecoverableFailureReason: String, Equatable, Sendable {
    case finalTimedOut
    case recognizerEndedWithoutFinal
}

/// Why an in-flight fragment was deliberately discarded instead of finalised.
///
/// This is diagnostic-only. It never becomes a perception event and therefore
/// cannot modify a clinical fact or advance the protocol.
public enum SpeechTurnCancellationReason: String, Equatable, Sendable {
    case userDisabled
    case appBackgrounded
    case sessionEnded
    case audioInterrupted
    case coachStartedSpeaking
    case uiReplacement
    case unrecoverableError
}

public enum SpeechTurnEffect: Equatable, Sendable {
    case startRecognition(turnID: UInt64)
    case finishRecognition(turnID: UInt64)
    case cancelRecognition(turnID: UInt64?)
    case deliverFinal(SpeechRecognitionFinal)
    case recoverableFailure(turnID: UInt64, reason: SpeechRecoverableFailureReason)
}

/// Deterministic lifecycle for the platform service to execute.
///
/// It makes the crucial distinction reviewable and testable: an endpoint emits
/// `finishRecognition`, while explicit shutdown or playback takeover emits
/// `cancelRecognition`.
public struct SpeechTurnLifecycle: Equatable, Sendable {
    public private(set) var phase: VoiceTurnPhase = .off
    public private(set) var activeTurnID: UInt64?

    private var nextTurnID: UInt64 = 1
    private var responseIsReady = false

    public init() {}

    public mutating func startListening() -> [SpeechTurnEffect] {
        guard phase == .off || phase == .cooldown || phase == .awaitingResponse
                || phase == .error
        else { return [] }
        return startNextRecognition()
    }

    public mutating func notePartial() {
        guard phase == .listening || phase == .capturing else { return }
        phase = .capturing
    }

    public mutating func endpointDetected() -> [SpeechTurnEffect] {
        guard (phase == .listening || phase == .capturing), let activeTurnID else { return [] }
        phase = .finalizing
        return [.finishRecognition(turnID: activeTurnID)]
    }

    public mutating func finalReceived(
        text: String,
        confidence: Double?,
        origin: SpeechRecognitionFinalOrigin = .systemFinal
    ) -> [SpeechTurnEffect] {
        guard (phase == .listening || phase == .capturing || phase == .finalizing),
              let activeTurnID else { return [] }
        phase = .awaitingResponse
        responseIsReady = false
        return [
            .deliverFinal(
                SpeechRecognitionFinal(
                    turnID: activeTurnID,
                    text: text,
                    confidence: confidence,
                    origin: origin
                )
            )
        ]
    }

    public mutating func finalTimedOut() -> [SpeechTurnEffect] {
        guard phase == .finalizing, let activeTurnID else { return [] }
        phase = .awaitingResponse
        responseIsReady = false
        return [.recoverableFailure(turnID: activeTurnID, reason: .finalTimedOut)]
    }

    public mutating func recognitionEndedWithoutFinal() -> [SpeechTurnEffect] {
        guard let activeTurnID else { return [] }
        switch phase {
        case .capturing, .finalizing:
            phase = .awaitingResponse
            responseIsReady = false
            return [
                .recoverableFailure(
                    turnID: activeTurnID, reason: .recognizerEndedWithoutFinal
                )
            ]
        case .listening:
            return startNextRecognition()
        default:
            return []
        }
    }

    public mutating func responseReady(turnID: UInt64) {
        guard phase == .awaitingResponse, activeTurnID == turnID else { return }
        responseIsReady = true
    }

    public mutating func responseStartGraceExpired() -> [SpeechTurnEffect] {
        guard phase == .awaitingResponse, responseIsReady else { return [] }
        return startNextRecognition()
    }

    public mutating func responseWatchdogExpired() -> [SpeechTurnEffect] {
        guard phase == .awaitingResponse else { return [] }
        return startNextRecognition()
    }

    @discardableResult
    public mutating func playbackStarted() -> [SpeechTurnEffect] {
        let effects: [SpeechTurnEffect]
        if phase == .listening || phase == .capturing || phase == .finalizing {
            effects = [.cancelRecognition(turnID: activeTurnID)]
        } else {
            effects = []
        }
        phase = .speaking
        responseIsReady = false
        return effects
    }

    public mutating func playbackEnded() {
        guard phase == .speaking else { return }
        phase = .cooldown
        activeTurnID = nil
    }

    public mutating func cooldownExpired() -> [SpeechTurnEffect] {
        guard phase == .cooldown else { return [] }
        return startNextRecognition()
    }

    public mutating func stop() -> [SpeechTurnEffect] {
        let shouldCancel = phase == .listening || phase == .capturing || phase == .finalizing
        let effects: [SpeechTurnEffect] = shouldCancel
            ? [.cancelRecognition(turnID: activeTurnID)]
            : []
        phase = .off
        activeTurnID = nil
        responseIsReady = false
        return effects
    }

    public mutating func fail() -> [SpeechTurnEffect] {
        let shouldCancel = phase == .listening || phase == .capturing || phase == .finalizing
        let effects: [SpeechTurnEffect] = shouldCancel
            ? [.cancelRecognition(turnID: activeTurnID)]
            : []
        phase = .error
        activeTurnID = nil
        responseIsReady = false
        return effects
    }

    private mutating func startNextRecognition() -> [SpeechTurnEffect] {
        let turnID = nextTurnID
        nextTurnID &+= 1
        activeTurnID = turnID
        responseIsReady = false
        phase = .listening
        return [.startRecognition(turnID: turnID)]
    }
}
