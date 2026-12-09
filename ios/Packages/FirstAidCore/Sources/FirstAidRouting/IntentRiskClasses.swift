import Foundation
import FirstAidDomain
import FirstAidKnowledge

/// How costly it is to get each intent *wrong*, loaded from
/// `knowledge/intent_risk_classes.json`.
///
/// Two layers read it and they must agree, which is why it is one table rather
/// than two constants:
///
/// - `TranscriptNormalizer`'s non-assertive guards decide **whether an intent may
///   be committed at all** for an utterance that was a question, a condition, a
///   self-correction, and so on.
/// - `StageAnswerScorer` decides **which threshold** a fuzzy candidate must clear.
///
/// The asymmetry the table encodes: widening recall in a resuscitation is only
/// dangerous in two directions -- compressing someone who is breathing, and
/// stopping compressions on someone who is not. Everything else can be permissive.
/// `ask_*` intents are the extreme case: the worst outcome of a false positive is
/// one extra correct safety sentence, so they clear the lowest bar and the mood
/// guards do not apply to them at all (a question *is* interrogative).
public struct IntentRiskClasses: Sendable {

    /// One risk tier.
    public struct Spec: Sendable, Equatable {
        public let name: String
        /// Minimum `StageAnswerScorer` score to adopt an intent in this tier.
        public let threshold: Double
        /// Refuse the intent when the utterance carries an uncertainty marker.
        public let requiresNotHedged: Bool
        /// Refuse the intent when any non-assertive guard fired.
        public let blockedByNonassertiveGuards: Bool
    }

    /// Why an intent was refused. Surfaced so the live log can say something
    /// truthful about a turn that produced no fact.
    public enum Refusal: Equatable, Sendable {
        case guardFired(String)
        case hedged
        case belowThreshold(Double)
    }

    private struct Entry {
        let spec: Spec
        let intents: Set<String>
        let patterns: [NSRegularExpression]
    }

    private let entries: [Entry]
    private let defaultSpec: Spec?

    /// `phonetic_intents.json`'s posture, deliberately: a missing or malformed
    /// file disables the layers that read it rather than trapping. Both callers
    /// are *additions* to the deterministic path, so losing the table degrades to
    /// today's behaviour -- unlike `KnowledgeBase`, whose absence would silently
    /// widen what the validator permits.
    public static let shared = IntentRiskClasses()

    public init() {
        self.init(raw: Self.loadRaw())
    }

    init(raw: JSONValue?) {
        guard let raw, raw.objectValue != nil else {
            self.entries = []
            self.defaultSpec = nil
            return
        }

        let classes = raw["classes"]?.objectValue ?? [:]
        // Authored order, because `intent_patterns` fallback matching is
        // order-sensitive and a Swift dictionary is not ordered. Any class present
        // in the file but missing from `class_order` is appended (sorted) rather
        // than dropped, so a half-edited file still loads.
        let declared = (raw["class_order"]?.arrayValue ?? []).compactMap(\.stringValue)
        let order = declared + classes.keys.filter { !declared.contains($0) }.sorted()

        var entries: [Entry] = []
        var seen = Set<String>()
        var collisions: [String] = []
        for name in order {
            guard let spec = classes[name], spec.objectValue != nil else { continue }
            let intents = Set((spec["intents"]?.arrayValue ?? []).compactMap(\.stringValue))
            for intent in intents.sorted() where !seen.insert(intent).inserted {
                collisions.append(intent)
            }
            entries.append(
                Entry(
                    spec: Spec(
                        name: name,
                        threshold: spec["threshold"]?.doubleValue ?? 1,
                        requiresNotHedged: spec["requires_not_hedged"]?.boolValue ?? true,
                        blockedByNonassertiveGuards:
                            spec["blocked_by_nonassertive_guards"]?.boolValue ?? true
                    ),
                    intents: intents,
                    patterns: (spec["intent_patterns"]?.arrayValue ?? [])
                        .compactMap(\.stringValue)
                        .compactMap { try? NSRegularExpression(pattern: $0) }
                )
            )
        }

        // An intent in two tiers means the file cannot answer "how dangerous is
        // this", and the answer would depend on dictionary iteration order. Fail
        // closed: disable the table so both callers decline rather than pick.
        if !collisions.isEmpty {
            assertionFailure(
                "intent_risk_classes.json: \(collisions.joined(separator: ", ")) appears in more than one class"
            )
            self.entries = []
            self.defaultSpec = nil
            return
        }

        self.entries = entries
        let defaultName = raw["default_class"]?.stringValue
        self.defaultSpec = entries.first { $0.spec.name == defaultName }?.spec
    }

    /// Whether the table loaded. False disables both consumers.
    public var isAvailable: Bool { !entries.isEmpty }

    /// The tier `intent` belongs to: explicit membership first, then the pattern
    /// fallback (`^ask_[a-z0-9_]+$`), then `default_class`.
    public func spec(for intent: Intent?) -> Spec? {
        guard let raw = intent?.rawValue, !raw.isEmpty else { return nil }
        for entry in entries where entry.intents.contains(raw) { return entry.spec }
        for entry in entries {
            let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            if entry.patterns.contains(where: { $0.firstMatch(in: raw, range: range) != nil }) {
                return entry.spec
            }
        }
        return defaultSpec
    }

    /// Whether `intent` may be committed for an utterance with this mood.
    ///
    /// Called on the *deterministic* result too, not just on fuzzy candidates:
    /// "怎么算没有正常呼吸" reaches `no_normal_breathing` through the plain regex
    /// table today, and the regex has no idea it was a question.
    public func refusal(
        for intent: Intent?, guardsFired: [String], hedged: Bool
    ) -> Refusal? {
        guard let spec = spec(for: intent) else { return nil }
        if spec.blockedByNonassertiveGuards, let first = guardsFired.first {
            return .guardFired(first)
        }
        if spec.requiresNotHedged, hedged { return .hedged }
        return nil
    }

    // MARK: - Loading

    static func loadRaw() -> JSONValue? {
        let bundle = KnowledgeBaseLoader.resourceBundle
        let url = bundle.url(
            forResource: "intent_risk_classes", withExtension: "json", subdirectory: "knowledge"
        ) ?? bundle.url(forResource: "intent_risk_classes", withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
