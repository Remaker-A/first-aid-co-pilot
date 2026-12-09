import Foundation

/// Port of `stripCodeFence` and `extractFirstJsonObject` from
/// `src/gemma/responseParser.js` (lines 105-153, 256-261).
///
/// The rest of `responseParser.js` (patch normalisation, corrupt-text detection,
/// the higher-level `parseGemmaResponse`) is intentionally OUT OF SCOPE for the
/// S9 handover-narrative port: `HandoverNarrativePrompt.parseHandoverNarrativeResponse`
/// needs only these two helpers to pull the first JSON object out of a model reply.
public enum ResponseParser {

    /// Strips a single pair of leading/trailing markdown code fences
    /// (` ```json ... ``` ` or ` ``` ... ``` `), matching JS
    /// `src/gemma/responseParser.js:256-261`.
    ///
    /// Mirrors the JS regex pair exactly:
    ///   - leading: `/^```(?:json)?\s*/i`
    ///   - trailing: `/\s*```$/i`
    /// followed by `.trim()`.
    public static func stripCodeFence(_ text: String) -> String {
        // Leading fence: optional "json" suffix, any whitespace.
        // NSRegularExpression anchors to the start; case-insensitive.
        var result = text
        if let regex = try? NSRegularExpression(
            pattern: "^```(?:json)?\\s*", options: [.caseInsensitive]
        ) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            if let match = regex.firstMatch(in: result, range: range),
               let r = Range(match.range, in: result) {
                result.removeSubrange(r)
            }
        }
        // Trailing fence: any whitespace then ```.
        if let regex = try? NSRegularExpression(
            pattern: "\\s*```$", options: [.caseInsensitive]
        ) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            if let match = regex.firstMatch(in: result, range: range),
               let r = Range(match.range, in: result) {
                result.removeSubrange(r)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Finds the first balanced `{ ... }` JSON object in `text`, returning the
    /// substring (including the braces) or nil if none is found. Matches JS
    /// `src/gemma/responseParser.js:105-153` exactly:
    ///   - trims, strips a code fence, finds the first `{`,
    ///   - scans with a string/escape-aware brace counter,
    ///   - returns the slice from the first `{` to the matching `}` inclusive.
    public static func extractFirstJsonObject(_ text: String?) -> String? {
        guard let text else { return nil }
        let stripped = stripCodeFence(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let start = stripped.firstIndex(of: "{") else { return nil }

        var depth = 0
        var inString = false
        var escaped = false

        var index = start
        while index < stripped.endIndex {
            let char = stripped[index]

            if escaped {
                escaped = false
                index = stripped.index(after: index)
                continue
            }

            if char == "\\" {
                escaped = true
                index = stripped.index(after: index)
                continue
            }

            if char == "\"" {
                inString.toggle()
                index = stripped.index(after: index)
                continue
            }

            if inString {
                index = stripped.index(after: index)
                continue
            }

            if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 {
                    let end = stripped.index(after: index)
                    return String(stripped[start..<end])
                }
            }
            index = stripped.index(after: index)
        }

        return nil
    }
}
