import Foundation
import Testing
@testable import GemmaRunnerCore

/// Parity pins: these constants and prompt strings MUST match the Android edge
/// implementation verbatim, because iOS is the third peer to the Android app.
/// If Android changes a budget/prompt, these tests go red — exactly the
/// "conformance corpus catches three-way drift" property from the iOS plan.
///
/// Sources of truth (verified 2026-08-06 against `android/.../live/edge/`):
///   GemmaLatencyBenchmark.kt, EdgeGemmaAgent.kt, EdgeGemmaPromptBuilder.kt,
///   EdgeOpenQuestion.kt, OnDeviceGemmaDriver.kt.
@Suite("Seam parity with Android")
struct SeamParityTests {

    // MARK: Latency budgets — GemmaLatencyBenchmark.kt + EdgeGemmaAgent.kt

    @Test("Generate budget matches the Android constant")
    func generateBudgetMatchesAndroidConstant() {
        // GemmaLatencyBenchmark.kt:16  GEMMA_GENERATE_BUDGET_MS = 1_500L
        #expect(SeamCatalog.generateBudgetMs == 1_500)
    }

    @Test("Near-realtime gate matches the Android constant")
    func nearRealtimeGateMatchesAndroidConstant() {
        // GemmaLatencyBenchmark.kt:13  GEMMA_NEAR_REALTIME_GATE_MS = 1_200L
        #expect(SeamCatalog.nearRealtimeGateMs == 1_200)
    }

    @Test("Bench timeout matches the Android constant")
    func benchTimeoutMatchesAndroidConstant() {
        // GemmaLatencyBenchmark.kt:19  GEMMA_BENCH_TIMEOUT_MS = 10_000L
        #expect(SeamCatalog.benchTimeoutMs == 10_000)
    }

    @Test("Open-question answer timeout matches the Android constant")
    func openQuestionAnswerTimeoutMatchesAndroidConstant() {
        // EdgeGemmaAgent.kt:511  OPEN_QUESTION_ANSWER_TIMEOUT_MS = 1_800L
        #expect(SeamCatalog.openQuestionAnswerTimeoutMs == 1_800)
    }

    @Test("Open-question supplement timeout matches the Android constant")
    func openQuestionSupplementTimeoutMatchesAndroidConstant() {
        // EdgeGemmaAgent.kt:514  OPEN_QUESTION_SUPPLEMENT_TIMEOUT_MS = 16_000L
        #expect(SeamCatalog.openQuestionSupplementTimeoutMs == 16_000)
    }

    // MARK: Seam catalog — four user-visible abilities, five scheduler seams

    @Test("The open-question supplement has its own queue seam and S9 is present")
    func schedulerSeamsIncludeHandover() {
        #expect(SeamKind.allCases.count == 5)
        #expect(
            Set(SeamKind.allCases)
                == [
                    .resolveIntent, .answerOpenQuestion,
                    .answerOpenQuestionSupplement, .handoverNarrative, .polish,
                ]
        )
    }

    @Test("resolveIntent uses the generate budget")
    func resolveIntentUsesGenerateBudget() {
        let c = SeamCatalog.config(for: .resolveIntent)
        #expect(c.budgetMs == 1_500)
        // nluTimeoutMs = GEMMA_GENERATE_BUDGET_MS — no separate near-realtime gate.
        #expect(c.p95GateMs == 1_500)
    }

    @Test("answerOpenQuestion uses the answer timeout and the near-realtime gate")
    func answerOpenQuestionUsesAnswerTimeoutAndNearRealtimeGate() {
        let c = SeamCatalog.config(for: .answerOpenQuestion)
        #expect(c.budgetMs == 1_800)
        // The 1200ms near-realtime gate applies here — it is NOT the budget.
        #expect(c.p95GateMs == 1_200)
    }

    @Test("The supplement seam uses the supplement timeout")
    func supplementUsesSupplementTimeout() {
        let c = SeamCatalog.config(for: .answerOpenQuestionSupplement)
        #expect(c.budgetMs == 16_000)
        #expect(c.p95GateMs == 16_000)
    }

    @Test("polish uses the generate budget")
    func polishUsesGenerateBudget() {
        let c = SeamCatalog.config(for: .polish)
        #expect(c.budgetMs == 1_500)
        #expect(c.p95GateMs == 1_500)
    }

    // MARK: Android priority ordering — EdgeGemmaAgent.kt:442-444

    @Test("NLU outranks open-question, handover, then proactive")
    func priorityOrderingIncludesHandover() {
        #expect(SeamKind.resolveIntent.androidPriority == 0)
        #expect(SeamKind.answerOpenQuestion.androidPriority == 1)
        #expect(SeamKind.answerOpenQuestionSupplement.androidPriority == 1)
        #expect(SeamKind.handoverNarrative.androidPriority == 2)
        #expect(SeamKind.polish.androidPriority == 3)
        #expect(SeamKind.resolveIntent.androidPriority < SeamKind.answerOpenQuestion.androidPriority)
        #expect(SeamKind.answerOpenQuestion.androidPriority < SeamKind.handoverNarrative.androidPriority)
        #expect(SeamKind.handoverNarrative.androidPriority < SeamKind.polish.androidPriority)
    }

    // MARK: Engine budgets — OnDeviceGemmaDriver.kt + LiveCprCoachScreen.kt

    @Test("Live max tokens is 768, not the unused 4096 default")
    func liveMaxNumTokensIs768Not4096() {
        // EDGE_GEMMA_LIVE_MAX_TOKENS (LiveCprCoachScreen.kt:1487) — the 4096
        // ctor default is UNUSED in production.
        #expect(EngineBudget.liveMaxNumTokens == 768)
        #expect(EngineBudget.defaultMaxNumTokens == 4_096)
        #expect(EngineBudget.decodeTokenReserve == 512)
    }

    @Test("The live prompt token budget is 256")
    func livePromptTokenBudgetIs256() {
        // promptTokenBudget = maxNumTokens - DECODE_TOKEN_RESERVE = 768 - 512.
        #expect(EngineBudget.livePromptTokenBudget == 256)
    }

    // MARK: NLU seam-specific budget (iOS-only; Android never runs Gemma NLU live)

    /// The shared `livePromptTokenBudget = 256` is the budget for the
    /// sentence-length output seams (open-question) that Android actually runs
    /// through the Gemma driver. The NLU seam — which emits a single short
    /// label — cannot use it: the NLU baseline prompt (empty transcript) already
    /// overflows 256 (see `GemmaNLUEngineTests`). So the NLU seam gets its own
    /// reserve + budget. These pins fail fast if the reserve drifts.
    @Test("The NLU seam has its own, larger prompt budget")
    func nluDecodeTokenReserveAndBudget() {
        // 256 = 32× the longest single-label output (~8 tokens). Generous
        // headroom for EOS/template tokens + jitter, while reclaiming the
        // prompt budget the NLU baseline prompt needs.
        #expect(EngineBudget.nluDecodeTokenReserve == 256)
        // nluPromptTokenBudget = 768 - 256 = 512.
        #expect(EngineBudget.nluPromptTokenBudget == 512)
        // The NLU budget must be strictly larger than the shared one — that is
        // the whole point of the split.
        #expect(EngineBudget.nluPromptTokenBudget > EngineBudget.livePromptTokenBudget)
    }

    @Test("Engine init and cancel timeouts match Android")
    func engineInitAndCancelTimeoutsMatchAndroid() {
        #expect(EngineBudget.engineInitTimeoutMs == 60_000)
        #expect(EngineBudget.nativeCancelGraceMs == 2_000)
        #expect(EngineBudget.prewarmTimeoutMs == 30_000)
    }

    // MARK: Deterministic sampler — OnDeviceGemmaDriver.kt:40

    @Test("The deterministic sampler matches Android")
    func deterministicSamplerMatchesAndroid() {
        // GemmaSamplerSettings.DETERMINISTIC = (topK=1, topP=1.0, temp=0.0, seed=0)
        #expect(DeterministicSampler.topK == 1)
        #expect(DeterministicSampler.topP == 1.0)
        #expect(DeterministicSampler.temperature == 0.0)
        #expect(DeterministicSampler.seed == 0)
    }

    // MARK: Output caps

    @Test("Only the compact S9 narrative uses the explicit 192-token reserve")
    func handoverAloneSetsOutputCap() {
        for seam in SeamCatalog.all {
            if seam.kind == .handoverNarrative {
                #expect(seam.maxOutputTokens == 192)
            } else {
                #expect(seam.maxOutputTokens == nil)
            }
        }
    }
}
