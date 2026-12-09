import Foundation
import FirstAidDomain

public enum OpenQuestionCardPhase: String, Sendable, Equatable {
    case ruleAnswer = "rule_answer"
    case supplementing
    case supplemented
    case degraded
}

/// UI-only projection of an open question. It contains no session state and no
/// conversion to `PerceptionEvent` by design.
public struct OpenQuestionCardState: Identifiable, Sendable, Equatable {
    public var id: String { questionID }
    public let questionID: String
    public let question: String
    public let stage: AgentStage
    public let category: OpenQuestionCategory?
    public let ruleAnswer: String
    public let supplement: String?
    public let phase: OpenQuestionCardPhase
    public let speechExpiresAtMs: Int64
    public let visibleExpiresAtMs: Int64

    public init(plan: OpenQuestionPlan) {
        questionID = plan.questionID
        question = plan.question
        stage = plan.stage
        category = plan.category
        ruleAnswer = plan.ruleAnswer
        supplement = nil
        phase = .ruleAnswer
        speechExpiresAtMs = plan.speechExpiresAtMs
        visibleExpiresAtMs = plan.visibleExpiresAtMs
    }

    private init(
        copying state: OpenQuestionCardState,
        supplement: String?,
        phase: OpenQuestionCardPhase
    ) {
        questionID = state.questionID
        question = state.question
        stage = state.stage
        category = state.category
        ruleAnswer = state.ruleAnswer
        self.supplement = supplement
        self.phase = phase
        speechExpiresAtMs = state.speechExpiresAtMs
        visibleExpiresAtMs = state.visibleExpiresAtMs
    }

    public var displayAnswer: String {
        switch phase {
        case .ruleAnswer:
            return "规则先答：\(ruleAnswer)"
        case .supplementing:
            return "Gemma 本地补充中：\(ruleAnswer)"
        case .supplemented:
            guard let supplement, !supplement.isEmpty else {
                return "Gemma 已补充：\(ruleAnswer)"
            }
            return "Gemma 已补充：\(ruleAnswer) \(supplement)"
        case .degraded:
            return "安全降级：\(ruleAnswer)"
        }
    }

    public func markSupplementing() -> OpenQuestionCardState {
        OpenQuestionCardState(copying: self, supplement: supplement, phase: .supplementing)
    }

    public func markDegraded() -> OpenQuestionCardState {
        OpenQuestionCardState(copying: self, supplement: nil, phase: .degraded)
    }

    /// Returns nil for a result that belongs to another turn/stage or arrived
    /// after the card's visible lifetime.
    public func applying(
        _ result: OpenQuestionAnswerResult,
        currentStage: AgentStage,
        nowMs: Int64
    ) -> OpenQuestionCardState? {
        guard result.questionID == questionID,
              result.stage == stage.rawValue,
              currentStage == stage,
              nowMs <= visibleExpiresAtMs else { return nil }

        switch result.status {
        case .supplemented:
            guard let text = result.supplement, !text.isEmpty else {
                return markDegraded()
            }
            return OpenQuestionCardState(copying: self, supplement: text, phase: .supplemented)
        case .declined:
            return markDegraded()
        }
    }
}

public struct OpenQuestionSpeechTicket: Sendable, Equatable {
    public let questionID: String
    public let stage: AgentStage
    public let expiresAtMs: Int64

    public init(questionID: String, stage: AgentStage, expiresAtMs: Int64) {
        self.questionID = questionID
        self.stage = stage
        self.expiresAtMs = expiresAtMs
    }
}

public enum OpenQuestionSpeechPolicy {
    public static func canStart(
        _ ticket: OpenQuestionSpeechTicket,
        currentQuestionID: String?,
        currentStage: AgentStage,
        nowMs: Int64,
        isSpeaking: Bool,
        emergencyCallPresented: Bool
    ) -> Bool {
        ticket.questionID == currentQuestionID
            && ticket.stage == currentStage
            && nowMs <= ticket.expiresAtMs
            && !isSpeaking
            && !emergencyCallPresented
    }
}
