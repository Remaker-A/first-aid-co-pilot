import Foundation

/// Feature C's independent model seam. The reviewed rule answer has already
/// been published before this actor is called; every failure is therefore a
/// silent `nil` and never delays or replaces first-aid guidance.
public actor OpenQuestionEngine: OpenQuestionResolving, OpenQuestionDiagnosticProviding {
    public typealias DiagnosticSink = @Sendable (OpenQuestionEngineDiagnostic) -> Void

    private let scheduler: PriorityScheduler
    private let flags: EdgeGemmaFeatureFlags
    private let diagnosticSink: DiagnosticSink?
    private var latestDiagnostic: OpenQuestionEngineDiagnostic?

    public init(
        runner: InferenceRunner,
        flags: EdgeGemmaFeatureFlags = .DISABLED,
        maxQueueDepth: Int = EdgeGemmaFeatureFlags.defaultMaxQueueDepth,
        diagnosticSink: DiagnosticSink? = nil
    ) {
        self.scheduler = PriorityScheduler(runner: runner, maxQueueDepth: maxQueueDepth)
        self.flags = flags
        self.diagnosticSink = diagnosticSink
    }

    public init(
        scheduler: PriorityScheduler,
        flags: EdgeGemmaFeatureFlags = .DISABLED,
        diagnosticSink: DiagnosticSink? = nil
    ) {
        self.scheduler = scheduler
        self.flags = flags
        self.diagnosticSink = diagnosticSink
    }

    public func resolveOpenQuestion(_ request: OpenQuestionRequest) async -> OpenQuestionResponse? {
        guard flags.openQuestionActive else {
            diagnose(.disabled)
            return nil
        }

        let question = request.question.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = request.ruleAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        let focus = request.supplementFocus.trimmingCharacters(in: .whitespacesAndNewlines)
        let anchors = request.allowedAnchors.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !request.stage.isEmpty, !question.isEmpty, !answer.isEmpty,
              !focus.isEmpty, !anchors.isEmpty else {
            diagnose(.invalidRequest)
            return nil
        }

        let sanitized = OpenQuestionRequest(
            stage: request.stage,
            question: question,
            ruleAnswer: answer,
            supplementFocus: focus,
            allowedAnchors: anchors,
            forbiddenTerms: request.forbiddenTerms,
            isCprLive: request.isCprLive
        )
        let prompt = SeamPromptBuilder.controlledOpenQuestionPrompt(sanitized)
        guard !PromptTokenGuard.isTooLong(prompt, budget: EngineBudget.livePromptTokenBudget) else {
            diagnose(.promptTooLong)
            return nil
        }

        guard let result = await scheduler.enqueue(
            seam: .answerOpenQuestion,
            prompt: prompt,
            timeoutMs: flags.openQuestionTimeoutMs
        ) else {
            diagnose(.queueDropped)
            return nil
        }
        guard result.ok, !result.text.isEmpty else {
            diagnose(.modelFailed)
            return nil
        }

        let decision = OpenQuestionResponseGuard.validate(rawText: result.text, request: sanitized)
        guard decision.accepted else {
            diagnose(.guardRejected, rejection: decision.rejection)
            return nil
        }

        diagnose(.accepted)
        return OpenQuestionResponse(text: decision.text, latencyMs: result.latencyMs)
    }

    public func close() async {
        await scheduler.close()
    }

    public func latestOpenQuestionDiagnostic() -> OpenQuestionEngineDiagnostic? {
        latestDiagnostic
    }

    private func diagnose(
        _ status: OpenQuestionEngineDiagnostic.Status,
        rejection: OpenQuestionGuardRejection? = nil
    ) {
        let diagnostic = OpenQuestionEngineDiagnostic(status: status, guardRejection: rejection)
        latestDiagnostic = diagnostic
        diagnosticSink?(diagnostic)
    }
}
