import Foundation

// MARK: - GemmaNLUEngine

/// The concrete on-device NLU resolver: the iOS port of the Android
/// `EdgeGemmaAgent.resolveIntent` path, wired over `PriorityScheduler` +
/// `InferenceRunner` so it stays LiteRT-LM-free and macOS-testable.
///
/// `GemmaNLUEngine` is the **async augmenter** half of "ack now, Gemma corrects
/// later". It is never on the deterministic hot path. The caller (Phase 4
/// `DispatchViewModel`) always commits a deterministic answer this turn and only
/// uses a resolved intent as a cached hint on a *future* matching turn. So
/// `resolveIntent` returns `nil` for every skip / failure and the caller maps
/// that to a `NluFallbackReason` for observability (Phase 5) but treats it
/// identically to "no correction" clinically.
///
/// ## Gate order — faithful to Android, with one iOS-only insertion
///
/// `resolveIntent` mirrors `EdgeGemmaAgent.kt:256-278` verbatim, with the
/// **gap #1 fix** inserted between prompt-build and enqueue (the design-doc
/// divergence that iOS needs because `InferenceRunner` wraps `FeasibilityEngine`,
/// which lacks the token guard Android's `OnDeviceGemmaDriver.generate` applies
/// internally):
///
/// 1. guard `flags.nluActive` — default-off; an unflagged engine is inert.
/// 2. trim `transcript`; reject empty.
/// 3. `EdgeNluPolicy.forStage(stage)` — v1 only `S3_CHECK_BREATHING`; else nil.
/// 4. `SeamPromptBuilder.nluPrompt(stage:transcript:allowedIntents:)` — the
///    byte-aligned prompt (do not modify).
/// 5. **`PromptTokenGuard.estimateTokenCount > EngineBudget.nluPromptTokenBudget`
///    → return nil** (gap #1). A prompt over the KV-cache budget would overflow
///    the cache and can SIGSEGV the native library instead of failing cleanly.
///    The NLU seam uses its own budget (`nluPromptTokenBudget = 512`), not the
///    shared `livePromptTokenBudget = 256`: the NLU output is a single short
///    label (~8 tokens), so it needs only a small decode reserve (256), not the
///    512 reserved for sentence-length seams. The NLU baseline prompt (empty
///    transcript) is ~286 estimated tokens, which overflows 256 — a latent
///    issue on Android (unobserved because its live NLU uses a tiny
///    regex/TFLite resolver, not the Gemma driver). See
///    `GemmaNLUEngineTests.testNluBaselinePromptExceedsSharedBudgetButFitsNluBudget`.
/// 6. `scheduler.enqueue(seam: .resolveIntent, prompt:, timeoutMs:)` — the
///    single-worker min-heap; returns nil when closed or over depth (skip).
/// 7. guard `result.ok` and non-empty `result.text`.
/// 8. `NluResponseGuard.validate(rawText:allowedIntents:)` — the 5-gate safety
///    check (empty intents → suspected_cardiac_arrest red-line → empty clean →
///    exact/substring match → clarify prefix).
/// 9. guard `decision.accepted`.
/// 10. `LiveNluResolution(intent:confidence:needsClarification:)`.
///
/// ## What this engine deliberately does NOT do
///
/// - It does **not** import LiteRT-LM. The `InferenceRunner` protocol is the
///   seam; the app target supplies the concrete runner (Phase 3.6).
/// - It does **not** advance the medical stage or emit guidance. It only
///   refines an intent label for a transcript the routers missed.
/// - It does **not** apply the `0.75` strong-confidence floor. That is
///   `SessionReducer.userConfidence`'s job, applied when the caller re-injects
///   a cached resolution as a `.gemmaNlu` event with `confidence: nil`
///   (Phase 4.3). The guard here records the `0.7` `NLU_LABEL_CONFIDENCE` as a
///   cache hint — see the plan's counterintuitive-split invariant.
public actor GemmaNLUEngine: LiveNluResolver {

    private let scheduler: PriorityScheduler
    private let flags: EdgeGemmaFeatureFlags
    private let policy: GemmaStageNluPolicy?

    public init(
        runner: InferenceRunner,
        flags: EdgeGemmaFeatureFlags = .DISABLED,
        maxQueueDepth: Int = EdgeGemmaFeatureFlags.defaultMaxQueueDepth,
        policy: GemmaStageNluPolicy? = try? GemmaStageNluPolicy.loadBundled()
    ) {
        self.flags = flags
        self.policy = policy
        self.scheduler = PriorityScheduler(
            runner: runner,
            maxQueueDepth: maxQueueDepth
        )
    }

    /// Construct with an externally-owned scheduler (Phase 4 may share one
    /// scheduler across NLU + open-question + proactive seams; the engine then
    /// only owns the NLU gate order, not the worker lifecycle).
    public init(
        scheduler: PriorityScheduler,
        flags: EdgeGemmaFeatureFlags = .DISABLED,
        policy: GemmaStageNluPolicy? = try? GemmaStageNluPolicy.loadBundled()
    ) {
        self.flags = flags
        self.scheduler = scheduler
        self.policy = policy
    }

    // MARK: LiveNluResolver

    public func resolveIntent(_ request: LiveNluRequest) async -> LiveNluEngineResult {
        // (1) Master + per-feature switch. Default-off, so an unflagged engine
        // is a behavioral no-op — the property that lets Phase 4 wiring land
        // safely behind `--nlu`.
        guard flags.nluActive else { return LiveNluEngineResult(outcome: .disabled) }

        // (2) Trim + reject empty. Mirrors Android's `trim()` guard.
        let transcript = request.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty, let stageName = request.stage, !stageName.isEmpty else {
            return LiveNluEngineResult(outcome: .invalidRequest, reason: "blank_transcript_or_stage")
        }

        // (3) Stage gate — v1 only S3_CHECK_BREATHING. A stage with no baked
        // policy resolves to nil: the hot path already answered this turn, so
        // declining is a safe no-op.
        guard let stagePolicy = policy?.stage(named: stageName), stagePolicy.enabled else {
            return LiveNluEngineResult(outcome: .stageDisabled, reason: "stage_not_enabled")
        }
        let allowedIntents = stagePolicy.allowedLabels

        // (4) Build the byte-aligned prompt. Do NOT modify SeamPromptBuilder.
        let prompt = SeamPromptBuilder.nluPrompt(
            stage: stageName,
            transcript: transcript,
            policy: stagePolicy,
            noMatchLabel: policy?.noMatchLabel ?? "none"
        )

        // (5) GAP #1 FIX — the prompt-token guard Android applies inside
        // `OnDeviceGemmaDriver.generate` but iOS's `InferenceRunner` (wrapping
        // `FeasibilityEngine`) does not. An over-long prompt overflows the
        // KV-cache and can SIGSEGV the native library; refuse it before enqueue
        // so the caller maps this to `NluFallbackReason.promptTooLong`.
        //
        // Uses the NLU-seam-specific `nluPromptTokenBudget` (512), not the
        // shared `livePromptTokenBudget` (256): the NLU output is a single
        // short label, so the 512 decode reserve (sized for sentence-length
        // seams) is replaced by a 256 reserve for NLU. The NLU baseline prompt
        // alone is ~286 estimated tokens, which would overflow 256 — making
        // the feature infeasible if the shared budget were used. Android never
        // hit this because its live NLU uses a tiny regex/TFLite resolver.
        if PromptTokenGuard.isTooLong(prompt, budget: EngineBudget.nluPromptTokenBudget) {
            return LiveNluEngineResult(outcome: .promptTooLong, reason: "prompt_token_budget")
        }

        // (6) Enqueue on the single-worker min-heap. Returns nil when closed or
        // over `maxQueueDepth` — the caller treats that as a skip (budget).
        guard let result = await scheduler.enqueue(
            seam: .resolveIntent,
            prompt: prompt,
            timeoutMs: flags.nluTimeoutMs
        ) else { return LiveNluEngineResult(outcome: .queueDropped, reason: "scheduler_declined") }

        // (7) Guard ok + non-empty text. A failed/empty generation is a skip.
        guard result.ok, !result.text.isEmpty else {
            return LiveNluEngineResult(
                outcome: .modelFailed,
                latencyMs: result.latencyMs > 0 ? result.latencyMs : nil,
                reason: result.error ?? (result.text.isEmpty ? "empty_output" : "model_failed")
            )
        }

        // (8) The 5-gate safety check. The red-line on `suspected_cardiac_arrest`
        // is checked on the RAW text, before cleaning, so a banned token anywhere
        // rejects even if a valid label also appears.
        let decision = NluResponseGuard.validate(
            rawText: result.text,
            allowedIntents: allowedIntents,
            noMatchLabel: policy?.noMatchLabel ?? "none"
        )

        // (9) Guard accepted.
        guard decision.accepted else {
            let reason = decision.reasons.first
            return LiveNluEngineResult(
                outcome: reason == "no_match" ? .noMatch : .guardRejected,
                latencyMs: result.latencyMs,
                reason: reason
            )
        }

        // (10) Resolution. The confidence here is the `0.7` cache-hint
        // (`NLU_LABEL_CONFIDENCE`), NOT the `0.75` strong floor — that is applied
        // by `SessionReducer.userConfidence` when the caller re-injects this as a
        // `.gemmaNlu` event with `confidence: nil`. `NluCoordinator.toFastIntentMatch`
        // drops a clarify resolution before it is ever cached as a hard hint.
        return LiveNluEngineResult(
            resolution: LiveNluResolution(
                intent: decision.intent,
                confidence: decision.confidence,
                needsClarification: decision.needsClarification
            ),
            outcome: .accepted,
            latencyMs: result.latencyMs
        )
    }

    // MARK: Lifecycle

    /// Forward a prewarm to the underlying runner via the scheduler. Called from
    /// `GemmaNLUEngine`'s owner (Phase 4 `prewarmNlu`) under `--nlu`, so the
    /// first real turn does not pay the one-time model-load + KV-cache
    /// allocation cost on the critical path.
    public func prewarm(timeoutMs: Int = EngineBudget.prewarmTimeoutMs) async {
        await scheduler.prewarm(timeoutMs: timeoutMs)
    }

    /// Shut the underlying scheduler down. Call before dropping the engine so
    /// the worker `Task` exits instead of suspending forever on a signal owned
    /// by a deallocated scheduler. Mirrors `EdgeGemmaAgent.close()`.
    public func close() async {
        await scheduler.close()
    }
}
