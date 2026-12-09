import Foundation

/// Shared multi-stage Chinese corpus used by unit tests and the real-device
/// Gemma suite. Loading is fail-closed so quality metrics cannot silently omit
/// a malformed stage or score a label outside the audited policy.
public struct GemmaStageNluCorpus: Sendable, Equatable {
    public static let supportedSchemaVersion = "gemma_stage_nlu_corpus.v1"

    public struct Case: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let stage: String
        public let transcript: String
        public let expectedLabel: String
        public let expectedDisposition: GemmaStageNluPolicy.Disposition?
        public let category: String

        enum CodingKeys: String, CodingKey {
            case id, stage, transcript, category
            case expectedLabel = "expected_label"
            case expectedDisposition = "expected_disposition"
        }
    }

    public enum LoadError: Error, Sendable, Equatable, CustomStringConvertible {
        case resourceMissing
        case malformedJSON
        case invalidSchema(String)
        case duplicateID(String)
        case unknownStage(String)
        case tooFewCases(stage: String, count: Int)
        case emptyTranscript(String)
        case labelNotAllowed(id: String, label: String)
        case dispositionMismatch(String)

        public var description: String {
            switch self {
            case .resourceMissing: return "missing gemma_stage_nlu_corpus.json"
            case .malformedJSON: return "malformed gemma_stage_nlu_corpus.json"
            case .invalidSchema(let value): return "invalid corpus schema: \(value)"
            case .duplicateID(let id): return "duplicate corpus id: \(id)"
            case .unknownStage(let stage): return "unknown corpus stage: \(stage)"
            case .tooFewCases(let stage, let count): return "\(stage) has only \(count) cases"
            case .emptyTranscript(let id): return "empty transcript: \(id)"
            case .labelNotAllowed(let id, let label): return "\(id) uses disallowed label \(label)"
            case .dispositionMismatch(let id): return "disposition does not match policy: \(id)"
            }
        }
    }

    public let schemaVersion: String
    public let language: String
    public let cases: [Case]

    private struct WireCorpus: Decodable {
        let schemaVersion: String
        let language: String
        let cases: [Case]

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case language, cases
        }
    }

    public static func loadBundled() throws -> GemmaStageNluCorpus {
        try loadBundled(policy: GemmaStageNluPolicy.loadBundled())
    }

    public static func loadBundled(
        policy: GemmaStageNluPolicy
    ) throws -> GemmaStageNluCorpus {
        let bundle = Bundle.module
        let url = bundle.url(
            forResource: "gemma_stage_nlu_corpus",
            withExtension: "json",
            subdirectory: "knowledge"
        ) ?? bundle.url(forResource: "gemma_stage_nlu_corpus", withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url) else {
            throw LoadError.resourceMissing
        }
        return try load(data: data, policy: policy)
    }

    public static func load(
        data: Data,
        policy: GemmaStageNluPolicy
    ) throws -> GemmaStageNluCorpus {
        let wire: WireCorpus
        do {
            wire = try JSONDecoder().decode(WireCorpus.self, from: data)
        } catch {
            throw LoadError.malformedJSON
        }
        guard wire.schemaVersion == supportedSchemaVersion else {
            throw LoadError.invalidSchema(wire.schemaVersion)
        }

        var ids = Set<String>()
        var counts: [String: Int] = [:]
        for item in wire.cases {
            guard ids.insert(item.id).inserted else { throw LoadError.duplicateID(item.id) }
            guard GemmaStageNluPolicy.requiredStages.contains(item.stage) else {
                throw LoadError.unknownStage(item.stage)
            }
            guard !item.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LoadError.emptyTranscript(item.id)
            }
            counts[item.stage, default: 0] += 1

            if item.expectedLabel == policy.noMatchLabel {
                guard item.expectedDisposition == nil else {
                    throw LoadError.dispositionMismatch(item.id)
                }
            } else {
                guard let rule = policy.intent(label: item.expectedLabel, stage: item.stage) else {
                    throw LoadError.labelNotAllowed(id: item.id, label: item.expectedLabel)
                }
                guard rule.disposition == item.expectedDisposition else {
                    throw LoadError.dispositionMismatch(item.id)
                }
            }
        }
        for stage in GemmaStageNluPolicy.requiredStages {
            let count = counts[stage, default: 0]
            guard count >= 20 else { throw LoadError.tooFewCases(stage: stage, count: count) }
        }
        return GemmaStageNluCorpus(
            schemaVersion: wire.schemaVersion,
            language: wire.language,
            cases: wire.cases
        )
    }
}
