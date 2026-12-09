import Foundation

// MARK: - LiveNluRequest

/// Stage-scoped request for on-device NLU intent resolution.
///
/// Ported from `LiveNluCoordinator.kt:8-11`. `transcript` is the raw (trimmed)
/// user utterance; `stage` is the current medical stage so the resolver can
/// constrain itself to that stage's allowed intents.
public struct LiveNluRequest: Sendable, Equatable {
    public let transcript: String
    public let stage: String?

    public init(transcript: String, stage: String?) {
        self.transcript = transcript
        self.stage = stage
    }
}

// MARK: - LiveNluResolution

/// Result of an on-device NLU resolution.
///
/// Ported from `LiveNluCoordinator.kt:19-23`. `intent` is nil/empty when the
/// model could not confidently map the utterance; `needsClarification` mirrors
/// the NLU schema's `needs_clarification` so an ambiguous reading is never
/// promoted into a hard intent hint.
public struct LiveNluResolution: Sendable, Equatable {
    public let intent: String?
    public let confidence: Double
    public let needsClarification: Bool

    public init(intent: String?, confidence: Double = 0.0, needsClarification: Bool = false) {
        self.intent = intent
        self.confidence = confidence
        self.needsClarification = needsClarification
    }
}

public enum NluEngineOutcome: String, Sendable, Equatable {
    case accepted
    case disabled
    case invalidRequest
    case stageDisabled
    case noMatch
    case promptTooLong
    case queueDropped
    case modelFailed
    case guardRejected
}

public struct LiveNluEngineResult: Sendable, Equatable {
    public let resolution: LiveNluResolution?
    public let outcome: NluEngineOutcome
    public let latencyMs: Int?
    public let reason: String?

    public init(
        resolution: LiveNluResolution? = nil,
        outcome: NluEngineOutcome,
        latencyMs: Int? = nil,
        reason: String? = nil
    ) {
        self.resolution = resolution
        self.outcome = outcome
        self.latencyMs = latencyMs
        self.reason = reason
    }
}
