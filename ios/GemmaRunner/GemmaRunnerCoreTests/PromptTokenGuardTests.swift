import Foundation
import Testing
@testable import GemmaRunnerCore

/// `PromptTokenGuard` — ported from `OnDeviceGemmaDriver.estimateTokenCount`
/// (`:359-376`). The estimator is the guard the iOS `FeasibilityEngine.runSeam`
/// is missing: an over-long prompt overflows the KV-cache and can SIGSEGV the
/// native library. These tests pin the Android heuristic and include a
/// mutation-first red case.
@Suite("Prompt token guard")
struct PromptTokenGuardTests {

    // MARK: Constant pins — OnDeviceGemmaDriver.kt:388-389

    @Test("Coefficients match Android")
    func constantsMatchAndroid() {
        #expect(abs(PromptTokenGuard.cjkTokensPerChar - 1.2) < 1e-9)
        #expect(abs(PromptTokenGuard.otherCharsPerToken - 3.0) < 1e-9)
    }

    // MARK: estimateTokenCount — pure ASCII

    @Test("Pure ASCII is three chars per token")
    func pureAsciiIsThreeCharsPerToken() {
        // 9 ASCII chars / 3 = 3.0 tokens.
        #expect(PromptTokenGuard.estimateTokenCount("abcdefghi") == 3)
    }

    @Test("Pure ASCII rounds up")
    func pureAsciiRoundsUp() {
        // 4 ASCII chars / 3 = 1.333 -> ceil = 2.
        #expect(PromptTokenGuard.estimateTokenCount("abcd") == 2)
        // 1 ASCII char / 3 = 0.333 -> ceil = 1.
        #expect(PromptTokenGuard.estimateTokenCount("a") == 1)
    }

    @Test("An empty prompt is zero tokens")
    func emptyIsZero() {
        #expect(PromptTokenGuard.estimateTokenCount("") == 0)
    }

    // MARK: estimateTokenCount — CJK

    @Test("Pure CJK is 1.2 tokens per char")
    func pureCjkIs1_2TokensPerChar() {
        // 6 CJK chars (他 没 有 呼 吸 了) * 1.2 = 7.2 -> ceil = 8 tokens.
        #expect(PromptTokenGuard.estimateTokenCount("他没有呼吸了") == 8)
    }

    @Test("A single CJK char is two tokens after ceil")
    func singleCjkCharIsTwoTokensAfterCeil() {
        // 1 * 1.2 = 1.2 -> ceil = 2.
        #expect(PromptTokenGuard.estimateTokenCount("他") == 2)
    }

    // MARK: estimateTokenCount — mixed CJK + ASCII

    @Test("Mixed CJK and ASCII sums both components")
    func mixedCjkAndAsciiSumsBothComponents() {
        // "他没有呼吸了" (6 CJK -> 7.2) + " ok" is 3 ASCII incl. the space
        // (-> 1.0) = 8.2 -> ceil = 9.
        #expect(PromptTokenGuard.estimateTokenCount("他没有呼吸了 ok") == 9)
    }

    // MARK: CJK range coverage — OnDeviceGemmaDriver.kt:371-376

    @Test("CJK symbols and punctuation count as CJK")
    func cjkSymbolsAndPunctuationRangeCountsAsCjk() {
        // U+3000 IDEOGRAPHIC SPACE, U+3001 IDEOGRAPHIC COMMA.
        let s = "\u{3000}\u{3001}" // 2 CJK chars -> ceil(2 * 1.2) = ceil(2.4) = 3
        #expect(PromptTokenGuard.estimateTokenCount(s) == 3)
    }

    @Test("Halfwidth/fullwidth forms count as CJK")
    func halfwidthFullwidthFormsRangeCountsAsCjk() {
        // U+FF01 FULLWIDTH EXCLAMATION MARK, U+FF02 FULLWIDTH QUOTATION MARK.
        let s = "\u{FF01}\u{FF02}" // 2 CJK -> ceil(2.4) = 3
        #expect(PromptTokenGuard.estimateTokenCount(s) == 3)
    }

    @Test("A supplementary-plane CJK char counts as one char, not a surrogate pair")
    func supplementaryPlaneCjkCountsAsOneCjkChar() {
        // U+20000 (CJK Extension B) — must be one CJK char, not a surrogate
        // pair. Iterating unicodeScalars (not utf16) is what makes this work.
        let s = "\u{20000}" // 1 CJK -> ceil(1.2) = 2
        #expect(PromptTokenGuard.estimateTokenCount(s) == 2)
    }

    @Test("The CJK range boundaries are exact")
    func asciiOutOfRangeCountsAsOther() {
        // U+0061 'a' is NOT in any CJK range.
        #expect(!PromptTokenGuard.isCjkLike(0x0061))
        #expect(PromptTokenGuard.isCjkLike(0x3000))
        #expect(PromptTokenGuard.isCjkLike(0x4E00))
        #expect(PromptTokenGuard.isCjkLike(0x20000))
        #expect(!PromptTokenGuard.isCjkLike(0x2FF))
        #expect(!PromptTokenGuard.isCjkLike(0x2FA20)) // just past the last range
    }

    // MARK: isTooLong — the guard the engine uses

    @Test("Under budget is not too long")
    func isTooLongFalseWhenUnderBudget() {
        // 3 ASCII tokens, budget 256.
        #expect(!PromptTokenGuard.isTooLong("abcdefghi", budget: 256))
    }

    @Test("Over budget is too long")
    func isTooLongTrueWhenOverBudget() {
        // Build a ~300-token ASCII prompt (900 chars / 3 = 300 tokens).
        let prompt = String(repeating: "a", count: 900)
        #expect(PromptTokenGuard.isTooLong(prompt, budget: 256))
    }

    @Test("Exactly at budget is not too long")
    func isTooLongBoundaryExactBudgetIsNotTooLong() {
        // 768 ASCII chars / 3 = 256 tokens exactly. > budget (256) is false:
        // the guard is strictly greater-than, matching Android
        // `if (estimatedTokens > promptTokenBudget)`.
        let prompt = String(repeating: "a", count: 768)
        #expect(!PromptTokenGuard.isTooLong(prompt, budget: 256))
    }

    @Test("One token over budget is too long")
    func isTooLongBoundaryOneOverIsTooLong() {
        // 769 ASCII chars / 3 = 256.33 -> ceil = 257 > 256.
        let prompt = String(repeating: "a", count: 769)
        #expect(PromptTokenGuard.isTooLong(prompt, budget: 256))
    }

    // MARK: Mutation-first — proves the CJK coefficient is wired

    /// If `cjkTokensPerChar` were changed to the ASCII coefficient (3.0 chars/
    /// token inverted -> effectively 1/3 token/char), a 6-CJK-char string would
    /// estimate as ceil(6/3) = 2, not ceil(6*1.2) = 8. This test pins the CJK
    /// branch is actually taken with the 1.2 coefficient.
    @Test("CJK chars are not estimated as ASCII")
    func cjkMutationCjkCharsAreNotEstimatedAsAscii() {
        let cjk = "他没有呼吸了" // 6 CJK chars
        let estimate = PromptTokenGuard.estimateTokenCount(cjk)
        // If CJK were mis-routed to the ASCII branch: ceil(6 / 3.0) = 2.
        #expect(estimate != 2)
        #expect(estimate == 8) // ceil(6 * 1.2) = ceil(7.2) = 8
    }
}
