import Foundation

// MARK: - EdgeNluDecision

/// A guard verdict over one NLU observation parse.
///
/// Ported from `EdgeGuidanceGuard.kt:23-29`. `intent` is the accepted label
/// (empty when rejected); `confidence` is the fixed "the model classified it"
/// default — a single plain-text label carries no score. `needsClarification`
/// mirrors the NLU schema's `clarify_*` so an ambiguous reading is never
/// promoted into a hard intent hint.
public struct EdgeNluDecision: Sendable, Equatable {
    public let accepted: Bool
    public let intent: String
    public let confidence: Double
    public let needsClarification: Bool
    public let reasons: [String]

    public init(
        accepted: Bool,
        intent: String = "",
        confidence: Double = 0.0,
        needsClarification: Bool = false,
        reasons: [String] = []
    ) {
        self.accepted = accepted
        self.intent = intent
        self.confidence = confidence
        self.needsClarification = needsClarification
        self.reasons = reasons
    }
}

// MARK: - NluResponseGuard

/// Production safety gate for the edge Gemma NLU output (feature E).
///
/// Ported byte-for-byte from `EdgeGuidanceGuard.validateNluText`
/// (`EdgeGuidanceGuard.kt:198-217`) and `firstMeaningfulLine` (`:334-340`).
/// The model emits a single plain-text English label; this gate cleans it,
/// matches it against the stage's closed set, and enforces the unconditional
/// `suspected_cardiac_arrest` red-line on the raw output.
///
/// Gate order is load-bearing — do not reorder:
/// 1. empty `allowedIntents` → `["no_allowed_intents"]`
/// 2. raw text contains the red-line label → `["banned:suspected_cardiac_arrest"]`
///    (checked on the RAW text, before cleaning, so a banned token anywhere
///    rejects even if a valid label also appears)
/// 3. cleaned label is empty → `["empty"]`
/// 4. exact-then-substring case-insensitive match against `allowedIntents`,
///    else `["intent_not_matched"]`
/// 5. a `clarify`-prefixed match sets `confidence = 0.0` and
///    `needsClarification = true`; any other match sets the fixed label
///    confidence (`0.7`).
public enum NluResponseGuard {

    /// Unconditional NLU red-line: the parser may never declare/diagnose arrest.
    public static let suspectedCardiacArrest = "suspected_cardiac_arrest"

    /// A single label carries no score; treat an accepted label as a confident
    /// hint. This is the *cache-hint* confidence, NOT the confidence recorded
    /// for the resulting `gemma_nlu` fact — `SessionReducer.userConfidence`
    /// applies its own `0.75` strong floor when `source == "gemma_nlu"` and the
    /// event carries no explicit confidence (see the plan's counterintuitive
    /// split: write-back events pass `confidence: nil` to hit that floor).
    public static let nluLabelConfidence: Double = 0.7

    /// Validate a plain-text NLU label against a stage's allowed intents.
    public static func validate(
        rawText: String,
        allowedIntents: [String],
        noMatchLabel: String = "none"
    ) -> EdgeNluDecision {
        if allowedIntents.isEmpty {
            return EdgeNluDecision(accepted: false, reasons: ["no_allowed_intents"])
        }
        let bannedTokens = [suspectedCardiacArrest, "tool_actions", "tool_call", "current_stage"]
        if let banned = bannedTokens.first(where: { rawText.localizedCaseInsensitiveContains($0) }) {
            return EdgeNluDecision(accepted: false, reasons: ["banned:\(banned)"])
        }
        guard let cleaned = cleanLabelText(rawText) else {
            return EdgeNluDecision(accepted: false, reasons: ["empty"])
        }
        if cleaned == noMatchLabel {
            return EdgeNluDecision(accepted: false, reasons: ["no_match"])
        }
        let matched = allowedIntents.first { $0 == cleaned }
        guard let matched else {
            return EdgeNluDecision(accepted: false, reasons: ["intent_not_matched"])
        }
        let clarify = matched.lowercased().hasPrefix("clarify")
        return EdgeNluDecision(
            accepted: true,
            intent: matched,
            confidence: clarify ? 0.0 : nluLabelConfidence,
            needsClarification: clarify
        )
    }

    /// Reduce a raw model NLU output to the single label to match. Strips code
    /// fences and wrapping quotes/punctuation, then takes the first non-empty
    /// line. Ported from `firstMeaningfulLine` (`EdgeGuidanceGuard.kt:334-340`).
    static func cleanLabelText(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.first == "{" || text.first == "[" || text.contains("{\"") {
            return nil
        }
        if text.hasPrefix("```") {
            let lines = text.components(separatedBy: .newlines)
            guard lines.count >= 3,
                  lines.first?.hasPrefix("```") == true,
                  lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "```" else {
                return nil
            }
            let body = lines.dropFirst().dropLast().filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            guard body.count == 1, let only = body.first else { return nil }
            text = only.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if text.contains(where: \.isNewline) {
            return nil
        }
        // The punctuation/quote set Kotlin trims from each line, in declaration
        // order: " " " 「 」 ' space 。 ， ：
        // Code points: " U+201C U+201D U+300C U+300D ' U+0020 U+3002 U+FF0C U+FF1A.
        // NOTE: the comma is the FULLWIDTH comma U+FF0C (，), NOT the ideographic
        // comma U+3001 (、) — a prior draft mis-copied this as \u{3001}, which let
        // a fullwidth-comma-only line survive cleaning and fall through to
        // `intent_not_matched` instead of `empty`.
        let trimSet = CharacterSet(charactersIn: "\"\u{201C}\u{201D}\u{300C}\u{300D}'\u{20}\u{3002}\u{FF0C}\u{FF1A}")
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: trimSet)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}

// MARK: - Case-insensitive helpers (mirrors Kotlin ignoreCase = true)
