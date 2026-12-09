import Foundation

public enum OpenQuestionSubmissionSkipReason: String, Sendable, Equatable {
    case ineligible
    case inFlight = "in_flight"
    case duplicate
    case budgetExceeded = "budget_exceeded"
}

public enum OpenQuestionSubmissionDecision: Sendable, Equatable {
    case started
    case skipped(OpenQuestionSubmissionSkipReason)
}

public enum OpenQuestionAnswerStatus: String, Sendable, Equatable {
    case supplemented
    case declined
}

public struct OpenQuestionAnswerResult: Sendable, Equatable {
    public let questionID: String
    public let stage: String
    public let supplement: String?
    public let latencyMs: Int?
    public let status: OpenQuestionAnswerStatus

    public init(
        questionID: String,
        stage: String,
        supplement: String?,
        latencyMs: Int?,
        status: OpenQuestionAnswerStatus
    ) {
        self.questionID = questionID
        self.stage = stage
        self.supplement = supplement
        self.latencyMs = latencyMs
        self.status = status
    }
}

/// App-facing feature-C seam. The completion returns UI-only text and exposes
/// no way to build a perception event or mutate a session.
@MainActor
public protocol OpenQuestionAnswering: AnyObject {
    @discardableResult
    func submit(
        _ plan: OpenQuestionPlan,
        completion: @escaping @MainActor (OpenQuestionAnswerResult) -> Void
    ) -> OpenQuestionSubmissionDecision

    /// Invalidates result delivery without cancelling the shared model worker.
    /// This preserves the one-request-in-flight invariant until the bounded
    /// generation actually settles.
    func invalidate()
}
