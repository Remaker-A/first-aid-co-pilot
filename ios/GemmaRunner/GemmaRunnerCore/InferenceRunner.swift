import Foundation

// MARK: - EdgeInferenceResult

/// The outcome of one generation against the on-device model.
///
/// A faithful Swift port of the Android `EdgeInferenceResult`
/// (`OnDeviceGemmaDriver.kt:16-21`):
/// ```kotlin
/// data class EdgeInferenceResult(
///     val ok: Boolean,
///     val text: String = "",
///     val latencyMs: Long = 0,
///     val error: String? = null,
/// )
/// ```
///
/// This is the value the priority scheduler hands back to a queued caller and
/// the value `GemmaNLUEngine.resolveIntent` inspects. It is deliberately
/// distinct from `SeamRunResult` (in `LatencyStats.swift`): that type carries a
/// `SeamKind` and exists for the feasibility go/no-go harness; this one is the
/// runtime contract between the scheduler and the NLU engine, carrying only
/// what a generation consumer needs (text + latency + error).
///
/// `latencyMs` is wall-clock generation time on success, and `0` on failure
/// (mirroring the Kotlin default) — a failed generation has no meaningful
/// latency to the harness, which keys off `ok`.
public struct EdgeInferenceResult: Sendable, Equatable {
    /// Whether the generation completed within budget and returned text.
    public let ok: Bool
    /// The model's raw text output. Empty on failure or when no text was
    /// produced; never nil (mirrors the Kotlin non-nullable `String` default).
    public let text: String
    /// Wall-clock generation latency in milliseconds. `0` on failure.
    public let latencyMs: Int
    /// A short machine-readable failure reason (e.g. `"prompt_too_long"`,
    /// `"timeout"`, `"edge_agent_closed"`), or nil on success. Mirrors the
    /// Kotlin `String?`.
    public let error: String?

    public init(ok: Bool, text: String = "", latencyMs: Int = 0, error: String? = nil) {
        self.ok = ok
        self.text = text
        self.latencyMs = latencyMs
        self.error = error
    }
}

// MARK: - InferenceRunner

/// The seam between the pure, macOS-testable GemmaRunnerCore and the LiteRT-LM
/// engine that lives in the app target.
///
/// The concrete conformer (Phase 3.6) wraps an LiteRT-LM `Engine`: a slim port
/// of `FeasibilityEngine`'s lifecycle (engine-once, fresh `Conversation`-per-call
/// with the deterministic sampler, hard-timeout + `Conversation.cancel()` +
/// bounded drain). Core depends only on this protocol, so the scheduler, the
/// guard, and `GemmaNLUEngine` all build and test on macOS with a mock runner
/// and no `import LiteRTLM`.
///
/// Ported from the Android `OnDeviceGemmaDriver.generate(prompt, timeoutMs)`
/// call surface (`OnDeviceGemmaDriver.kt`). The runner owns:
/// - the engine lifecycle (lazy load, prewarm, discard-on-timeout);
/// - the deterministic sampler application (per-conversation);
/// - the hard timeout + native cancel + bounded drain
///   (`NATIVE_CANCEL_GRACE_MS`);
///
/// It does **not** own the prompt-token guard — that is `GemmaNLUEngine`'s
/// responsibility (gap #1 fix), because the iOS `InferenceRunner` wraps
/// `FeasibilityEngine` which lacks the guard that Android's
/// `OnDeviceGemmaDriver.generate` applies internally. Inserting the guard at
/// the engine layer (before `scheduler.enqueue`) keeps Core free of any
/// KV-cache knowledge beyond `EngineBudget`'s constants.
public protocol InferenceRunner: Sendable {
    /// Run one generation of `prompt` bounded by `timeoutMs`.
    ///
    /// - Parameters:
    ///   - prompt: The fully-built prompt text. The runner does NOT re-check
    ///     its length; the caller (`GemmaNLUEngine`) guards against KV-cache
    ///     overflow before enqueueing.
    ///   - seam: Which seam this generation belongs to. The runner MAY use it
    ///     to pick a per-call `maxOutputTokens` cap (the harness knob), but the
    ///     production path mirrors Android and passes `nil` (no cap) so the
    ///     prompt + timeout bound output.
    ///   - timeoutMs: Hard per-call timeout in milliseconds. The runner must
    ///     cancel an overrun and drain the native call within
    ///     `EngineBudget.nativeCancelGraceMs` before returning, so a stuck
    ///     generation cannot block the single worker indefinitely.
    /// - Returns: An `EdgeInferenceResult`. Ordinary failures (timeout, native
    ///   error, empty output) are returned as `ok=false` and MUST NOT throw —
    ///   the scheduler treats a thrown error as a bug and maps it to
    ///   `ok=false` (mirroring Android's `catch (Throwable)`), but the runner
    ///   should prefer returning a failed `EdgeInferenceResult` so the failure
    ///   carries a meaningful `error` string. The `throws` is the safety net
    ///   for unexpected errors only.
    func run(prompt: String, seam: SeamKind, timeoutMs: Int) async throws -> EdgeInferenceResult

    /// Warm the engine ahead of the first real generation so the first turn
    /// does not pay the one-time model-load + KV-cache allocation cost on the
    /// critical path. Called from `ContentView.task` under `--nlu`
    /// (`EngineBudget.prewarmTimeoutMs = 30_000`).
    ///
    /// A runner that lazy-loads on first `run` may no-op here; the default
    /// extension does exactly that, so test mocks get a free no-op and only the
    /// app-target LiteRT-LM runner overrides it with a real prewarm.
    func prewarm(timeoutMs: Int) async
}

// MARK: - InferenceRunner default prewarm

public extension InferenceRunner {
    /// Default no-op prewarm for runners that lazy-load on first `run` (e.g.
    /// macOS test mocks). The app-target LiteRT-LM runner overrides this.
    func prewarm(timeoutMs: Int) async {}
}
