import Testing
import FirstAidDomain
@testable import FirstAidRouting

/// Phase 2 wiring for on-device Gemma NLU (feature E): the `IntentSource.gemmaNlu`
/// case, the four new `NluFallbackReason` cases, and the public `ResolvedIntent`
/// initializer that lets the app-target orchestration construct a cached
/// `.gemmaNlu` resolution to inject as a next-turn hint.
///
/// These are pin tests, not behaviour tests: they freeze the wire values and the
/// initializer signature so a later refactor cannot silently break the contract
/// between the Gemma orchestration (Phase 4) and the reducer's `0.75` floor. The
/// behavioural effect of the floor is covered by `GemmaNluFloorTests` in
/// FirstAidEngineTests.
@Suite("ResolvedIntent Gemma NLU additions (Phase 2)")
struct ResolvedIntentGemmaAdditionsTests {

    // MARK: - IntentSource.gemmaNlu

    @Test("IntentSource.gemmaNlu rawValue is exactly gemma_nlu")
    func intentSourceGemmaNluRawValue() {
        // `SessionReducer.userConfidence`/`patientConfidence` compare the source
        // string to "gemma_nlu" to apply the strong floor. `IntentSource` is a
        // separate enum from `EventSource`, but the rawValue must match exactly:
        // the app-target orchestration uses `IntentSource.gemmaNlu.rawValue` as
        // the event source when it re-injects a cached resolution.
        #expect(IntentSource.gemmaNlu.rawValue == "gemma_nlu")
    }

    // MARK: - NluFallbackReason: the four new on-device outcomes

    @Test("NluFallbackReason covers the on-device skip paths")
    func nluFallbackReasonCases() {
        // The four new cases map GemmaNLUEngine outcomes (Phase 5 reporting)
        // onto an auditable reason. Pin the rawValues so logs stay stable across
        // the port — the Android edge logs these same strings.
        #expect(NluFallbackReason.budgetExceeded.rawValue == "nlu_budget_exceeded")
        #expect(NluFallbackReason.runtimeFailed.rawValue == "nlu_runtime_failed")
        #expect(NluFallbackReason.promptTooLong.rawValue == "nlu_prompt_too_long")
        #expect(NluFallbackReason.invalid.rawValue == "nlu_invalid")

        // The two pre-existing cases must stay intact — adding cases must not
        // disturb the original resolver/escalation contract.
        #expect(NluFallbackReason.cacheMissDeferred.rawValue == "nlu_cache_miss_deferred")
        #expect(NluFallbackReason.runtimeUnavailable.rawValue == "nlu_runtime_unavailable")
    }

    @Test("NluFallbackReason is Equatable across all six cases")
    func nluFallbackReasonEquality() {
        // Defensive: the resolver compares reasons (`fallbackReason == .runtimeUnavailable`
        // in Phase 4's escalation gate). A duplicate rawValue across cases would
        // silently collapse two distinct outcomes. Assert every pair distinct.
        let all: [NluFallbackReason] = [
            .cacheMissDeferred, .runtimeUnavailable,
            .budgetExceeded, .runtimeFailed, .promptTooLong, .invalid,
        ]
        for i in all.indices {
            for j in all.indices where i != j {
                #expect(all[i] != all[j], "duplicate: \(all[i].rawValue)")
            }
        }
    }

    // MARK: - ResolvedIntent public init round-trip

    /// The app-target orchestration (Phase 4) constructs a cached `.gemmaNlu`
    /// `ResolvedIntent` to inject as a next-turn hint, because
    /// `IntentResolver.resolve` only ever emits the four original sources
    /// (`.stt`, `.regex`, `.ruleFlowFastPath`, `.phoneticFuzzy`). The public
    /// init is the only construction path for a `.gemmaNlu` resolution. Pin
    /// that it round-trips every field.
    @Test("ResolvedIntent public init round-trips a cached gemmaNlu resolution")
    func resolvedIntentPublicInitRoundTrip() {
        let resolved = ResolvedIntent(
            intent: .noNormalBreathing,
            rawIntent: .breathingAbsent,
            slots: ["normal_breathing": IntentSlot(value: .known(false), confidence: 0.75)],
            confidence: 0.75,
            source: .gemmaNlu,
            needsClarification: false,
            escalated: true,
            classification: IntentClassification(intent: .noNormalBreathing, score: 0.9, candidates: []),
            rawClassification: IntentClassification(intent: .breathingAbsent, score: 0.9, candidates: []),
            escalationReason: .regexMiss,
            fallbackReason: nil
        )

        #expect(resolved.source == .gemmaNlu)
        #expect(resolved.intent == .noNormalBreathing)
        #expect(resolved.rawIntent == .breathingAbsent)
        #expect(resolved.confidence == 0.75)
        #expect(resolved.needsClarification == false)
        #expect(resolved.escalated == true)
        #expect(resolved.escalationReason == .regexMiss)
        #expect(resolved.fallbackReason == nil)
        #expect(resolved.classification.intent == .noNormalBreathing)
        #expect(resolved.rawClassification.intent == .breathingAbsent)
        #expect(resolved.slots["normal_breathing"]?.value == .known(false))
    }

    /// A `.gemmaNlu` resolution with `fallbackReason` set (the cache-hit path
    /// that deferred last turn and now resolves) must be constructible too —
    /// the init takes both an escalation reason and a fallback reason.
    @Test("ResolvedIntent public init accepts a gemmaNlu source with a fallback reason")
    func resolvedIntentPublicInitWithFallback() {
        let resolved = ResolvedIntent(
            intent: nil,
            rawIntent: nil,
            slots: [:],
            confidence: 0.0,
            source: .gemmaNlu,
            needsClarification: true,
            escalated: false,
            classification: .none,
            rawClassification: .none,
            escalationReason: nil,
            fallbackReason: .budgetExceeded
        )
        #expect(resolved.source == .gemmaNlu)
        #expect(resolved.fallbackReason == .budgetExceeded)
        #expect(resolved.needsClarification == true)
    }

    @Test("ResolvedIntent with gemmaNlu source is Equatable")
    func resolvedIntentEquality() {
        func make(source: IntentSource) -> ResolvedIntent {
            ResolvedIntent(
                intent: .noNormalBreathing, rawIntent: .noNormalBreathing,
                slots: [:], confidence: 0.75, source: source,
                needsClarification: false, escalated: true,
                classification: .none, rawClassification: .none,
                escalationReason: nil, fallbackReason: nil
            )
        }
        // Same source + same fields -> equal.
        #expect(make(source: .gemmaNlu) == make(source: .gemmaNlu))
        // Different source -> not equal (guards against a future init that
        // ignores the source argument).
        #expect(make(source: .gemmaNlu) != make(source: .stt))
    }
}
