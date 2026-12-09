import Foundation
@testable import FirstAidRouting
@testable import FirstAidDomain

/// Decoded view of the shared conformance corpus
/// (`conformance/cases/*.json`, generated from the real Node core by
/// `scripts/ios/genConformance.mjs`).
///
/// This is the **contract** the Swift port is held to. The Node runner
/// (`test/conformance.test.js`) replays every case back through the JS core, so
/// a change in `src/` without regeneration fails there immediately instead of
/// turning the corpus into a lie the Swift and Kotlin runners are measured
/// against. The Kotlin runner (`scripts/parity/runKotlinConformance.mjs`)
/// consumes the same files by parsing `LiveFastIntentRouter.kt` source.
///
/// Only the case kinds whose Swift port exists are decoded in full here:
/// `intent_routing`, `intent_alias`, `priority_ladder`. The other three
/// (`reduce_and_act`, `validate_action`, `dispatch_only`) need ActionValidator /
/// RuleFeedbackEngine / GuidanceDispatcher, which are Phase 2 ports; they are
/// counted and skipped with a reason rather than silently dropped.
///
/// Resource loading uses `#filePath` rather than `Bundle.module`, matching the
/// pattern in `FirstAidRoutingTests/RoutingFixtures.swift`: these tests only run
/// from a checkout under `swift test`, never from an installed bundle, and a
/// source-relative URL sidesteps the `.copy`-versus-`.process` subdirectory
/// ambiguity. The `resources: [.copy("Resources")]` declaration in `Package.swift`
/// is harmless either way.
struct ConformanceCorpus {

    // MARK: - Envelope

    struct Case: Decodable {
        let caseId: String
        let description: String
        let kind: String
        let schemaVersion: String
        let tags: [String]
        let volatileFields: [String]

        enum CodingKeys: String, CodingKey {
            case caseId = "case_id"
            case description
            case kind
            case schemaVersion = "schema_version"
            case tags
            case volatileFields = "volatile_fields"
        }
    }

    // MARK: - intent_routing

    struct IntentRoutingCase: Decodable {
        let caseId: String
        let input: Input
        let expected: Expected

        enum CodingKeys: String, CodingKey {
            case caseId = "case_id"
            case input
            case expected
        }

        struct Input: Decodable {
            let stage: String
            let transcript: String
        }

        struct Expected: Decodable {
            let classify: Classify
            let isResponseCheckQuestion: Bool
            let phonetic: Phonetic?
            let resolved: Resolved

            enum CodingKeys: String, CodingKey {
                case classify
                case isResponseCheckQuestion = "is_response_check_question"
                case phonetic
                case resolved
            }
        }

        struct Classify: Decodable {
            let intentRaw: String?
            let intentNormalized: String?
            let score: Double
            let candidates: [Candidate]

            enum CodingKeys: String, CodingKey {
                case intentRaw = "intent_raw"
                case intentNormalized = "intent_normalized"
                case score
                case candidates
            }
        }

        struct Candidate: Decodable {
            let intentRaw: String
            let intentNormalized: String
            let score: Double
            let ruleIndex: Int

            enum CodingKeys: String, CodingKey {
                case intentRaw = "intent_raw"
                case intentNormalized = "intent_normalized"
                case score
                case ruleIndex = "rule_index"
            }
        }

        struct Phonetic: Decodable {
            let intentRaw: String
            let intentNormalized: String
            let score: Double
            let keywordCost: Double

            enum CodingKeys: String, CodingKey {
                case intentRaw = "intent_raw"
                case intentNormalized = "intent_normalized"
                case score
                case keywordCost = "keyword_cost"
            }
        }

        struct Resolved: Decodable {
            let intentRaw: String?
            let intentNormalized: String?
            let source: String
            let confidence: Double
            let needsClarification: Bool
            let escalated: Bool
            let escalationReason: String?
            let slots: [String: Slot]

            enum CodingKeys: String, CodingKey {
                case intentRaw = "intent_raw"
                case intentNormalized = "intent_normalized"
                case source
                case confidence
                case needsClarification = "needs_clarification"
                case escalated
                case escalationReason = "escalation_reason"
                case slots
            }
        }

        struct Slot: Decodable {
            /// Always a plain bool in the corpus; decoded loosely so a future
            /// null-carrying slot does not crash the whole suite.
            let value: Bool?
            let confidence: Double
        }
    }

    // MARK: - intent_alias

    struct IntentAliasCase: Decodable {
        let expected: Expected

        struct Expected: Decodable {
            let aliases: [String: String]
            let cases: [Entry]
            let idempotent: Bool
        }

        struct Entry: Decodable {
            let intentRaw: String
            let intentNormalized: String
            let isAlias: Bool

            enum CodingKeys: String, CodingKey {
                case intentRaw = "intent_raw"
                case intentNormalized = "intent_normalized"
                case isAlias = "is_alias"
            }
        }
    }

    // MARK: - priority_ladder

    struct PriorityLadderCase: Decodable {
        let expected: Expected

        struct Expected: Decodable {
            let order: [String]
            let ranks: [Rank]
            let sourceRanks: [String: Int]
            let defaultRank: Int
            let unknownSourceRank: Int
            let strictlyDecreasing: Bool

            enum CodingKeys: String, CodingKey {
                case order
                case ranks
                case sourceRanks = "source_ranks"
                case defaultRank = "default_rank"
                case unknownSourceRank = "unknown_source_rank"
                case strictlyDecreasing = "strictly_decreasing"
            }
        }

        struct Rank: Decodable {
            let name: String
            let rank: Int
        }
    }

    // MARK: - reduce_and_act

    /// A `reduce_and_act` case. `initial_state`, `events`, and each
    /// `expected[n].state` / `expected[n].action` are held as `JSONValue`
    /// so the runner can compare outputs as JSON after stripping volatile
    /// fields, mirroring how `test/conformance.test.js:185-190` uses
    /// `deepEqual` on the serialised objects.
    struct ReduceAndActCase: Decodable {
        let caseId: String
        let initialState: JSONValue
        let events: [JSONValue]
        let clock: CaseClock
        let expected: [ExpectedTurn]

        enum CodingKeys: String, CodingKey {
            case caseId = "case_id"
            case initialState = "initial_state"
            case events
            case clock
            case expected
        }

        struct CaseClock: Decodable {
            let nowIso: [String]
            enum CodingKeys: String, CodingKey { case nowIso = "now_iso" }
        }

        struct ExpectedTurn: Decodable {
            let state: JSONValue
            let action: JSONValue   // .null or the action object
            let source: JSONValue   // string or null
            let transition: TransitionExpected
            let validation: ValidationExpected?

            struct TransitionExpected: Decodable {
                let currentStage: String
                let nextStage: String
                let decision: String
                enum CodingKeys: String, CodingKey {
                    case currentStage = "current_stage"
                    case nextStage = "next_stage"
                    case decision
                }
            }

            struct ValidationExpected: Decodable {
                let ok: Bool
                let violations: [String]
            }
        }
    }

    /// A `validate_action` case, decoded loosely so the validator's many optional /
    /// fallback fields do not make the corpus brittle.
    ///
    /// `candidate` and `state` are held as `JSONValue` and re-encoded → decoded to
    /// `ActionCandidate` / `ValidatorState` inside the test (see
    /// `ConformanceTests.validateActionMatches`). This sidesteps committing the
    /// loader to a typed sub-structure the candidate may not match, and lets the
    /// validator's defaulting paths (`normalizeAction`, JS:151-182) be exercised in
    /// full. Mirrors the Node runner's pass-through of the raw objects at
    /// `test/conformance.test.js:279`.
    struct ValidateActionCase: Decodable {
        let caseId: String
        let candidate: JSONValue
        let state: JSONValue
        let clock: Clock
        let expected: Expected

        enum CodingKeys: String, CodingKey {
            case caseId = "case_id"
            case candidate
            case state
            case clock
            case expected
        }

        struct Clock: Decodable {
            let nowIso: [String]
            let startIso: String?
            let tickMs: Int?

            enum CodingKeys: String, CodingKey {
                case nowIso = "now_iso"
                case startIso = "start_iso"
                case tickMs = "tick_ms"
            }
        }

        struct Expected: Decodable {
            let ok: Bool
            let violations: [String]
            /// The blocked (ok==false) or normalised (ok==true) action, already
            /// stripped of volatile identity keys by the generator.
            let action: JSONValue
            /// The rejected (normalised) candidate, present only when ok==false.
            let rejectedAction: JSONValue?

            enum CodingKeys: String, CodingKey {
                case ok
                case violations
                case action
                case rejectedAction = "rejected_action"
            }
        }
    }

    // MARK: - dispatch_only

    /// A `dispatch_only` case: an already-validated action plus the channel/status
    /// set a fresh `GuidanceDispatcher` must reproduce.
    ///
    /// `action` is held as `JSONValue`: `GuidanceDispatcher.dispatch` reads its input
    /// loosely (it must work against either the candidate `GuidanceAction` shape or
    /// `ActionValidator`'s `NormalizedAction` output shape), so there is no single
    /// typed struct to decode into here. `expected` only decodes the fields the Node
    /// runner itself asserts (`test/conformance.test.js:232-249`) — channel/status
    /// pairs, not full delivery payloads.
    struct DispatchOnlyCase: Decodable {
        let caseId: String
        let action: JSONValue
        let expected: Expected

        enum CodingKeys: String, CodingKey {
            case caseId = "case_id"
            case action
            case expected
        }

        struct Expected: Decodable {
            let channels: [String]
            let fallback: Bool
            let unknownIntent: Bool
            let warnings: [String]
            let deliveries: [DeliveryExpectation]

            enum CodingKeys: String, CodingKey {
                case channels
                case fallback
                case unknownIntent = "unknown_intent"
                case warnings
                case deliveries
            }
        }

        struct DeliveryExpectation: Decodable {
            let channel: String
            let status: String
        }
    }

    // MARK: - Loading

    /// Located from `#filePath` so the suite runs from any checkout without
    /// depending on SwiftPM resource-bundle subdirectory resolution.
    private static let casesDirectory: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Resources/conformance/cases")

    private static let manifestURL: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Resources/conformance/manifest.json")

    static let manifest: [String: Any] = {
        do {
            let data = try Data(contentsOf: manifestURL)
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        } catch {
            fatalError(
                "conformance manifest unreadable at \(manifestURL.path): \(error)\n"
                + "run: scripts/ios/syncSharedAssets.sh"
            )
        }
    }()

    static let schemaVersion: String = {
        (manifest["schema_version"] as? String) ?? ""
    }()

    static let kindCounts: [String: Int] = {
        ((manifest["counts"] as? [String: Any])?["by_kind"] as? [String: Int]) ?? [:]
    }()

    /// Every case file, decoded as the envelope only, sorted by id for stable
    /// iteration. A corrupt file traps: a silently-skipped case is the failure
    /// mode this suite exists to prevent.
    static let allCases: [Case] = {
        let files = (try? FileManager.default.contentsOfDirectory(at: casesDirectory, includingPropertiesForKeys: nil)) ?? []
        var decoded: [Case] = []
        for url in files where url.pathExtension == "json" {
            do {
                let data = try Data(contentsOf: url)
                decoded.append(try JSONDecoder().decode(Case.self, from: data))
            } catch {
                fatalError("conformance case unreadable at \(url.path): \(error)")
            }
        }
        return decoded.sorted { $0.caseId < $1.caseId }
    }()

    static let caseIds: [String] = allCases.map(\.caseId)

    static func cases(ofKind kind: String) -> [Case] {
        allCases.filter { $0.kind == kind }
    }

    /// Decodes every `intent_routing` case into its full typed shape.
    static let intentRouting: [IntentRoutingCase] = {
        var out: [IntentRoutingCase] = []
        for entry in cases(ofKind: "intent_routing") {
            let url = casesDirectory.appendingPathComponent("\(entry.caseId).json")
            do {
                out.append(try JSONDecoder().decode(IntentRoutingCase.self, from: Data(contentsOf: url)))
            } catch {
                fatalError("intent_routing case \(entry.caseId) failed to decode: \(error)")
            }
        }
        return out
    }()

    static let intentAlias: IntentAliasCase = {
        let url = casesDirectory.appendingPathComponent("intent_alias_table.json")
        do {
            return try JSONDecoder().decode(IntentAliasCase.self, from: Data(contentsOf: url))
        } catch {
            fatalError("intent_alias_table failed to decode: \(error)")
        }
    }()

    static let priorityLadder: PriorityLadderCase = {
        let url = casesDirectory.appendingPathComponent("priority_ladder_guidance_conflict_order.json")
        do {
            return try JSONDecoder().decode(PriorityLadderCase.self, from: Data(contentsOf: url))
        } catch {
            fatalError("priority_ladder case failed to decode: \(error)")
        }
    }()

    /// Decodes every `validate_action` case into its full typed shape, sorted by id
    /// for stable iteration. Mirrors `intentRouting` (lines 263-274).
    static let validateAction: [ValidateActionCase] = {
        var out: [ValidateActionCase] = []
        for entry in cases(ofKind: "validate_action") {
            let url = casesDirectory.appendingPathComponent("\(entry.caseId).json")
            do {
                out.append(try JSONDecoder().decode(ValidateActionCase.self, from: Data(contentsOf: url)))
            } catch {
                fatalError("validate_action case \(entry.caseId) failed to decode: \(error)")
            }
        }
        return out.sorted { $0.caseId < $1.caseId }
    }()

    /// Decodes every `dispatch_only` case into its full typed shape, sorted by id
    /// for stable iteration. Mirrors `validateAction` above.
    static let dispatchOnly: [DispatchOnlyCase] = {
        var out: [DispatchOnlyCase] = []
        for entry in cases(ofKind: "dispatch_only") {
            let url = casesDirectory.appendingPathComponent("\(entry.caseId).json")
            do {
                out.append(try JSONDecoder().decode(DispatchOnlyCase.self, from: Data(contentsOf: url)))
            } catch {
                fatalError("dispatch_only case \(entry.caseId) failed to decode: \(error)")
            }
        }
        return out.sorted { $0.caseId < $1.caseId }
    }()

    /// Decodes every `reduce_and_act` case, sorted by id.
    static let reduceAndAct: [ReduceAndActCase] = {
        var out: [ReduceAndActCase] = []
        for entry in cases(ofKind: "reduce_and_act") {
            let url = casesDirectory.appendingPathComponent("\(entry.caseId).json")
            do {
                out.append(try JSONDecoder().decode(ReduceAndActCase.self, from: Data(contentsOf: url)))
            } catch {
                fatalError("reduce_and_act case \(entry.caseId) failed to decode: \(error)")
            }
        }
        return out.sorted { $0.caseId < $1.caseId }
    }()
}

extension ConformanceCorpus.IntentRoutingCase: CustomStringConvertible {
    /// Surfaces the transcript in a `#expect` failure message. Without it a
    /// mismatch reports only an index into a 73-case array.
    var description: String {
        "\(input.transcript.isEmpty ? "<empty>" : input.transcript) @ \(input.stage)"
    }
}

extension ConformanceCorpus.DispatchOnlyCase: CustomStringConvertible {
    /// Surfaces the case id + intent in a `#expect` failure message. Without it a
    /// mismatch reports only an index into an 8-case array.
    var description: String {
        let intent = action["intent"]?.stringValue ?? "<no intent>"
        return "\(caseId) (\(intent))"
    }
}

extension ConformanceCorpus.ValidateActionCase: CustomStringConvertible {
    /// Surfaces the case id + intent in a `#expect` failure message. Without it a
    /// mismatch reports only an index into a 42-case array.
    var description: String {
        let intent = candidate["intent"]?.stringValue ?? "<no intent>"
        let stage = candidate["stage"]?.stringValue ?? "<no stage>"
        return "\(caseId) (\(intent) @ \(stage))"
    }
}
