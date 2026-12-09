import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// Pinyin fuzzy matcher, ported from `src/voice/phoneticIntent.js`.
///
/// A conservative safety net, not a second classifier. The fast regex table
/// enumerates homophones by hand for the closed-set critical questions; when
/// SenseVoice mishears a variant outside that enumeration -- the documented case is
/// "\u{9664}\u{98A4}\u{4EEA}" heard as "\u{51FA}\u{5DEE}\u{79FB}", where "\u{79FB}" is
/// not in the regex's character class -- the turn slides into an open-question ack
/// instead of the fixed AED safety answer.
///
/// Three properties keep it safe, all enforced here rather than only at the call
/// site: it runs only when the regex missed, only in CPR-live stages, and only for
/// a closed set of question intents. It never produces an observation fact
/// (breathing, responsiveness) -- those still go through the NLU guards.
public struct PhoneticIntentMatcher: Sendable {

    public struct Match: Equatable, Sendable {
        public let intent: Intent
        public let score: Double
        public let keywordCost: Double
    }

    struct Config: Sendable {
        var stages: [String]
        var maxKeywordCost: Double
        var maxTriggerCost: Double
        var minScore: Double
        var minKeywordSyllables: Int
        var maxSyllableCost: Double
        var initialWeight: Double
        var finalWeight: Double
        var confusableInitials: Set<String>
        var confusableFinals: Set<String>
        var pinyin: [Character: String]
        var intents: [IntentEntry]
    }

    struct IntentEntry: Sendable {
        let intent: Intent
        let requireTrigger: Bool
        /// Pre-syllabified so the inner loop never re-walks the pinyin table.
        let keywords: [[String]]
        let triggers: [[String]]
    }

    /// The `DEFAULTS` object. Used per-field when the JSON omits or zeroes a value:
    /// `positiveNumber` rejects zero and negatives, so a bad config degrades to the
    /// tuned defaults rather than to a matcher that accepts everything at cost 0.
    enum Defaults {
        static let maxKeywordCost = 0.2
        static let maxTriggerCost = 0.34
        static let minScore = 0.7
        static let minKeywordSyllables = 2
        /// A single keyword syllable above this is a genuine mismatch (full cost 1),
        /// not a cheap substitution. Without it a long shared prefix carries a match:
        /// "\u{80FD}\u{4E0D}\u{80FD}\u{6551}" (can he be saved?) would resolve to
        /// "\u{80FD}\u{4E0D}\u{80FD}\u{505C}" (can I stop?) and answer a desperate
        /// question about survival with compression guidance.
        static let maxSyllableCost = 0.5
        static let initialWeight = 0.4
        static let finalWeight = 0.6
    }

    /// Two-letter initials must be tested before single-letter ones, or "zhang"
    /// splits as z + hang.
    static let initials2 = ["zh", "ch", "sh"]
    static let initials1 = Set("bpmfdtnlgkhjqxrzcsyw")

    let config: Config?

    /// Built from the bundled `phonetic_intents.json`.
    ///
    /// A missing or malformed config disables the matcher entirely (`config` nil,
    /// every `resolve` returns nil) rather than trapping. Unlike the knowledge base
    /// this is a pure *addition* to the regex path, so losing it makes the router
    /// no less safe than it was before the net existed -- exactly the JS behaviour.
    public static let shared = PhoneticIntentMatcher()

    public init() {
        self.config = Self.loadConfig()
    }

    init(config: Config?) {
        self.config = config
    }

    /// Port of `resolvePhoneticIntent`.
    ///
    /// `allowedStages` overrides the config's stage list for tests; nil uses the
    /// config, and an empty config list means no stage gating (the JS `length > 0`
    /// check).
    public func resolve(
        transcript: String,
        stage: AgentStage?,
        allowedStages: Set<AgentStage>? = nil
    ) -> Match? {
        guard let config else { return nil }
        if let stage {
            if let allowedStages {
                guard allowedStages.contains(stage) else { return nil }
            } else if !config.stages.isEmpty, !config.stages.contains(stage.rawValue) {
                return nil
            }
        }

        let text = transcript.jsTrimmed
        guard !text.isEmpty else { return nil }
        let textSyllables = Self.syllables(of: text, pinyin: config.pinyin)
        guard !textSyllables.isEmpty else { return nil }

        var best: Match?
        for entry in config.intents {
            guard let keyword = bestPhraseMatch(entry.keywords, in: textSyllables),
                  keyword <= config.maxKeywordCost else { continue }

            if entry.requireTrigger {
                guard let trigger = bestPhraseMatch(entry.triggers, in: textSyllables),
                      trigger <= config.maxTriggerCost else { continue }
            }

            let score = Self.clamp01(1 - keyword)
            guard score >= config.minScore else { continue }
            if best == nil || score > best!.score {
                best = Match(
                    intent: entry.intent,
                    score: Self.roundedTo4(score),
                    keywordCost: Self.roundedTo4(keyword)
                )
            }
        }
        return best
    }

    // MARK: - Matching

    /// Port of `bestPhraseMatch`. Returns the lowest cost across the phrase list,
    /// or nil if every phrase was too short to be trusted.
    func bestPhraseMatch(_ phrases: [[String]], in text: [String]) -> Double? {
        guard let config else { return nil }
        var best: Double?
        for phrase in phrases where phrase.count >= config.minKeywordSyllables {
            let cost = fuzzySubstringCost(pattern: phrase, text: text)
            if best == nil || cost < best! { best = cost }
        }
        return best
    }

    /// Minimum normalised edit distance of `pattern` against any contiguous run of
    /// `text` -- approximate substring search.
    ///
    /// Row 0 is all zeros so the match may begin anywhere for free; the answer is
    /// the minimum over the final row, so it may end anywhere too. Substitution
    /// uses the phonetic syllable cost, insert and delete cost 1, and the result is
    /// normalised by pattern length so thresholds compare across keyword lengths.
    func fuzzySubstringCost(pattern: [String], text: [String]) -> Double {
        guard let config else { return 1 }
        let n = pattern.count
        let m = text.count
        guard n > 0, m > 0 else { return 1 }

        var prev = [Double](repeating: 0, count: m + 1)
        var cur = [Double](repeating: 0, count: m + 1)
        for i in 1...n {
            cur[0] = Double(i)
            for j in 1...m {
                let raw = syllableCost(pattern[i - 1], text[j - 1])
                let sub = raw > config.maxSyllableCost ? 1 : raw
                cur[j] = min(prev[j - 1] + sub, prev[j] + 1, cur[j - 1] + 1)
            }
            swap(&prev, &cur)
        }
        return (prev.min() ?? 1) / Double(n)
    }

    /// Phonetic distance in [0, 1] between two toneless pinyin syllables.
    ///
    /// Non-pinyin tokens (unmapped CJK, latin, digits) only match themselves, so a
    /// character missing from the table degrades to a miss and never to a false
    /// positive.
    func syllableCost(_ a: String, _ b: String) -> Double {
        guard let config else { return 1 }
        if a == b { return 0 }
        guard Self.isPinyin(a), Self.isPinyin(b) else { return 1 }

        let sa = Self.splitPinyin(a)
        let sb = Self.splitPinyin(b)
        let initialSame = sa.initial == sb.initial
        let finalSame = sa.final == sb.final
        if initialSame && finalSame { return 0 }

        let initialCost = initialSame
            ? 0
            : Self.segmentDistance(sa.initial, sb.initial, confusable: config.confusableInitials)
        let finalCost = finalSame
            ? 0
            : Self.segmentDistance(sa.final, sb.final, confusable: config.confusableFinals)
        return Self.clamp01(config.initialWeight * initialCost + config.finalWeight * finalCost)
    }

    /// Confusable pairs are "near" (0.5); everything else is normalised Levenshtein.
    static func segmentDistance(_ a: String, _ b: String, confusable: Set<String>) -> Double {
        if a == b { return 0 }
        if confusable.contains(confusableKey(a, b)) { return 0.5 }
        return normalizedLevenshtein(a, b)
    }

    /// Order-independent key, matching the JS `a < b ? a\0b : b\0a`.
    static func confusableKey(_ a: String, _ b: String) -> String {
        // JS `<` on strings compares UTF-16 code units. These are ASCII pinyin
        // segments, so Swift's `<` agrees; the escape hatch is not needed here but
        // the ordering is what makes the key symmetric.
        a < b ? "\(a)\u{0000}\(b)" : "\(b)\u{0000}\(a)"
    }

    static func splitPinyin(_ syllable: String) -> (initial: String, final: String) {
        for initial in initials2 where syllable.hasPrefix(initial) {
            return (initial, String(syllable.dropFirst(initial.count)))
        }
        if let first = syllable.first, initials1.contains(first) {
            return (String(first), String(syllable.dropFirst()))
        }
        return ("", syllable)
    }

    /// Port of `toSyllables`: map each character through the pinyin table, lowercase
    /// latin passes through, unmapped CJK becomes a self-only token, digits and
    /// punctuation are dropped.
    static func syllables(of text: String, pinyin: [Character: String]) -> [String] {
        var out: [String] = []
        for ch in text {
            if ch.isWhitespace { continue }
            if let mapped = pinyin[ch] {
                out.append(mapped)
            } else if ch.isASCII, ch.isLetter {
                out.append(ch.lowercased())
            } else if isCjk(ch) {
                out.append(String(ch))
            }
        }
        return out
    }

    /// The JS `/[a-zA-Z]/` test: ASCII only, so a Latin-1 letter is not a syllable.
    static func isPinyin(_ token: String) -> Bool {
        !token.isEmpty && token.unicodeScalars.allSatisfy { $0.value >= 0x61 && $0.value <= 0x7A }
    }

    static func isCjk(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return scalar.value >= 0x4E00 && scalar.value <= 0x9FFF
    }

    static func normalizedLevenshtein(_ a: String, _ b: String) -> Double {
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 0 }
        return Double(levenshtein(a, b)) / Double(longest)
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let x = Array(a)
        let y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &cur)
        }
        return prev[y.count]
    }

    static func clamp01(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    /// `Number(value.toFixed(4))`: the JS rounds the reported score to 4 decimals so
    /// the value is stable across platforms. Reproduced because the fixtures compare
    /// it exactly.
    static func roundedTo4(_ value: Double) -> Double {
        (Double(String(format: "%.4f", value)) ?? value)
    }

    // MARK: - Config

    static func loadConfig() -> Config? {
        guard let url = KnowledgeBaseLoader.resourceBundle.url(
            forResource: "phonetic_intents", withExtension: "json", subdirectory: "knowledge"
        ) ?? KnowledgeBaseLoader.resourceBundle.url(
            forResource: "phonetic_intents", withExtension: "json"
        ),
        let data = try? Data(contentsOf: url),
        let raw = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return normalize(raw)
    }

    static func normalize(_ raw: JSONValue) -> Config? {
        guard raw.objectValue != nil else { return nil }
        let match = raw["match"] ?? .object([:])

        var pinyin: [Character: String] = [:]
        for (key, value) in raw["pinyin"]?.objectValue ?? [:] {
            guard key.count == 1, let ch = key.first, let mapped = value.stringValue else { continue }
            pinyin[ch] = mapped
        }

        let intents: [IntentEntry] = (raw["intents"]?.arrayValue ?? []).compactMap { entry in
            guard let name = entry["intent"]?.stringValue else { return nil }
            let keywords = stringArray(entry["keywords"]).map { syllables(of: $0, pinyin: pinyin) }
            guard !keywords.isEmpty else { return nil }
            return IntentEntry(
                intent: Intent(name),
                requireTrigger: entry["require_trigger"]?.boolValue == true,
                keywords: keywords,
                triggers: stringArray(entry["triggers"]).map { syllables(of: $0, pinyin: pinyin) }
            )
        }

        return Config(
            stages: stringArray(raw["stages"]),
            maxKeywordCost: positive(match["max_keyword_cost"], Defaults.maxKeywordCost),
            maxTriggerCost: positive(match["max_trigger_cost"], Defaults.maxTriggerCost),
            minScore: positive(match["min_score"], Defaults.minScore),
            minKeywordSyllables: Int(positive(
                match["min_keyword_syllables"], Double(Defaults.minKeywordSyllables)
            ).rounded(.down)),
            maxSyllableCost: positive(match["max_syllable_cost"], Defaults.maxSyllableCost),
            initialWeight: positive(match["initial_weight"], Defaults.initialWeight),
            finalWeight: positive(match["final_weight"], Defaults.finalWeight),
            confusableInitials: confusableSet(match["confusable_initials"]),
            confusableFinals: confusableSet(match["confusable_finals"]),
            pinyin: pinyin,
            intents: intents
        )
    }

    static func confusableSet(_ raw: JSONValue?) -> Set<String> {
        var set = Set<String>()
        for pair in raw?.arrayValue ?? [] {
            guard let items = pair.arrayValue, items.count == 2,
                  let a = items[0].stringValue?.jsTrimmed,
                  let b = items[1].stringValue?.jsTrimmed,
                  !a.isEmpty, !b.isEmpty, a != b else { continue }
            set.insert(confusableKey(a, b))
        }
        return set
    }

    static func stringArray(_ raw: JSONValue?) -> [String] {
        (raw?.arrayValue ?? []).compactMap { value in
            guard let text = value.stringValue?.jsTrimmed, !text.isEmpty else { return nil }
            return text
        }
    }

    /// `positiveNumber`: zero and negatives fall through to the default.
    static func positive(_ raw: JSONValue?, _ fallback: Double) -> Double {
        guard let value = raw?.doubleValue, value.isFinite, value > 0 else { return fallback }
        return value
    }
}
