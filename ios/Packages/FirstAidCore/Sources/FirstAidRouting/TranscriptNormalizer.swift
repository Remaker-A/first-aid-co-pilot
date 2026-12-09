import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// L0 of the paraphrase-recovery stack: rewrite colloquial Chinese into the
/// written forms the regex table already knows, and detect utterances that read
/// like assertions but are not.
///
/// Loaded from `knowledge/transcript_normalization.json`; the reference
/// implementation the rule table was tuned against is
/// `scripts/parity/l0Normalizer.mjs`.
///
/// ## Two jobs, and the second is the more important one
///
/// The rewrites are the obvious half: `没什么反应` is `没有反应` with a colloquial
/// quantifier, `看不见` is `看不到`, `对不对` is `对吗`. The regex table enumerates
/// surface forms by hand, so each of these misses, and a miss is silence -- the
/// stage does not change, the state machine re-emits the same line, and
/// `ThrottleChecker.isRepeatTts` blanks it as a repeat.
///
/// The guards are the half that turned out to matter more. The same literal
/// substring matching that loses 「他好像没什么反应」 also *accepts* 「怎么算没有正常
/// 呼吸」 as a CPR trigger, 「我忘了打120」 as a placed call, and 「我以为他动了其实
/// 没有」 as return of spontaneous circulation. The existing defences are narrow by
/// construction: `isResponseCheckQuestion` covers only the 「有没有反应」 family, and
/// the polar-question / uncertainty / contrastive triple applies to exactly one
/// intent (`no_normal_breathing`, per `HIGH_RISK_BREATHING_INTENTS`). These eight
/// guards generalise that idea to sentence *mood*, and `IntentRiskClasses` decides
/// who they apply to -- never to `ask_*`, since a question being interrogative is
/// not a reason to discard it.
///
/// ## Ordering contract
///
/// 1. strip fillers
/// 2. evaluate guards on the **filler-stripped original**
/// 3. apply rewrites in authored array order
///
/// Step 2 must not see the rewritten text: `呼吸停了` becomes `没有呼吸`, and a
/// guard looking at that has lost the evidence that the sentence ended in 「吗」.
public struct TranscriptNormalizer: Sendable {

    /// What L0 concluded about one utterance.
    public struct Result: Equatable, Sendable {
        public let original: String
        /// Fillers removed. What the guards were evaluated against.
        public let stripped: String
        /// Fed to the classifier. Never logged as the user's words, never reduced.
        public let normalized: String
        /// Ids of the rewrite rules that changed something, in application order.
        public let rewritesApplied: [String]
        /// Names of the guards that fired.
        public let guardsFired: [String]
        /// An uncertainty marker from `nlu_slots.json` is present.
        public let hedged: Bool

        /// Whether the normalised form is worth a second classification pass.
        public var isRewritten: Bool { normalized != original }
    }

    struct Rewrite {
        let id: String
        let regex: NSRegularExpression
        /// nil when the rule uses `map` instead of a template.
        let template: String?
        let map: [String: String]
        let repeatUntilStable: Bool
        let maxPasses: Int
    }

    struct Guards {
        /// name -> patterns, any of which fires the guard.
        let patterned: [(name: String, patterns: [NSRegularExpression])]
        /// `temporal_contrast` needs a past marker AND a present marker. One
        /// alone must not fire: a bare 「又」 is the core ROSC marker
        /// (「他又喘气了」) and blocking that would cost a life.
        let temporalPast: [String]
        let temporalPresent: [String]
    }

    private let fillers: [String]
    private let rewrites: [Rewrite]
    private let guards: Guards
    private let hedgeMarkers: [String]

    public static let shared = TranscriptNormalizer()

    public init() {
        self.init(
            raw: Self.loadRaw(),
            hedgeMarkers: KnowledgeBaseLoader.shared.nluEscalationMarkers["uncertain"] ?? []
        )
    }

    init(raw: JSONValue?, hedgeMarkers: [String]) {
        self.hedgeMarkers = hedgeMarkers
        guard let raw, raw.objectValue != nil else {
            self.fillers = []
            self.rewrites = []
            self.guards = Guards(patterned: [], temporalPast: [], temporalPresent: [])
            return
        }

        self.fillers = (raw["fillers"]?.arrayValue ?? []).compactMap(\.stringValue)

        self.rewrites = (raw["rewrites"]?.arrayValue ?? []).compactMap { entry in
            guard let id = entry["id"]?.stringValue,
                  let pattern = entry["from"]?.stringValue,
                  // Trapping would be wrong here: this table is data, editable
                  // without a rebuild, and losing it degrades to today's
                  // behaviour. Skip the broken rule, keep the rest.
                  let regex = try? NSRegularExpression(pattern: pattern)
            else { return nil }
            let to = entry["to"]?.stringValue
            var map: [String: String] = [:]
            for (key, value) in entry["map"]?.objectValue ?? [:] {
                if let replacement = value.stringValue { map[key] = replacement }
            }
            return Rewrite(
                id: id,
                regex: regex,
                template: to == "@map" ? nil : to,
                map: map,
                repeatUntilStable: entry["repeat_until_stable"]?.boolValue == true,
                maxPasses: entry["max_passes"]?.intValue ?? 3
            )
        }

        let rawGuards = raw["nonassertive_guards"]?.objectValue ?? [:]
        var patterned: [(name: String, patterns: [NSRegularExpression])] = []
        // Sorted for a reproducible `guardsFired` order; membership is what the
        // caller acts on, but a stable order makes the diagnostic log diffable.
        for name in rawGuards.keys.sorted() where name != "description" && name != "temporal_contrast" {
            let patterns = (rawGuards[name]?["patterns"]?.arrayValue ?? [])
                .compactMap(\.stringValue)
                .compactMap { try? NSRegularExpression(pattern: $0) }
            if !patterns.isEmpty { patterned.append((name, patterns)) }
        }
        let contrast = rawGuards["temporal_contrast"]
        self.guards = Guards(
            patterned: patterned,
            temporalPast: (contrast?["past"]?.arrayValue ?? []).compactMap(\.stringValue),
            temporalPresent: (contrast?["present"]?.arrayValue ?? []).compactMap(\.stringValue)
        )
    }

    /// Whether the table loaded. False makes `run` a pass-through, so the resolver
    /// behaves exactly as it did before this layer existed.
    public var isAvailable: Bool { !rewrites.isEmpty || !guards.patterned.isEmpty }

    // MARK: - Entry point

    public func run(_ transcript: String) -> Result {
        let original = transcript.jsTrimmed
        let stripped = stripFillers(original)
        let guardsFired = evaluateGuards(stripped)
        let (normalized, applied) = applyRewrites(stripped)
        return Result(
            original: original,
            stripped: stripped,
            normalized: normalized,
            rewritesApplied: applied,
            guardsFired: guardsFired,
            hedged: isHedged(stripped)
        )
    }

    // MARK: - Fillers

    func stripFillers(_ text: String) -> String {
        var out = text
        for filler in fillers {
            // Literal substring removal, not a pattern: the filler list is
            // authored as words and must stay free of escaping rules.
            out = out.replacingOccurrences(of: filler, with: "")
        }
        // A removed filler leaves its comma behind ("嗯，那个，除颤的东西" ->
        // "，，除颤的东西"), and a doubled comma breaks bigram adjacency for the
        // scorer as well as reading badly in the log.
        out = Self.commaRun.stringByReplacingMatches(
            in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "，"
        )
        out = Self.leadingSeparators.stringByReplacingMatches(
            in: out, range: NSRange(out.startIndex..., in: out), withTemplate: ""
        )
        // Matches `stripFillers` in scripts/parity/l0Normalizer.mjs, which is the
        // oracle the rule table was measured against. Rarely load-bearing for CJK,
        // but a run of spaces left by a removed filler would otherwise break a
        // bigram the scorer needs.
        out = Self.whitespaceRun.stringByReplacingMatches(
            in: out, range: NSRange(out.startIndex..., in: out), withTemplate: " "
        )
        return out.jsTrimmed
    }

    private static let commaRun = RegexRule.compile("[，,]{2,}", ignoreCase: false)
    private static let leadingSeparators = RegexRule.compile("^[，,\\s]+", ignoreCase: false)
    private static let whitespaceRun = RegexRule.compile("\\s+", ignoreCase: false)

    // MARK: - Rewrites

    func applyRewrites(_ text: String) -> (String, [String]) {
        var out = text
        var applied: [String] = []
        for rule in rewrites {
            if rule.repeatUntilStable {
                var changedOnce = false
                for _ in 0..<max(1, rule.maxPasses) {
                    let next = apply(rule, to: out)
                    if next == out { break }
                    out = next
                    changedOnce = true
                }
                if changedOnce { applied.append(rule.id) }
                continue
            }
            let next = apply(rule, to: out)
            if next != out {
                out = next
                applied.append(rule.id)
            }
        }
        return (out, applied)
    }

    private func apply(_ rule: Rewrite, to text: String) -> String {
        let full = NSRange(text.startIndex..., in: text)
        if let template = rule.template {
            // NSRegularExpression templates use $1, matching the JSON's authored
            // form and the JS reference implementation.
            return rule.regex.stringByReplacingMatches(
                in: text, range: full, withTemplate: template
            )
        }
        // Map form: rewrite each whole match through the lookup table. Applied
        // back-to-front so earlier match ranges stay valid.
        var out = text
        let matches = rule.regex.matches(in: text, range: full)
        for match in matches.reversed() {
            guard let range = Range(match.range, in: out) else { continue }
            let matched = String(out[range])
            guard let replacement = rule.map[matched] else { continue }
            out.replaceSubrange(range, with: replacement)
        }
        return out
    }

    // MARK: - Guards

    func evaluateGuards(_ text: String) -> [String] {
        var fired: [String] = []
        for guardEntry in guards.patterned
        where guardEntry.patterns.contains(where: { $0.matches(text) }) {
            fired.append(guardEntry.name)
        }
        let past = guards.temporalPast.contains { text.contains($0) }
        let present = guards.temporalPresent.contains { text.contains($0) }
        if past && present { fired.append("temporal_contrast") }
        return fired
    }

    func isHedged(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return hedgeMarkers.contains { !$0.isEmpty && lowered.contains($0.lowercased()) }
    }

    // MARK: - Loading

    static func loadRaw() -> JSONValue? {
        let bundle = KnowledgeBaseLoader.resourceBundle
        let url = bundle.url(
            forResource: "transcript_normalization", withExtension: "json", subdirectory: "knowledge"
        ) ?? bundle.url(forResource: "transcript_normalization", withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
