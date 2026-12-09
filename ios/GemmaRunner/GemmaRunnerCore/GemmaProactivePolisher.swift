import Foundation

/// Optional, lowest-priority prose pass for an already-approved proactive cue.
///
/// This actor has no clinical policy and no fallback template of its own. It
/// accepts only the narrow `ProactivePolishRequest` assembled by the bridge,
/// sends it through the shared priority scheduler as `.polish`, then applies
/// `ProactivePolishGuard`. Every failure intentionally becomes `nil`, allowing
/// the caller to speak the immutable rule template immediately (and never
/// retry or queue a stale cue).
public actor GemmaProactivePolisher {
    private let scheduler: PriorityScheduler
    private let flags: EdgeGemmaFeatureFlags
    private let ownsScheduler: Bool

    /// Convenience initializer for isolated tests or tools. Production should
    /// inject the same scheduler used by NLU so the LiteRT model and queue are
    /// shared rather than duplicated.
    public init(
        runner: InferenceRunner,
        flags: EdgeGemmaFeatureFlags = .DISABLED,
        maxQueueDepth: Int = EdgeGemmaFeatureFlags.defaultMaxQueueDepth
    ) {
        self.scheduler = PriorityScheduler(runner: runner, maxQueueDepth: maxQueueDepth)
        self.flags = flags
        self.ownsScheduler = true
    }

    /// Production initializer for the app's shared NLU / proactive scheduler.
    public init(scheduler: PriorityScheduler, flags: EdgeGemmaFeatureFlags = .DISABLED) {
        self.scheduler = scheduler
        self.flags = flags
        self.ownsScheduler = false
    }

    /// Attempts a single bounded polish pass. It never waits on model warmup,
    /// retries a failure, or accepts unguarded output.
    public func polish(_ request: ProactivePolishRequest) async -> String? {
        guard flags.proactiveActive else { return nil }

        let prompt = SeamPromptBuilder.proactivePrompt(request)
        guard let result = await scheduler.enqueue(
            seam: .polish,
            prompt: prompt,
            timeoutMs: flags.proactiveTimeoutMs
        ), result.ok, !result.text.isEmpty else {
            return nil
        }

        return ProactivePolishGuard.validatedText(result.text, for: request.kind)
    }

    /// Closes only a scheduler created through the test convenience
    /// initializer. The production stack's NLU owner closes the shared
    /// scheduler once, during app teardown.
    public func close() async {
        guard ownsScheduler else { return }
        await scheduler.close()
    }
}
