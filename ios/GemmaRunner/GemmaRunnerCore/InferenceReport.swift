import Foundation

public struct InferenceReport: Sendable, Equatable {
    public let modelLoadStartedAt: Date
    public let modelReadyAt: Date
    public let firstTokenAt: Date
    public let completedAt: Date
    public let output: String

    public init(
        modelLoadStartedAt: Date,
        modelReadyAt: Date,
        firstTokenAt: Date,
        completedAt: Date,
        output: String
    ) {
        self.modelLoadStartedAt = modelLoadStartedAt
        self.modelReadyAt = modelReadyAt
        self.firstTokenAt = firstTokenAt
        self.completedAt = completedAt
        self.output = output
    }

    public var loadMilliseconds: Double {
        modelReadyAt.timeIntervalSince(modelLoadStartedAt) * 1_000
    }

    public var timeToFirstTokenMilliseconds: Double {
        firstTokenAt.timeIntervalSince(modelReadyAt) * 1_000
    }

    public var generationMilliseconds: Double {
        completedAt.timeIntervalSince(modelReadyAt) * 1_000
    }
}
