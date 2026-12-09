import Foundation

/// Numeric helpers that reproduce JavaScript semantics exactly.
///
/// These exist because the Node core's arithmetic is observable in output the
/// conformance corpus compares: reason codes embed rounded numbers, and quality
/// scores are serialised. A rounding difference is not a rounding difference, it is
/// a failing diff on a string like `interruption_2s`.
public enum JSNumerics {
    /// JavaScript `Math.round`: ties go toward **positive infinity**.
    ///
    /// Swift's `rounded()` uses `.toNearestOrAwayFromZero`, which agrees for
    /// positive values but not negative ones: JS `Math.round(-2.5)` is `-2`, while
    /// Swift `(-2.5).rounded()` is `-3`.
    ///
    /// This matters at `src/engine/ruleFeedbackEngine.js:52`, where
    /// `Math.round(interruptionSeconds)` is interpolated into a reason code. Negative
    /// inputs are not expected there, but the helper is used everywhere `.length`-style
    /// JS rounding is being mirrored so the boundary never has to be re-argued.
    @inlinable
    public static func round(_ value: Double) -> Double {
        guard value.isFinite else { return value }

        // The naive `floor(x + 0.5)` is wrong for exactly one input per sign:
        // 0.49999999999999994 is the largest Double below 0.5, and adding 0.5
        // rounds up to exactly 1.0, so floor gives 1 where JS gives 0. The spec
        // defines Math.round on the mathematical value, and V8 special-cases this.
        // Comparing against 0.5 before adding avoids the problem entirely.
        //
        // The bound is `<= 0.5`, not `< 0.5`: JS `Math.round(-0.5)` is `-0`, so the
        // tie at exactly -0.5 belongs to the zero branch too. Getting this wrong
        // returned `+0` for `-0.5`, which compares equal to the expected value and
        // would only have surfaced as a byte diff in serialised conformance output.
        if value.magnitude <= 0.5 {
            // JS keeps the sign of the input on zero results: Math.round(-0.2) is -0.
            // But +0.5 rounds up to 1, so only the negative side collapses to zero.
            if value == 0.5 { return 1.0 }
            return value.sign == .minus ? -0.0 : 0.0
        }

        let floored = value.rounded(.down)
        return (value - floored) >= 0.5 ? floored + 1 : floored
    }

    /// `Math.round` returning an Int, for the common reason-code case.
    @inlinable
    public static func roundToInt(_ value: Double) -> Int {
        Int(round(value))
    }
}

extension String {
    /// `String.prototype.trim()`.
    ///
    /// JS trims the WhiteSpace + LineTerminator set, which includes U+FEFF; Swift's
    /// `.whitespacesAndNewlines` does not. The extra member is included explicitly
    /// so a BOM-prefixed transcript normalises identically on both platforms --
    /// relevant because transcripts arrive from a file-backed STT bridge.
    ///
    /// Lives in FirstAidDomain (not FirstAidRouting, where it originally sat) so both
    /// the routing stack and FirstAidReport/CallBrief can reach it without a Routing
    /// dependency. Report must not depend on Routing.
    public var jsTrimmed: String {
        var set = CharacterSet.whitespacesAndNewlines
        set.insert(charactersIn: "\u{FEFF}")
        return trimmingCharacters(in: set)
    }

    /// Length in UTF-16 code units, matching JS `String.prototype.length`.
    ///
    /// Swift's `count` counts grapheme clusters, which differs for emoji and some
    /// composed sequences. Use this wherever the Node core reads `.length` -- for
    /// example `throttleChecker.js:83` guards on `text.length === 0`.
    ///
    /// **Not** for the `tts_exceeds_max_chars` check. An earlier version of this
    /// comment said it was, which is wrong in a way that would have shipped a
    /// clinical-safety bug: `actionValidator.js:288` counts with
    /// `text.match(/[㐀-䶿一-鿿]/gu)`, which sees only CJK
    /// ideographs and skips punctuation and digits entirely. `jsLength` counts
    /// every code unit, so "继续按提示操作。" measures 8 here and 7 there -- enough
    /// to flip the 30/60 boundary. Use `countZhChars` for that check.
    public var jsLength: Int { utf16.count }

    /// Count of Chinese characters, matching `countZhChars` in
    /// `src/engine/actionValidator.js:284`.
    ///
    /// The JS regex is `/[㐀-䶿一-鿿]/gu` -- CJK Extension A plus
    /// CJK Unified Ideographs, and nothing else. Deliberately excluded, because the
    /// limit is about how much the coach *says* rather than how long the string is:
    /// full-width punctuation (`。` U+3002, `，` U+FF0C), digits, Latin letters,
    /// U+F900 compatibility ideographs, and U+20000+ Extension B.
    ///
    /// Iterates `unicodeScalars`, not `Character`: a grapheme cluster can hold an
    /// ideograph plus a variation selector, and collapsing that to one `Character`
    /// would undercount against Node. This gates the validator's 30-char (60 in
    /// critical stages) TTS ceiling, so a miscount is a safety defect, not a
    /// rounding difference.
    public var countZhChars: Int {
        unicodeScalars.reduce(into: 0) { total, scalar in
            let value = scalar.value
            if (0x3400...0x4DBF).contains(value) || (0x4E00...0x9FFF).contains(value) {
                total += 1
            }
        }
    }
}
