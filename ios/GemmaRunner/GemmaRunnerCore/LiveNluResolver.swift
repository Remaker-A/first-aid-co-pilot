import Foundation

// MARK: - LiveNluResolver

/// Stage-scoped on-device intent resolver — the seam the live orchestration uses
/// to *augment* (never replace) the deterministic hot path.
///
/// Ported from the Android `LiveNluResolver` interface
/// (`LiveNluCoordinator.kt:25-29`). The contract is deliberately narrow:
///
/// - `resolveIntent` is **never** on the critical hot path. The caller always
///   commits a deterministic answer this turn and only uses a resolved intent as
///   a cached hint on a *future* matching turn ("ack now, Gemma corrects later").
/// - The resolver never advances the medical stage and never emits guidance; it
///   only refines an intent label for a transcript the regex + phonetic routers
///   both missed.
/// - Returns `nil` for every skip path (disabled, out-of-stage, prompt too long,
///   generation failed, guard rejected). The caller maps a `nil` to a
///   `NluFallbackReason` for observability (Phase 5) but treats it identically
///   to "no correction" clinically.
///
/// `LiveNluRequest` / `LiveNluResolution` live in `LiveNluTypes.swift`; this
/// file carries only the protocol so a macOS-testable Core can depend on the
/// abstraction without the concrete `GemmaNLUEngine` (which depends on
/// `InferenceRunner` / `PriorityScheduler`).
public protocol LiveNluResolver: Sendable {
    /// Resolve the observation intent and preserve the exact failure/skip
    /// attribution. Never throws for ordinary failures.
    func resolveIntent(_ request: LiveNluRequest) async -> LiveNluEngineResult
}
