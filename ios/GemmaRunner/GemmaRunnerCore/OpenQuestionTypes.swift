import Foundation

/// The independent model contract for feature C. It deliberately carries no
/// intent, fact, action, or state-machine field.
public struct OpenQuestionRequest: Sendable, Equatable {
    public let stage: String
    public let question: String
    public let ruleAnswer: String
    public let supplementFocus: String
    public let allowedAnchors: [String]
    public let forbiddenTerms: [String]
    public let isCprLive: Bool

    public init(
        stage: String,
        question: String,
        ruleAnswer: String,
        supplementFocus: String,
        allowedAnchors: [String],
        forbiddenTerms: [String],
        isCprLive: Bool
    ) {
        self.stage = stage
        self.question = question
        self.ruleAnswer = ruleAnswer
        self.supplementFocus = supplementFocus
        self.allowedAnchors = allowedAnchors
        self.forbiddenTerms = forbiddenTerms
        self.isCprLive = isCprLive
    }
}

public struct OpenQuestionResponse: Sendable, Equatable {
    public let text: String
    public let latencyMs: Int

    public init(text: String, latencyMs: Int) {
        self.text = text
        self.latencyMs = latencyMs
    }
}

/// Separate from `LiveNluResolver` on purpose: an answer can never be promoted
/// into an NLU hint or written back as a clinical observation.
public protocol OpenQuestionResolving: Sendable {
    func resolveOpenQuestion(_ request: OpenQuestionRequest) async -> OpenQuestionResponse?
}

/// Optional structured diagnostics implemented by the production engine.
/// Test fakes and alternative resolvers do not need to implement it.
public protocol OpenQuestionDiagnosticProviding: Sendable {
    func latestOpenQuestionDiagnostic() async -> OpenQuestionEngineDiagnostic?
}

public struct OpenQuestionEngineDiagnostic: Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case disabled
        case invalidRequest
        case promptTooLong
        case queueDropped
        case modelFailed
        case guardRejected
        case accepted
    }

    public let status: Status
    public let guardRejection: OpenQuestionGuardRejection?

    public init(status: Status, guardRejection: OpenQuestionGuardRejection? = nil) {
        self.status = status
        self.guardRejection = guardRejection
    }
}
