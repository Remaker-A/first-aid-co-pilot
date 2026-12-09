import Testing
import Foundation
import FirstAidDomain
@testable import FirstAidKnowledge

/// Verifies the knowledge base loads from the bundle and that its tables agree with
/// what the validator will ask of them.
///
/// The cross-check test is a port of the strongest assertion in
/// `test/agent-core.test.js`: every intent the knowledge base advertises for a stage
/// must also pass the allow-check for that stage. Cheap, and it catches
/// knowledge/validator divergence for free.
@Suite("KnowledgeBase")
struct KnowledgeBaseTests {

    let knowledge: KnowledgeBase

    init() throws {
        knowledge = try KnowledgeBaseLoader.load()
    }

    /// A version of "unknown" means a JSON file failed to load and the fallback
    /// kicked in. Mirrors the existing Node assertion.
    @Test("knowledge version resolves")
    func knowledgeVersionIsResolved() {
        #expect(!knowledge.knowledgeVersion.isEmpty)
        #expect(
            knowledge.knowledgeVersion != "unknown",
            "knowledge_version fell back to 'unknown' -- a knowledge JSON did not load"
        )
    }

    /// The full cross product: every stage, every advertised intent.
    @Test("every advertised intent is allowed at its stage")
    func everyAdvertisedIntentIsAllowed() {
        var checked = 0
        for stage in AgentStage.allCases {
            for raw in knowledge.gemmaAllowedIntents(stage: stage) {
                #expect(
                    knowledge.isGemmaIntentAllowed(Intent(raw), stage: stage),
                    "\(raw) is advertised for \(stage.rawValue) but fails isGemmaIntentAllowed"
                )
                checked += 1
            }
        }
        // Guards against the table loading empty and the loop passing vacuously --
        // precisely the failure this test exists to catch.
        #expect(checked > 50, "intent table looks empty; resources may not be bundled")
    }

    /// Forbidden intents are the hard safety boundaries (diagnose_disease,
    /// declare_cardiac_arrest, change_cpr_start_rule, skip_state_machine,
    /// promise_survival, ...). None may appear in any stage's allow list.
    @Test("forbidden intents are never allowed anywhere")
    func forbiddenIntentsAreNeverAllowed() {
        #expect(!knowledge.forbiddenIntents.isEmpty)

        for raw in knowledge.forbiddenIntents {
            let intent = Intent(raw)
            #expect(knowledge.isIntentForbidden(intent))
            for stage in AgentStage.allCases {
                #expect(
                    !knowledge.isGemmaIntentAllowed(intent, stage: stage),
                    "forbidden intent \(raw) is allowed at \(stage.rawValue)"
                )
            }
        }
    }

    /// Global and special intents are unioned into every stage table that exists.
    @Test("global and special intents reach every stage table")
    func globalAndSpecialIntentsAreUnioned() {
        let stagesWithTables = AgentStage.allCases.filter {
            !knowledge.gemmaAllowedIntents(stage: $0).isEmpty
        }
        #expect(!stagesWithTables.isEmpty)

        for stage in stagesWithTables {
            let allowed = Set(knowledge.gemmaAllowedIntents(stage: stage))
            for global in knowledge.globalIntents {
                #expect(allowed.contains(global), "\(global) missing at \(stage.rawValue)")
            }
            for special in knowledge.specialIntents {
                #expect(allowed.contains(special), "\(special) missing at \(stage.rawValue)")
            }
        }
    }

    /// Tier-2 authority envelope. An unknown intent must default to `restricted`:
    /// the conservative direction is "Gemma may only reword".
    @Test("unknown intents default to restricted scope")
    func intentScopeDefaultsToRestricted() {
        #expect(knowledge.gemmaIntentScope(stage: .s7CprLoop, intent: "totally_unknown_intent") == .restricted)
        #expect(knowledge.gemmaIntentScope(stage: .s7CprLoop, intent: Intent("")) == .restricted)
    }

    /// The regex fallback grants autonomy to reassurance and explanation intents that
    /// are not listed explicitly.
    @Test("autonomy pattern grants scope", arguments: [
        "reassure_rescuer", "encourage_rescuer", "calm_rescuer",
        "answer_aed_question", "explain_compression_depth",
    ])
    func autonomyPatternGrantsScope(raw: String) {
        #expect(knowledge.gemmaIntentScope(stage: .s7CprLoop, intent: Intent(raw)) == .autonomy)
    }

    /// The pattern is anchored, so a prefix or suffix must not match.
    @Test("autonomy pattern is anchored", arguments: [
        "reassure_rescuer_now", "xreassure_rescuer", "explain_",
    ])
    func autonomyPatternIsAnchored(raw: String) {
        #expect(knowledge.gemmaIntentScope(stage: .s7CprLoop, intent: Intent(raw)) == .restricted)
    }

    /// S3 is the CPR funnel: breathing intents gate `decideCprStart`, so the stage
    /// must carry the granular breathing vocabulary.
    @Test("S3 carries the granular breathing vocabulary", arguments: [
        "normal_breathing", "no_normal_breathing", "normal_breathing_present",
        "normal_breathing_absent", "agonal_breathing", "clarify_breathing",
    ])
    func breathingStageCarriesGranularIntents(raw: String) {
        #expect(Set(knowledge.gemmaAllowedIntents(stage: .s3CheckBreathing)).contains(raw))
    }

    @Test("safety and forbidden phrase tables load")
    func phraseTablesLoad() {
        #expect(!knowledge.forbiddenPhrases.isEmpty, "forbidden phrase list is empty")

        let stagesWithPhrases = AgentStage.allCases.filter {
            !knowledge.safetyPhrases(stage: $0).isEmpty
        }
        #expect(!stagesWithPhrases.isEmpty, "no stage has safety phrases")
    }

    /// `cpr_trigger_floor` is a safety gate, not a tuning knob: it is the confidence
    /// a transcript must clear before it can start compressions.
    @Test("NLU confidence floors match knowledge")
    func nluConfidenceFloorsMatch() throws {
        #expect(!knowledge.nluConfidenceFloors.isEmpty)
        let floor = try #require(
            knowledge.nluConfidenceFloors["cpr_trigger_floor"],
            "cpr_trigger_floor missing from nlu_slots.json"
        )
        #expect(abs(floor - 0.78) < 1e-9)
    }

    /// A missing resource must throw rather than degrade to empty tables. The
    /// production path traps on this; here we assert it is detected at all.
    @Test("missing resources throw rather than degrade")
    func loadThrowsWhenResourcesMissing() {
        #expect(throws: KnowledgeBaseLoader.LoadError.self) {
            // Bundle.main under swift-testing has none of the knowledge resources.
            _ = try KnowledgeBaseLoader.load(bundle: .main)
        }
    }
}
