import Foundation

// MARK: - EdgeNluPolicy

/// Minimal per-stage on-device NLU policy (allowed observation intents).
///
/// Ported byte-for-byte from the Android `EdgeNluPolicy` object
/// (`EdgeGemmaAgent.kt:529-548`). The slim NLU output is a single plain-text
/// English label; the breathing semantics the model needs live in one line of
/// `NluSystemPrompt.text` (already byte-aligned in `SeamPromptBuilder`), so the
/// policy only carries the closed set of labels a stage will accept.
///
/// Stages without a baked policy resolve to `nil` so the engine simply declines
/// — the deterministic hot path already committed this turn, so declining is a
/// safe no-op. Later phases can widen this table without touching the engine.
public enum EdgeNluPolicy {

    /// One stage's allowed NLU labels.
    public struct StageNlu: Sendable, Equatable {
        public let allowedIntents: [String]

        public init(allowedIntents: [String]) {
            self.allowedIntents = allowedIntents
        }
    }

    /// v1: only the breathing-check stage carries an on-device NLU policy.
    /// The six labels mirror `EdgeGemmaAgent.kt:534-544` verbatim, in order.
    private static let byStage: [String: StageNlu] = [
        "S3_CHECK_BREATHING": StageNlu(
            allowedIntents: [
                "no_normal_breathing",
                "normal_breathing",
                "normal_breathing_absent",
                "normal_breathing_present",
                "agonal_breathing",
                "clarify_breathing",
            ]
        ),
    ]

    /// Returns the stage's NLU policy, or `nil` when the stage has no baked
    /// policy (the engine treats that as "decline, the hot path already
    /// answered"). A `nil`/empty stage string resolves to `nil`.
    public static func forStage(_ stage: String?) -> StageNlu? {
        guard let stage, !stage.isEmpty else { return nil }
        return byStage[stage]
    }
}
