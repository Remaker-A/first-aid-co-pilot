import Foundation

// MARK: - SeamKind

/// The four on-device Gemma seams the iOS app must mirror from the Android edge
/// implementation (`EdgeGemmaAgent` / `EdgeGemmaFeatureFlags`).
///
/// iOS is the *third peer* to the Android edge app, so its seam identities and
/// latency budgets must match Android's — not the Node desktop spec. The Node
/// voice-service timeouts (600/1000/1200ms, `Technical_Report_v2.md:210`) are a
/// different layer and are intentionally NOT used here.
public enum SeamKind: String, Sendable, CaseIterable, Codable {
    /// (E) Breathing-observation NLU fallback when the regex + phonetic routers
    /// both miss. Highest scheduling priority.
    case resolveIntent
    /// (C) Controlled open-question short answer. Interactive.
    case answerOpenQuestion
    /// (C) Post-rule "one extra detail" supplement. Slow, never blocks first answer.
    case answerOpenQuestionSupplement
    /// (S9) Controlled spoken handover generated from the deterministic report.
    case handoverNarrative
    /// (D) Optional proactive-nudge rephrase. Lowest priority.
    case polish

    /// Android `EdgeGemmaAgent` priority-queue weights (lower = higher priority).
    /// NLU(0) < openQuestion(1) < proactive(2).
    public var androidPriority: Int {
        switch self {
        case .resolveIntent: return 0
        case .answerOpenQuestion, .answerOpenQuestionSupplement: return 1
        case .handoverNarrative: return 2
        case .polish: return 3
        }
    }
}

// MARK: - SeamConfig

/// One on-device Gemma seam with its Android-accurate latency budget and output
/// contract. Budgets are taken verbatim from `EdgeGemmaFeatureFlags`
/// (`EdgeGemmaAgent.kt:492-495,511,514`) and `GemmaLatencyBenchmark.kt:13-19`.
public struct SeamConfig: Sendable, Equatable, Identifiable {
    public let kind: SeamKind
    /// Hard per-call timeout (milliseconds). The native `sendMessage` cannot be
    /// interrupted mid-generation, so this bounds the worst case via cancel+drain.
    public let budgetMs: Int
    /// Near-realtime p95 gate for this seam (milliseconds). Only the open-question
    /// seam carries a near-realtime gate (`GEMMA_NEAR_REALTIME_GATE_MS = 1200`);
    /// the others use their `budgetMs` as the gate. This is a *p95* gate, not a
    /// per-call budget — do not confuse the two.
    public let p95GateMs: Int
    /// Optional per-call output-token cap exposed by LiteRT-LM
    /// (`sendMessage(..., maxOutputTokens: Int?)`, `Conversation.swift:124`).
    ///
    /// Android's `OnDeviceGemmaDriver.generate` does NOT set a per-call cap — it
    /// passes an empty arg map and relies on the prompt ("不超过12字") + the seam
    /// timeout to bound output. The iOS feasibility harness mirrors that for a
    /// faithful peer comparison (a cap Android doesn't use would make iOS
    /// artificially faster and the go/no-go optimistic). The knob is left
    /// available so the harness can measure a capped variant as a separate data
    /// point; the headline go/no-go uses `nil`.
    public let maxOutputTokens: Int?

    public var id: String { kind.rawValue }

    /// Android-accurate default for this seam.
    public init(
        kind: SeamKind,
        budgetMs: Int,
        p95GateMs: Int,
        maxOutputTokens: Int? = nil
    ) {
        self.kind = kind
        self.budgetMs = budgetMs
        self.p95GateMs = p95GateMs
        self.maxOutputTokens = maxOutputTokens
    }
}

// MARK: - SeamCatalog

/// The four seams with budgets pulled verbatim from the Android edge code.
///
/// Source of truth (verified 2026-08-06 against `android/.../live/edge/`):
/// - `GEMMA_GENERATE_BUDGET_MS = 1_500`  (`GemmaLatencyBenchmark.kt:16`) — used by
///   `nluTimeoutMs` and `proactiveTimeoutMs` (`EdgeGemmaAgent.kt:492,495`).
/// - `OPEN_QUESTION_ANSWER_TIMEOUT_MS = 1_800`  (`EdgeGemmaAgent.kt:511`).
/// - `OPEN_QUESTION_SUPPLEMENT_TIMEOUT_MS = 16_000`  (`EdgeGemmaAgent.kt:514`).
/// - `GEMMA_NEAR_REALTIME_GATE_MS = 1_200`  (`GemmaLatencyBenchmark.kt:13`) — a
///   p95 gate for open-Q&A near-realtime routing, NOT a seam budget.
public enum SeamCatalog {
    /// `GEMMA_GENERATE_BUDGET_MS` — production generation budget (resolveIntent + polish).
    public static let generateBudgetMs: Int = 1_500
    /// `OPEN_QUESTION_ANSWER_TIMEOUT_MS`.
    public static let openQuestionAnswerTimeoutMs: Int = 1_800
    /// `OPEN_QUESTION_SUPPLEMENT_TIMEOUT_MS` — never blocks the first answer.
    public static let openQuestionSupplementTimeoutMs: Int = 16_000
    /// `GEMMA_NEAR_REALTIME_GATE_MS` — open-Q&A p95 near-realtime gate (NOT a budget).
    public static let nearRealtimeGateMs: Int = 1_200
    public static let handoverNarrativeTimeoutMs: Int = 8_000
    /// `GEMMA_BENCH_TIMEOUT_MS` — generous ceiling used only while benchmarking.
    public static let benchTimeoutMs: Int = 10_000

    /// The four Android-accurate seams, in `SeamKind` declaration order.
    public static let all: [SeamConfig] = [
        SeamConfig(kind: .resolveIntent, budgetMs: generateBudgetMs, p95GateMs: generateBudgetMs),
        SeamConfig(
            kind: .answerOpenQuestion,
            budgetMs: openQuestionAnswerTimeoutMs,
            p95GateMs: nearRealtimeGateMs
        ),
        SeamConfig(
            kind: .answerOpenQuestionSupplement,
            budgetMs: openQuestionSupplementTimeoutMs,
            p95GateMs: openQuestionSupplementTimeoutMs
        ),
        SeamConfig(
            kind: .handoverNarrative,
            budgetMs: handoverNarrativeTimeoutMs,
            p95GateMs: handoverNarrativeTimeoutMs,
            maxOutputTokens: 192
        ),
        SeamConfig(kind: .polish, budgetMs: generateBudgetMs, p95GateMs: generateBudgetMs),
    ]

    public static func config(for kind: SeamKind) -> SeamConfig {
        guard let match = all.first(where: { $0.kind == kind }) else {
            preconditionFailure("No SeamConfig for \(kind.rawValue)")
        }
        return match
    }
}

// MARK: - Engine budgets (KV-cache + prompt guard)

/// KV-cache and prompt-token budgets mirrored from `OnDeviceGemmaDriver.kt`.
///
/// `maxNumTokens` is the whole KV-cache budget (prefill + decode); a prompt
/// longer than this overflows the cache and can SIGSEGV the native library
/// instead of failing cleanly. The reserve makes room for the decoded answer.
public enum EngineBudget {
    /// `EDGE_GEMMA_LIVE_MAX_TOKENS` — the production KV-cache size
    /// (`LiveCprCoachScreen.kt`). NOT the 4096 driver ctor default (unused live).
    public static let liveMaxNumTokens: Int = 768
    /// `DEFAULT_MAX_NUM_TOKENS = 4096` — the driver ctor default, unused in
    /// production. Kept for reference/parity only.
    public static let defaultMaxNumTokens: Int = 4_096
    /// `DECODE_TOKEN_RESERVE = 512`.
    public static let decodeTokenReserve: Int = 512
    /// `promptTokenBudget = maxNumTokens - DECODE_TOKEN_RESERVE` = 256 live.
    /// This is the budget for the long-form output seams (open-question emits a
    /// sentence) that Android actually runs through the Gemma driver. The NLU
    /// seam uses `nluPromptTokenBudget` instead — see below.
    public static var livePromptTokenBudget: Int {
        max(liveMaxNumTokens - decodeTokenReserve, 1)
    }

    /// NLU seam-specific decode reserve. The shared `decodeTokenReserve = 512`
    /// is sized for long-form output seams (open-question emits a sentence); the
    /// NLU seam emits a single label from a 6-label closed set (longest
    /// `normal_breathing_absent` ≈ 8 estimated tokens), so 256 (32× the max
    /// output) is generous headroom for EOS/template tokens + jitter while
    /// reclaiming prompt budget the NLU seam needs.
    ///
    /// Why this diverges from the shared 512: Android never runs the Gemma
    /// driver for live NLU — `LiveCprCoachScreen.kt:424-431` wires
    /// `nluResolver = EdgeBreathingNluResolvers.tfliteOrRuleBased(context)`
    /// (a tiny regex/TFLite resolver), not `EdgeGemmaAgent.resolveIntent`. So
    /// Android's 768/512/256 budget was never validated against the NLU prompt.
    /// The NLU baseline prompt (empty transcript) is ~286 estimated tokens,
    /// which overflows the shared 256 budget — a latent bug on Android
    /// (unobserved because the Gemma NLU path is vestigial) that iOS MUST fix
    /// to make Gemma NLU feasible. See
    /// `GemmaNLUEngineTests.testNluBaselinePromptExceedsSharedBudgetButFitsNluBudget`.
    public static let nluDecodeTokenReserve: Int = 256

    /// `nluPromptTokenBudget = liveMaxNumTokens - nluDecodeTokenReserve` = 512.
    /// The guard threshold `GemmaNLUEngine` gate 5 uses for the NLU seam. The
    /// shared `livePromptTokenBudget = 256` stays pinned (SeamParityTests) for
    /// the long-form seams Android actually runs; NLU gets its own (larger)
    /// budget because its decode output is a single short label, not a sentence.
    /// A normal NLU prompt (transcript "他没有呼吸了") is ~293 estimated tokens,
    /// which fits 512 with ~219 margin; the NluCoordinator caps transcripts at
    /// 60 chars (~72 tokens), so worst-case real input (~358) still fits. An
    /// over-long 300-CJK-char transcript (~646) still overflows it. Exact counts
    /// are computed dynamically by `PromptTokenGuard.estimateTokenCount` in the
    /// tests — the figures here are hand-estimates for human readers.
    public static var nluPromptTokenBudget: Int {
        max(liveMaxNumTokens - nluDecodeTokenReserve, 1)
    }

    /// S9 uses a 192-token output cap in the existing 768-token engine.
    public static let handoverPromptTokenBudget: Int = 576

    /// `ENGINE_INIT_TIMEOUT_MS = 60_000`.
    public static let engineInitTimeoutMs: Int = 60_000
    /// `NATIVE_CANCEL_GRACE_MS = 2_000` — time to wait for cancel to drain the
    /// native call before discarding the engine.
    public static let nativeCancelGraceMs: Int = 2_000
    /// Default prewarm timeout (`prewarm(timeoutMs = 30_000)`).
    public static let prewarmTimeoutMs: Int = 30_000
}

// MARK: - Deterministic sampler

/// The deterministic sampler contract: `topK=1 / topP=1.0 / temperature=0.0 /
/// seed=0` (`GemmaSamplerSettings.DETERMINISTIC`, `OnDeviceGemmaDriver.kt:40`).
///
/// On iOS this maps to LiteRT-LM's `SamplerConfig(topK:1, topP:1.0,
/// temperature:0.0, seed:0)`, wired per-conversation (`Engine.swift:182-194`).
public enum DeterministicSampler {
    public static let topK: Int = 1
    public static let topP: Float = 1.0
    public static let temperature: Float = 0.0
    public static let seed: Int = 0
}
