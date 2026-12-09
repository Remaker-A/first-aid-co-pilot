import Foundation
import FirstAidDomain

/// A compiled pattern paired with the intent it votes for.
///
/// The array of these *is* the classifier: `FastIntentClassifier` walks it in
/// declaration order and `rule_index` is the tie-break, so this type carries an
/// ordering contract as well as a pattern. See `FastIntentClassifier.rules`.
struct RegexRule: Sendable {
    let intent: Intent
    let regex: NSRegularExpression

    init(_ intent: Intent, _ pattern: String, ignoreCase: Bool = true) {
        self.intent = intent
        self.regex = RegexRule.compile(pattern, ignoreCase: ignoreCase)
    }

    /// Compiles or traps.
    ///
    /// Trapping is the right failure mode here: these patterns are compile-time
    /// constants generated from the JS/Kotlin sources, so a compile failure means
    /// the table itself is broken. Returning an optional would let the router
    /// silently run with a missing rule -- and a missing `no_normal_breathing`
    /// rule is a session where CPR never starts.
    static func compile(_ pattern: String, ignoreCase: Bool) -> NSRegularExpression {
        do {
            return try NSRegularExpression(
                pattern: pattern,
                options: ignoreCase ? [.caseInsensitive] : []
            )
        } catch {
            fatalError("FirstAidRouting: pattern failed to compile -- \(pattern): \(error)")
        }
    }
}

extension NSRegularExpression {
    /// Whether the pattern matches anywhere in `text`.
    ///
    /// The equivalent of JS `RegExp.prototype.test` and Kotlin
    /// `Regex.containsMatchIn`: unanchored, first match wins, no capture output.
    ///
    /// The range is built from the UTF-16 view because that is the unit
    /// `NSRegularExpression` counts in, the same unit `String.jsLength` reports and
    /// JS `.length` uses. Building it from `String.count` would truncate the search
    /// range on any input containing a surrogate pair or combining sequence.
    func matches(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: text.utf16.count)
        return firstMatch(in: text, options: [], range: range) != nil
    }
}

extension String {
    /// `text.replace(/\s+/g, "")` as used by the compact-form guards.
    var whitespaceStripped: String {
        // Matches the JS \s class rather than Unicode whitespace generally: JS \s
        // includes U+FEFF, ICU's \s does not.
        String(unicodeScalars.filter { !Self.jsWhitespace.contains($0) })
    }

    private static let jsWhitespace: Set<Unicode.Scalar> = {
        var scalars: Set<Unicode.Scalar> = [
            " ", "\t", "\n", "\u{000B}", "\u{000C}", "\r",
            "\u{00A0}", "\u{1680}", "\u{2028}", "\u{2029}",
            "\u{202F}", "\u{205F}", "\u{3000}", "\u{FEFF}",
        ]
        for value in 0x2000...0x200A {
            scalars.insert(Unicode.Scalar(value)!)
        }
        return scalars
    }()
}
