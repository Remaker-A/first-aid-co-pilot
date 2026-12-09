import Foundation

// MARK: - PromptTokenGuard

/// Prompt-length estimator + guard for the on-device Gemma KV-cache.
///
/// Ported from `OnDeviceGemmaDriver.estimateTokenCount`
/// (`OnDeviceGemmaDriver.kt:359-376`) and its `isCjkLike`/companion constants.
/// This is the guard the iOS `FeasibilityEngine.runSeam` is missing: a prompt
/// longer than the KV-cache budget overflows the cache and can SIGSEGV the
/// native LiteRT-LM library instead of failing cleanly, so the engine must
/// refuse an over-long prompt before it ever reaches `sendMessage`.
///
/// The estimator is deliberately a coarse heuristic, not a real tokenizer:
/// CJK characters cost ~1.2 tokens each; everything else costs ~1 token per 3
/// characters. Matches Android so iOS and Android reject the same prompts.
public enum PromptTokenGuard {

    /// `CJK_TOKENS_PER_CHAR = 1.2` (`OnDeviceGemmaDriver.kt:388`).
    public static let cjkTokensPerChar: Double = 1.2

    /// `OTHER_CHARS_PER_TOKEN = 3.0` (`OnDeviceGemmaDriver.kt:389`).
    public static let otherCharsPerToken: Double = 3.0

    /// Estimate the token count of `prompt` using the Android heuristic.
    ///
    /// Iterates over Unicode scalar values so supplementary-plane CJK (e.g.
    /// CJK Extension B in `U+20000..U+2FA1F`) is counted as one CJK char, not a
    /// surrogate pair — matching Kotlin's `String.codePointAt` +
    /// `Character.charCount` walk.
    public static func estimateTokenCount(_ prompt: String) -> Int {
        var cjkChars = 0
        var otherChars = 0
        for scalar in prompt.unicodeScalars {
            if isCjkLike(scalar.value) {
                cjkChars += 1
            } else {
                otherChars += 1
            }
        }
        // Kotlin: ceil(cjkChars * CJK_TOKENS_PER_CHAR + otherChars / OTHER_CHARS_PER_TOKEN)
        let raw = Double(cjkChars) * cjkTokensPerChar + Double(otherChars) / otherCharsPerToken
        return Int(raw.rounded(.up))
    }

    /// True when `estimateTokenCount(prompt)` would overflow the KV-cache
    /// `budget` (which already reserves room for the decoded answer — see
    /// `EngineBudget.livePromptTokenBudget`).
    public static func isTooLong(_ prompt: String, budget: Int) -> Bool {
        estimateTokenCount(prompt) > budget
    }

    /// The five CJK ranges Android checks (`OnDeviceGemmaDriver.kt:371-376`).
    static func isCjkLike(_ codePoint: UInt32) -> Bool {
        // CJK Symbols and Punctuation
        (codePoint >= 0x3000 && codePoint <= 0x303F) ||
        // CJK Unified Ideographs Extension A + main + Yi
        (codePoint >= 0x3400 && codePoint <= 0x9FFF) ||
        // CJK Compatibility Ideographs
        (codePoint >= 0xF900 && codePoint <= 0xFAFF) ||
        // Halfwidth and Fullwidth Forms
        (codePoint >= 0xFF00 && codePoint <= 0xFFEF) ||
        // CJK Unified Ideographs Extensions B-F + compat supplement
        (codePoint >= 0x20000 && codePoint <= 0x2FA1F)
    }
}
