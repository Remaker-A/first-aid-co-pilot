import Foundation

/// Audited, per-stage closed-set policy for on-device Gemma NLU.
///
/// The policy and `nlu_slots.json` are decoded together. Any malformed stage or
/// label mismatch rejects the complete table, so the caller can disable model
/// NLU instead of running with a partially trusted allow-list.
public struct GemmaStageNluPolicy: Sendable, Equatable {
    public static let supportedSchemaVersion = "gemma_stage_nlu_policy.v1"
    public static let requiredStages: Set<String> = [
        "S1_SCENE_SAFE",
        "S2_CHECK_RESPONSE",
        "S3_CHECK_BREATHING",
        "S5_CALL_EMERGENCY",
        "S6_CPR_READY",
        "S7_CPR_LOOP",
        "S8_ASSISTANCE",
    ]

    public enum Disposition: String, Codable, Sendable, Equatable {
        case direct
        case confirm
        case clarify
    }

    public struct IntentRule: Codable, Sendable, Equatable {
        public let label: String
        public let description: String
        public let disposition: Disposition
    }

    public struct StagePolicy: Codable, Sendable, Equatable {
        public let enabled: Bool
        public let promptFocus: String
        public let intents: [IntentRule]

        enum CodingKeys: String, CodingKey {
            case enabled
            case promptFocus = "prompt_focus"
            case intents
        }

        public var allowedLabels: [String] { intents.map(\.label) }
    }

    public enum LoadError: Error, Sendable, Equatable, CustomStringConvertible {
        case resourceMissing(String)
        case malformedJSON(String)
        case invalidSchema(String)
        case invalidNoMatchLabel(String)
        case invalidConfirmationTTL(Int)
        case missingStage(String)
        case unexpectedStage(String)
        case disabledStage(String)
        case emptyPromptFocus(String)
        case duplicateLabel(stage: String, label: String)
        case reservedLabel(stage: String)
        case labelNotAllowed(stage: String, label: String)

        public var description: String {
            switch self {
            case .resourceMissing(let name): return "missing resource: \(name)"
            case .malformedJSON(let name): return "malformed JSON: \(name)"
            case .invalidSchema(let value): return "invalid schema: \(value)"
            case .invalidNoMatchLabel(let value): return "invalid no-match label: \(value)"
            case .invalidConfirmationTTL(let value): return "invalid confirmation TTL: \(value)"
            case .missingStage(let stage): return "missing required stage: \(stage)"
            case .unexpectedStage(let stage): return "unexpected stage: \(stage)"
            case .disabledStage(let stage): return "required stage is disabled: \(stage)"
            case .emptyPromptFocus(let stage): return "empty prompt focus: \(stage)"
            case .duplicateLabel(let stage, let label): return "duplicate label \(label) in \(stage)"
            case .reservedLabel(let stage): return "reserved none label used in \(stage)"
            case .labelNotAllowed(let stage, let label): return "label \(label) is not allowed in \(stage)"
            }
        }
    }

    public let schemaVersion: String
    public let noMatchLabel: String
    public let confirmationTTLms: Int
    public let stages: [String: StagePolicy]

    private struct WirePolicy: Decodable {
        let schemaVersion: String
        let noMatchLabel: String
        let confirmationTTLms: Int
        let stages: [String: StagePolicy]

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case noMatchLabel = "no_match_label"
            case confirmationTTLms = "confirmation_ttl_ms"
            case stages
        }
    }

    private struct NluSlots: Decodable {
        struct Stage: Decodable {
            let allowedIntents: [String]

            enum CodingKeys: String, CodingKey {
                case allowedIntents = "allowed_intents"
            }
        }

        let stages: [String: Stage]
    }

    public static func loadBundled() throws -> GemmaStageNluPolicy {
        try loadBundled(bundle: .module)
    }

    static func loadBundled(bundle: Bundle) throws -> GemmaStageNluPolicy {
        let policy = try resourceData(named: "gemma_stage_nlu_policy", bundle: bundle)
        let slots = try resourceData(named: "nlu_slots", bundle: bundle)
        return try load(policyData: policy, nluSlotsData: slots)
    }

    public static func load(
        policyData: Data,
        nluSlotsData: Data
    ) throws -> GemmaStageNluPolicy {
        let wire: WirePolicy
        let slots: NluSlots
        do {
            wire = try JSONDecoder().decode(WirePolicy.self, from: policyData)
        } catch {
            throw LoadError.malformedJSON("gemma_stage_nlu_policy.json")
        }
        do {
            slots = try JSONDecoder().decode(NluSlots.self, from: nluSlotsData)
        } catch {
            throw LoadError.malformedJSON("nlu_slots.json")
        }

        guard wire.schemaVersion == supportedSchemaVersion else {
            throw LoadError.invalidSchema(wire.schemaVersion)
        }
        guard wire.noMatchLabel == "none" else {
            throw LoadError.invalidNoMatchLabel(wire.noMatchLabel)
        }
        guard wire.confirmationTTLms == 8_000 else {
            throw LoadError.invalidConfirmationTTL(wire.confirmationTTLms)
        }

        for required in requiredStages where wire.stages[required] == nil {
            throw LoadError.missingStage(required)
        }
        for stage in wire.stages.keys where !requiredStages.contains(stage) {
            throw LoadError.unexpectedStage(stage)
        }

        for (stageName, stage) in wire.stages {
            guard stage.enabled else { throw LoadError.disabledStage(stageName) }
            guard !stage.promptFocus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LoadError.emptyPromptFocus(stageName)
            }
            let allowed = Set(slots.stages[stageName]?.allowedIntents ?? [])
            var labels = Set<String>()
            for intent in stage.intents {
                guard intent.label != wire.noMatchLabel else {
                    throw LoadError.reservedLabel(stage: stageName)
                }
                guard labels.insert(intent.label).inserted else {
                    throw LoadError.duplicateLabel(stage: stageName, label: intent.label)
                }
                guard allowed.contains(intent.label) else {
                    throw LoadError.labelNotAllowed(stage: stageName, label: intent.label)
                }
            }
        }

        return GemmaStageNluPolicy(
            schemaVersion: wire.schemaVersion,
            noMatchLabel: wire.noMatchLabel,
            confirmationTTLms: wire.confirmationTTLms,
            stages: wire.stages
        )
    }

    public func stage(named stage: String) -> StagePolicy? {
        stages[stage]
    }

    public func intent(label: String, stage: String) -> IntentRule? {
        stages[stage]?.intents.first { $0.label == label }
    }

    private static func resourceData(named name: String, bundle: Bundle) throws -> Data {
        let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "knowledge")
            ?? bundle.url(forResource: name, withExtension: "json")
        guard let url else { throw LoadError.resourceMissing("\(name).json") }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw LoadError.resourceMissing("\(name).json")
        }
    }
}
