import FirstAidReport
import GemmaRunnerCore

/// S9 adapter over the same scheduler/runner used by NLU, Q&A and proactive
/// polish. It performs only the local format gate; `HandoverNarrative` remains
/// authoritative for numbers, forbidden speech and ActionValidator checks.
public actor EdgeHandoverNarrativeRuntime: HandoverNarrative.GemmaNarrativeRuntime {
    private let scheduler: PriorityScheduler

    public init(
        runner: InferenceRunner,
        maxQueueDepth: Int = EdgeGemmaFeatureFlags.defaultMaxQueueDepth
    ) {
        scheduler = PriorityScheduler(runner: runner, maxQueueDepth: maxQueueDepth)
    }

    public init(scheduler: PriorityScheduler) {
        self.scheduler = scheduler
    }

    public func generateNarrative(
        frame: HandoverNarrativePrompt.HandoverNarrativeFrame
    ) async throws -> HandoverNarrative.ModelNarrativeResult {
        let prompt = SeamPromptBuilder.handoverNarrativePrompt(
            deterministicReport: frame.sourceText
        )
        guard !PromptTokenGuard.isTooLong(
            prompt,
            budget: EngineBudget.handoverPromptTokenBudget
        ) else {
            return fallback("prompt_too_long")
        }
        guard let inference = await scheduler.enqueue(
            seam: .handoverNarrative,
            prompt: prompt,
            timeoutMs: SeamCatalog.handoverNarrativeTimeoutMs
        ) else {
            return fallback("queue_dropped")
        }
        guard inference.ok else {
            return fallback(inference.error ?? "model_failed")
        }
        let guarded = HandoverNarrativeResponseGuard.validate(inference.text)
        guard guarded.accepted else {
            return fallback("format_guard:\(guarded.reason ?? "rejected")")
        }
        return HandoverNarrative.ModelNarrativeResult(
            ok: true,
            narrative: guarded.text,
            confidence: 0.7
        )
    }

    private func fallback(_ reason: String) -> HandoverNarrative.ModelNarrativeResult {
        HandoverNarrative.ModelNarrativeResult(
            ok: false,
            narrative: "",
            reason: reason,
            fallback: true,
            fallbackReason: reason
        )
    }
}
