import Foundation
import FirstAidDomain

/// The seam between the live session and an on-device NLU pass.
///
/// Deliberately expressed in `String` labels and `AgentStage` only: no Gemma,
/// LiteRT or `GemmaRunnerCore` type appears here, so `FirstAidLive` keeps its
/// single dependency on `FirstAidCore` and its test suite keeps running on macOS
/// in seconds. The concrete implementation (`GemmaNluAugmentor`) lives in the
/// `FirstAidNluBridge` target and is injected by the app.
///
/// ## The contract is "ack now, correct later"
///
/// On-device generation is nowhere near real time (p95 ~344 ms for the NLU seam,
/// worst case the full 1500 ms budget), so it must never sit between a rescuer
/// speaking and the coach answering. The live path therefore commits its
/// deterministic answer this turn and hands the transcript here; the resolution
/// lands in a cache and only takes effect if the same utterance comes back.
/// This mirrors Android `LiveSessionViewModel.submitLiveText` +
/// `LiveNluCoordinator`.
///
/// That is why `cachedIntentLabel` is **synchronous**. An `async` read would put
/// an `await` on the hot path, and an `await` that is usually instant is still
/// an `await` that can be scheduled behind speech, TTS and camera work.
@MainActor
public protocol LiveNluAugmenting: AnyObject {

    /// A label resolved earlier for this exact transcript, or `nil`.
    ///
    /// Returns one of the stage's allowed NLU labels (v1: the six
    /// `S3_CHECK_BREATHING` breathing observations). The caller turns it into a
    /// `gemma_nlu`-sourced event, which is what activates the reducer's `0.75`
    /// strong-confidence floor.
    func cachedCandidate(for transcript: String, stage: AgentStage) -> GemmaIntentCandidate?

    /// The deterministic routers wanted the model for this turn.
    ///
    /// Fire-and-forget: returns immediately, resolves in the background, and
    /// caches the outcome for a later identical turn. Throttling (per-minute
    /// budget, in-flight de-duplication, cache freshness) is the implementer's
    /// responsibility — the caller may invoke this on every escalating turn.
    func noteDeterministicMiss(transcript: String, stage: AgentStage)

    /// Resolve *this* turn, giving up after `deadlineMs`.
    ///
    /// The one place the contract above is deliberately broken, and it is worth
    /// being precise about why the break is safe.
    ///
    /// "Ack now, correct later" has a hole: the correction only lands if the
    /// rescuer repeats the *same words*. They rarely do — a phrasing that was not
    /// understood gets rephrased, so the cached label is looked up under a key
    /// that never comes back. The whole feature is therefore near-dead on the one
    /// input class it was built for.
    ///
    /// What makes a bounded wait acceptable here, where a general one would not
    /// be:
    ///
    /// - It only runs when the deterministic stack produced **nothing**. There is
    ///   no answer being delayed — the alternative is the L3 clarification, and a
    ///   correct answer 500 ms late beats "say that again" immediately.
    /// - The deadline is enforced by the **caller**, not by the model. A hung or
    ///   slow generation cannot extend it; the caller stops waiting and moves on,
    ///   whatever the engine is doing.
    /// - Phase 0.5 measured the four seams at p95 344/468/339/576 ms against a
    ///   1500 ms budget, so ~700 ms sits above p95 and inside budget.
    ///
    /// Returns nil on timeout, on any decline, and at any stage without a baked
    /// policy — indistinguishable to the caller, which treats all three as "no
    /// answer, fall through to L3".
    func resolveNow(
        transcript: String,
        stage: AgentStage,
        deadlineMs: Int
    ) async -> GemmaIntentCandidate?
}
