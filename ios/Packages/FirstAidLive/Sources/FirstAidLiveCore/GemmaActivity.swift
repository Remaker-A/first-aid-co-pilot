import Foundation
import FirstAidDomain

public enum GemmaIntentDisposition: String, Sendable, Equatable {
    case direct
    case confirm
    case clarify
}

public struct GemmaIntentCandidate: Sendable, Equatable, Identifiable {
    public let id: String
    public let transcript: String
    public let stage: AgentStage
    public let intent: Intent
    public let disposition: GemmaIntentDisposition
    public let confidence: Double
    public let latencyMs: Int?
    public let createdAtMs: Int64
    public let expiresAtMs: Int64

    public init(
        id: String,
        transcript: String,
        stage: AgentStage,
        intent: Intent,
        disposition: GemmaIntentDisposition,
        confidence: Double,
        latencyMs: Int?,
        createdAtMs: Int64,
        expiresAtMs: Int64
    ) {
        self.id = id
        self.transcript = transcript
        self.stage = stage
        self.intent = intent
        self.disposition = disposition
        self.confidence = confidence
        self.latencyMs = latencyMs
        self.createdAtMs = createdAtMs
        self.expiresAtMs = expiresAtMs
    }
}

public struct PendingGemmaConfirmation: Sendable, Equatable, Identifiable {
    public let id: String
    public let candidate: GemmaIntentCandidate
    public let prompt: String
    public let expiresAtMs: Int64

    public init(
        id: String,
        candidate: GemmaIntentCandidate,
        prompt: String,
        expiresAtMs: Int64
    ) {
        self.id = id
        self.candidate = candidate
        self.prompt = prompt
        self.expiresAtMs = expiresAtMs
    }
}

public enum GemmaActivityKind: String, Sendable, Equatable {
    case stageIntent
    case openQuestion
    case proactivePolish
    case handoverNarrative
}

public enum GemmaActivityStatus: String, Sendable, Equatable {
    case started
    case cacheHit
    case accepted
    case confirmationRequired
    case confirmed
    case rejected
    case timedOut
    case queueDropped
    case thermalSkipped
    case fallback
}

/// Small, non-clinical status used by the competition build's top badge.
public enum GemmaRuntimeBadgeState: String, Sendable, Equatable {
    case loading = "加载中"
    case ready = "已就绪"
    case understanding = "理解中"
    case supplementing = "补充中"
    case ruleMode = "规则模式"
}

public struct GemmaActivityEvent: Sendable, Equatable, Identifiable {
    public let id: String
    public let timestampMs: Int64
    public let kind: GemmaActivityKind
    public let stage: AgentStage?
    public let status: GemmaActivityStatus
    public let latencyMs: Int?
    public let label: String?
    public let disposition: GemmaIntentDisposition?
    public let reason: String?

    public init(
        id: String,
        timestampMs: Int64,
        kind: GemmaActivityKind,
        stage: AgentStage?,
        status: GemmaActivityStatus,
        latencyMs: Int?,
        label: String?,
        disposition: GemmaIntentDisposition?,
        reason: String?
    ) {
        self.id = id
        self.timestampMs = timestampMs
        self.kind = kind
        self.stage = stage
        self.status = status
        self.latencyMs = latencyMs
        self.label = label
        self.disposition = disposition
        self.reason = reason
    }
}

public struct GemmaActivityCounts: Sendable, Equatable {
    public private(set) var started = 0
    public private(set) var accepted = 0
    public private(set) var confirmed = 0
    public private(set) var rejected = 0
    public private(set) var fallback = 0

    public init() {}

    public mutating func record(_ status: GemmaActivityStatus) {
        switch status {
        case .started: started += 1
        case .accepted: accepted += 1
        case .confirmed: confirmed += 1
        case .rejected: rejected += 1
        case .fallback, .timedOut, .queueDropped, .thermalSkipped: fallback += 1
        case .cacheHit, .confirmationRequired: break
        }
    }
}
