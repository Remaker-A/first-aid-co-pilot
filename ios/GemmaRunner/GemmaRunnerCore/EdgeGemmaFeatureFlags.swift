import Foundation

// MARK: - EdgeGemmaFeatureFlags

/// Feature switches for the on-device edge Gemma agent.
///
/// A faithful Swift port of the Android `EdgeGemmaFeatureFlags` data class
/// (`EdgeGemmaAgent.kt:479-516`). Every field defaults OFF, so a default-built
/// engine is inert: `GemmaNLUEngine.resolveIntent` returns `nil` immediately
/// when `nluActive` is false, and attaching the engine is a behavioral no-op
/// until a flag flips. This is the property that lets Phase 0/Phase 1 wiring
/// land safely behind `--nlu` (Phase 4.4).
///
/// The "is this on" predicate is `enabled && <feature>Enabled` — the master
/// switch AND the per-feature switch, never either alone. Pin in tests.
public struct EdgeGemmaFeatureFlags: Sendable, Equatable {

    // MARK: Master + per-feature switches (all default off)

    /// Master switch. When false the engine never calls the runner.
    public let enabled: Bool
    /// (E) On-device NLU fallback when regex + phonetic routers miss.
    public let nluEnabled: Bool
    /// (C) On-device open-question answering.
    public let openQuestionEnabled: Bool
    /// (D) Proactive nudge polishing + the proactive monitor master switch.
    public let proactiveEnabled: Bool
    /// Controlled S9 handover narrative generated from the deterministic report.
    public let handoverEnabled: Bool

    // MARK: Queue + budget knobs

    /// Max queued (not-yet-running) requests before new ones are dropped.
    public let maxQueueDepth: Int
    /// Per-minute open-question call budget (sliding window).
    public let openQuestionBudgetPerMinute: Int

    // MARK: Per-seam timeouts (ms)

    /// NLU generation ceiling. Defaults to the production generation budget
    /// (`GEMMA_GENERATE_BUDGET_MS`).
    public let nluTimeoutMs: Int
    /// Open-question answer ceiling.
    public let openQuestionTimeoutMs: Int
    /// Slow supplement is allowed to arrive later; it never blocks first response.
    public let openQuestionSupplementTimeoutMs: Int
    /// Proactive polish ceiling. Defaults to the production generation budget.
    public let proactiveTimeoutMs: Int

    /// Master switch AND the per-feature switch — the only "is this on"
    /// predicate. Mirrors `EdgeGemmaFeatureFlags.nluActive`.
    public var nluActive: Bool { enabled && nluEnabled }
    /// `enabled && openQuestionEnabled`.
    public var openQuestionActive: Bool { enabled && openQuestionEnabled }
    /// `enabled && proactiveEnabled`.
    public var proactiveActive: Bool { enabled && proactiveEnabled }
    /// `enabled && handoverEnabled`.
    public var handoverActive: Bool { enabled && handoverEnabled }

    public init(
        enabled: Bool = false,
        nluEnabled: Bool = false,
        openQuestionEnabled: Bool = false,
        proactiveEnabled: Bool = false,
        handoverEnabled: Bool = false,
        maxQueueDepth: Int = EdgeGemmaFeatureFlags.defaultMaxQueueDepth,
        openQuestionBudgetPerMinute: Int = EdgeGemmaFeatureFlags.defaultOpenQuestionBudgetPerMinute,
        nluTimeoutMs: Int = SeamCatalog.generateBudgetMs,
        openQuestionTimeoutMs: Int = EdgeGemmaFeatureFlags.openQuestionAnswerTimeoutMs,
        openQuestionSupplementTimeoutMs: Int = EdgeGemmaFeatureFlags.openQuestionSupplementTimeoutMs,
        proactiveTimeoutMs: Int = SeamCatalog.generateBudgetMs
    ) {
        self.enabled = enabled
        self.nluEnabled = nluEnabled
        self.openQuestionEnabled = openQuestionEnabled
        self.proactiveEnabled = proactiveEnabled
        self.handoverEnabled = handoverEnabled
        self.maxQueueDepth = maxQueueDepth
        self.openQuestionBudgetPerMinute = openQuestionBudgetPerMinute
        self.nluTimeoutMs = nluTimeoutMs
        self.openQuestionTimeoutMs = openQuestionTimeoutMs
        self.openQuestionSupplementTimeoutMs = openQuestionSupplementTimeoutMs
        self.proactiveTimeoutMs = proactiveTimeoutMs
    }

    // MARK: Companion constants

    /// `maxQueueDepth` default (`EdgeGemmaAgent.kt:489`).
    public static let defaultMaxQueueDepth = 4
    /// `openQuestionBudgetPerMinute` default (`EdgeGemmaAgent.kt:491`).
    public static let defaultOpenQuestionBudgetPerMinute = 20

    /// `OPEN_QUESTION_ANSWER_TIMEOUT_MS = 1_800L` (`EdgeGemmaAgent.kt:511`).
    ///
    /// The immediate ack covers perceived latency, so keep the async answer
    /// wait inside the 1-2s live target and degrade to ack-then-async when the
    /// model cannot make that window.
    public static let openQuestionAnswerTimeoutMs = 1_800

    /// `OPEN_QUESTION_SUPPLEMENT_TIMEOUT_MS = 16_000L` (`EdgeGemmaAgent.kt:514`).
    ///
    /// Slow supplement is allowed to arrive later; it never blocks first response.
    public static let openQuestionSupplementTimeoutMs = 16_000

    /// The default, fully-off posture used everywhere until a phase opts in.
    /// Mirrors `EdgeGemmaFeatureFlags.DISABLED`.
    public static let DISABLED = EdgeGemmaFeatureFlags()
}
