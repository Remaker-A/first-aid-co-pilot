import Foundation
import FirstAidDomain
import FirstAidLiveCore
import GemmaRunnerCore

public struct OpenQuestionBridgeDiagnostic: Sendable, Equatable {
    public enum ModelStatus: String, Sendable, Equatable {
        case started
        case accepted
        case declined
        case guardRejected = "guard_rejected"
        case invalidated
        case throttled
    }

    public let category: String?
    public let ruleAnswerUsed: Bool
    public let modelStatus: ModelStatus
    public let guardRejection: String?

    public init(
        category: String?,
        ruleAnswerUsed: Bool,
        modelStatus: ModelStatus,
        guardRejection: String? = nil
    ) {
        self.category = category
        self.ruleAnswerUsed = ruleAnswerUsed
        self.modelStatus = modelStatus
        self.guardRejection = guardRejection
    }
}

/// Session-scoped runtime gate for feature C.
///
/// It owns only UI-delivery throttles. It never touches the NLU coordinator,
/// Gemma NLU cache, perception events, reducer, facts, or handover report.
@MainActor
public final class FirstAidOpenQuestionBridge: OpenQuestionAnswering {
    nonisolated public static let defaultDuplicateWindowMs: Int64 = 15_000
    nonisolated public static let defaultMaxCallsPerMinute = 20
    nonisolated public static let windowMs: Int64 = 60_000

    private let resolver: any OpenQuestionResolving
    private let clock: Clock
    private let duplicateWindowMs: Int64
    private let maxCallsPerMinute: Int

    private var inFlightQuestionID: String?
    private var deliveryEpoch: UInt64 = 0
    private var lastStartedByQuestion: [String: Int64] = [:]
    private var callWindow: [Int64] = []

    public var onDiagnostic: (@MainActor (OpenQuestionBridgeDiagnostic) -> Void)?

    public init(
        resolver: any OpenQuestionResolving,
        clock: Clock = SystemClock(),
        maxCallsPerMinute: Int = defaultMaxCallsPerMinute,
        duplicateWindowMs: Int64 = defaultDuplicateWindowMs
    ) {
        self.resolver = resolver
        self.clock = clock
        self.maxCallsPerMinute = max(0, maxCallsPerMinute)
        self.duplicateWindowMs = max(0, duplicateWindowMs)
    }

    @discardableResult
    public func submit(
        _ plan: OpenQuestionPlan,
        completion: @escaping @MainActor (OpenQuestionAnswerResult) -> Void
    ) -> OpenQuestionSubmissionDecision {
        guard plan.modelEligible,
              plan.category != nil,
              !plan.supplementFocus.isEmpty,
              !plan.allowedAnchors.isEmpty else {
            diagnose(plan, .throttled)
            return .skipped(.ineligible)
        }
        guard inFlightQuestionID == nil else {
            diagnose(plan, .throttled)
            return .skipped(.inFlight)
        }

        let nowMs = clock.nowMs()
        let key = Self.normalizeQuestion(plan.question)
        guard !key.isEmpty else {
            diagnose(plan, .throttled)
            return .skipped(.ineligible)
        }
        if duplicateWindowMs > 0,
           let last = lastStartedByQuestion[key],
           nowMs - last <= duplicateWindowMs {
            diagnose(plan, .throttled)
            return .skipped(.duplicate)
        }

        let windowStart = nowMs - Self.windowMs
        callWindow.removeAll { $0 <= windowStart }
        guard callWindow.count < maxCallsPerMinute else {
            diagnose(plan, .throttled)
            return .skipped(.budgetExceeded)
        }

        callWindow.append(nowMs)
        lastStartedByQuestion[key] = nowMs
        inFlightQuestionID = plan.questionID
        let epoch = deliveryEpoch
        diagnose(plan, .started)

        let request = OpenQuestionRequest(
            stage: plan.stage.rawValue,
            question: plan.question,
            ruleAnswer: plan.ruleAnswer,
            supplementFocus: plan.supplementFocus,
            allowedAnchors: plan.allowedAnchors,
            forbiddenTerms: plan.forbiddenTerms,
            isCprLive: plan.isCprLive
        )
        let resolver = self.resolver
        Task { [weak self] in
            let response = await resolver.resolveOpenQuestion(request)
            // Read the production engine's diagnostic before releasing the
            // single-flight slot. Otherwise a newly-started request could
            // replace `latestOpenQuestionDiagnostic` and attach its guard
            // reason to this older answer.
            let engineDiagnostic = await (resolver as? any OpenQuestionDiagnosticProviding)?
                .latestOpenQuestionDiagnostic()
            guard let self else { return }
            self.finish(
                plan: plan,
                response: response,
                engineDiagnostic: engineDiagnostic,
                submittedEpoch: epoch,
                completion: completion
            )
        }
        return .started
    }

    public func invalidate() {
        deliveryEpoch &+= 1
    }

    private func finish(
        plan: OpenQuestionPlan,
        response: OpenQuestionResponse?,
        engineDiagnostic: OpenQuestionEngineDiagnostic?,
        submittedEpoch: UInt64,
        completion: @escaping @MainActor (OpenQuestionAnswerResult) -> Void
    ) {
        if inFlightQuestionID == plan.questionID {
            inFlightQuestionID = nil
        }
        guard submittedEpoch == deliveryEpoch else {
            diagnose(plan, .invalidated)
            return
        }

        if let response {
            diagnose(plan, .accepted)
            completion(OpenQuestionAnswerResult(
                questionID: plan.questionID,
                stage: plan.stage.rawValue,
                supplement: response.text,
                latencyMs: response.latencyMs,
                status: .supplemented
            ))
        } else {
            let rejection = engineDiagnostic?.guardRejection?.rawValue
            diagnose(
                plan,
                rejection == nil ? .declined : .guardRejected,
                guardRejection: rejection
            )
            completion(OpenQuestionAnswerResult(
                questionID: plan.questionID,
                stage: plan.stage.rawValue,
                supplement: nil,
                latencyMs: nil,
                status: .declined
            ))
        }
    }

    private func diagnose(
        _ plan: OpenQuestionPlan,
        _ status: OpenQuestionBridgeDiagnostic.ModelStatus,
        guardRejection: String? = nil
    ) {
        onDiagnostic?(OpenQuestionBridgeDiagnostic(
            category: plan.category?.rawValue,
            ruleAnswerUsed: true,
            modelStatus: status,
            guardRejection: guardRejection
        ))
    }

    static func normalizeQuestion(_ question: String) -> String {
        let ignored = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return question.lowercased().unicodeScalars
            .filter { !ignored.contains($0) }
            .map(String.init)
            .joined()
    }
}
