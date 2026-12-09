import Foundation
import FirstAidDomain

/// Builds a `KnowledgeBase` from the JSON files under `Resources/knowledge`.
///
/// Port of the `load()` function in `src/knowledge/knowledgeBase.js`, with the same
/// table construction: per-stage intents unioned with global + special, de-duplicated
/// while preserving first-seen order (the Node core's `uniqueStrings` uses a Set over
/// an array, which preserves insertion order -- Swift needs this done explicitly).
public enum KnowledgeBaseLoader {

    public enum LoadError: Error, CustomStringConvertible {
        case resourceMissing(String)
        case malformedJSON(String, underlying: Error)

        public var description: String {
            switch self {
            case .resourceMissing(let name):
                return "knowledge resource '\(name)' not found in bundle. Run scripts/ios/syncSharedAssets.sh."
            case .malformedJSON(let name, let underlying):
                return "knowledge resource '\(name)' is not valid JSON: \(underlying)"
            }
        }
    }

    /// The process-wide knowledge base.
    ///
    /// Eagerly decoded on first touch and trapped on failure, per the safety
    /// rationale on `KnowledgeBase`. Call `load(from:)` directly in tests to assert
    /// on error handling without tearing down the process.
    public static let shared: KnowledgeBase = {
        do {
            return try load()
        } catch {
            // Deliberate: an unusable knowledge base means the validator's intent
            // whitelist is unknown. Failing at launch is strictly better than
            // discovering a permissive validator during a resuscitation.
            fatalError("FirstAidCore: cannot load knowledge base -- \(error)")
        }
    }()

    /// The bundle holding the synced knowledge resources.
    ///
    /// `Bundle.module` is generated as internal, so it cannot appear in a public
    /// default argument -- hence this wrapper rather than `bundle: Bundle = .module`.
    public static var resourceBundle: Bundle { .module }

    public static func load() throws -> KnowledgeBase {
        try load(bundle: resourceBundle)
    }

    public static func load(bundle: Bundle) throws -> KnowledgeBase {
        let allowed = try readJSON(named: "allowed_intents", bundle: bundle)
        let phrases = try readJSON(named: "safety_phrases", bundle: bundle)
        let nluSlots = try readJSON(named: "nlu_slots", bundle: bundle)

        let specialIntents = uniqueStrings(
            allowed["special_intents"]?.arrayValue?.compactMap(\.stringValue)
                ?? ["defer_to_rule_feedback", "fallback_template"]
        )
        let globalIntents = uniqueStrings(
            allowed["global_intents"]?.arrayValue?.compactMap(\.stringValue) ?? []
        )

        var allowedIntentsByStage: [String: [String]] = [:]
        for (stage, intents) in allowed["gemma_intents_by_stage"]?.objectValue ?? [:] {
            let stageIntents = intents.arrayValue?.compactMap(\.stringValue) ?? []
            allowedIntentsByStage[stage] = uniqueStrings(stageIntents + globalIntents + specialIntents)
        }

        var scopeByStage: [String: KnowledgeBase.GemmaDecisionScope] = [:]
        for (stage, scope) in allowed["gemma_decision_scope"]?.objectValue ?? [:] {
            guard scope.objectValue != nil else { continue }
            scopeByStage[stage] = KnowledgeBase.GemmaDecisionScope(
                autonomy: uniqueStrings(scope["autonomy"]?.arrayValue?.compactMap(\.stringValue) ?? []),
                restricted: uniqueStrings(scope["restricted"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            )
        }

        let forbiddenIntents = uniqueStrings(
            (allowed["forbidden_intents"]?.arrayValue?.compactMap(\.stringValue) ?? [])
                + (nluSlots["forbidden_intents"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        )

        // forbidden_phrases is an array of { category, phrases: [...] } groups that
        // the Node core flattens; the validator only ever needs the flat list.
        let forbiddenPhrases = uniqueStrings(
            (phrases["forbidden_phrases"]?.arrayValue ?? []).flatMap { entry in
                entry["phrases"]?.arrayValue?.compactMap(\.stringValue) ?? []
            }
        )

        let version = allowed["knowledge_version"]?.stringValue
            ?? phrases["knowledge_version"]?.stringValue
            ?? "unknown"

        return KnowledgeBase(
            knowledgeVersion: version,
            globalIntents: globalIntents,
            specialIntents: specialIntents,
            allowedIntentsByStage: allowedIntentsByStage,
            forbiddenIntents: forbiddenIntents,
            gemmaDecisionScopeByStage: scopeByStage,
            safetyPhrasesByStage: buildSafetyPhrasesByStage(phrases["allowed_phrases"]),
            forbiddenPhrases: forbiddenPhrases,
            validatorRules: allowed["validator_rules"] ?? phrases["validator_rules"] ?? .object([:]),
            nluSlots: nluSlots,
            nluConfidenceFloors: normalizeConfidenceFloors(nluSlots["confidence"]),
            nluStageConfigs: nluSlots["stages"]?.objectValue ?? [:],
            nluEscalationMarkers: normalizeMarkerMap(nluSlots["escalation_markers"])
        )
    }

    // MARK: - Helpers

    private static func readJSON(named name: String, bundle: Bundle) throws -> JSONValue {
        // Resources are declared with .copy, so the directory structure is preserved
        // and the file lives under knowledge/ inside the bundle.
        let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "knowledge")
            ?? bundle.url(forResource: name, withExtension: "json")
        guard let url else { throw LoadError.resourceMissing("\(name).json") }

        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw LoadError.malformedJSON("\(name).json", underlying: error)
        }
    }

    /// De-duplicates while preserving first-seen order, matching `uniqueStrings`.
    /// Order is observable: it determines iteration order in generated output.
    static func uniqueStrings(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values where !value.isEmpty && seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }

    /// Inverts the phrase list into a stage -> phrases map. The JSON is authored as
    /// one entry per phrase carrying the stages it is valid in.
    static func buildSafetyPhrasesByStage(_ allowedPhrases: JSONValue?) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for phrase in allowedPhrases?.arrayValue ?? [] {
            guard let text = phrase["text"]?.stringValue else { continue }
            for stage in phrase["stages"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
                result[stage, default: []].append(text)
            }
        }
        return result.mapValues(uniqueStrings)
    }

    static func normalizeConfidenceFloors(_ raw: JSONValue?) -> [String: Double] {
        var result: [String: Double] = [:]
        for (key, value) in raw?.objectValue ?? [:] {
            guard let number = value.doubleValue else { continue }
            result[key] = number
        }
        return result
    }

    static func normalizeMarkerMap(_ raw: JSONValue?) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (key, value) in raw?.objectValue ?? [:] {
            result[key] = uniqueStrings(value.arrayValue?.compactMap(\.stringValue) ?? [])
        }
        return result
    }
}
