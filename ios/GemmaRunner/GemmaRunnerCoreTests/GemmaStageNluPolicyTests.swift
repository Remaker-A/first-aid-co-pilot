import Foundation
import Testing
@testable import GemmaRunnerCore

@Suite("Gemma stage NLU policy")
struct GemmaStageNluPolicyTests {
    @Test("Bundled policy exposes exactly the seven approved stages")
    func bundledPolicyHasApprovedStages() throws {
        let policy = try GemmaStageNluPolicy.loadBundled()

        #expect(policy.schemaVersion == "gemma_stage_nlu_policy.v1")
        #expect(policy.noMatchLabel == "none")
        #expect(policy.confirmationTTLms == 8_000)
        #expect(Set(policy.stages.keys) == [
            "S1_SCENE_SAFE",
            "S2_CHECK_RESPONSE",
            "S3_CHECK_BREATHING",
            "S5_CALL_EMERGENCY",
            "S6_CPR_READY",
            "S7_CPR_LOOP",
            "S8_ASSISTANCE",
        ])
        #expect(policy.stage(named: "S4_SUSPECTED_ARREST") == nil)
        #expect(policy.stage(named: "S9_HANDOVER") == nil)
    }

    @Test("Bundled dispositions preserve the easy-start hard-stop policy")
    func bundledDispositionsAreAuditable() throws {
        let policy = try GemmaStageNluPolicy.loadBundled()

        #expect(policy.intent(label: "scene_unsafe", stage: "S1_SCENE_SAFE")?.disposition == .direct)
        #expect(policy.intent(label: "scene_safe", stage: "S1_SCENE_SAFE")?.disposition == .confirm)
        #expect(policy.intent(label: "patient_unresponsive", stage: "S2_CHECK_RESPONSE")?.disposition == .direct)
        #expect(policy.intent(label: "patient_responsive", stage: "S2_CHECK_RESPONSE")?.disposition == .confirm)
        #expect(policy.intent(label: "clarify_breathing", stage: "S3_CHECK_BREATHING")?.disposition == .clarify)
        #expect(policy.intent(label: "emergency_called", stage: "S5_CALL_EMERGENCY")?.disposition == .confirm)
        #expect(policy.intent(label: "paramedics_arrived", stage: "S7_CPR_LOOP")?.disposition == .confirm)
        #expect(policy.intent(label: "paramedics_arrived", stage: "S8_ASSISTANCE")?.disposition == .confirm)
        #expect(policy.intent(label: "adult_likely", stage: "S1_SCENE_SAFE") == nil)
        #expect(policy.intent(label: "not_adult", stage: "S1_SCENE_SAFE") == nil)
    }

    @Test("Wrong schema fails the whole policy closed")
    func wrongSchemaFailsClosed() {
        #expect(throws: GemmaStageNluPolicy.LoadError.self) {
            try GemmaStageNluPolicy.load(
                policyData: policyData(schemaVersion: "wrong.v1"),
                nluSlotsData: slotsData()
            )
        }
    }

    @Test("Duplicate labels fail the whole policy closed")
    func duplicateLabelFailsClosed() {
        let intents = """
        [
          {"label":"patient_unresponsive","description":"无反应","disposition":"direct"},
          {"label":"patient_unresponsive","description":"仍无反应","disposition":"direct"}
        ]
        """
        #expect(throws: GemmaStageNluPolicy.LoadError.self) {
            try GemmaStageNluPolicy.load(
                policyData: policyData(intentsJSON: intents),
                nluSlotsData: slotsData()
            )
        }
    }

    @Test("Unknown dispositions fail decoding rather than becoming direct")
    func unknownDispositionFailsClosed() {
        let intents = """
        [{"label":"patient_unresponsive","description":"无反应","disposition":"maybe"}]
        """
        #expect(throws: GemmaStageNluPolicy.LoadError.self) {
            try GemmaStageNluPolicy.load(
                policyData: policyData(intentsJSON: intents),
                nluSlotsData: slotsData()
            )
        }
    }

    @Test("A label absent from that stage's NLU slots fails the whole table")
    func stageLabelDriftFailsClosed() {
        let intents = """
        [{"label":"normal_breathing","description":"有正常呼吸","disposition":"confirm"}]
        """
        #expect(throws: GemmaStageNluPolicy.LoadError.self) {
            try GemmaStageNluPolicy.load(
                policyData: policyData(intentsJSON: intents),
                nluSlotsData: slotsData()
            )
        }
    }

    private func policyData(
        schemaVersion: String = "gemma_stage_nlu_policy.v1",
        intentsJSON: String = """
        [{"label":"patient_unresponsive","description":"无反应","disposition":"direct"}]
        """
    ) -> Data {
        Data("""
        {
          "schema_version":"\(schemaVersion)",
          "no_match_label":"none",
          "confirmation_ttl_ms":8000,
          "stages":{
            "S2_CHECK_RESPONSE":{
              "enabled":true,
              "prompt_focus":"判断是否有反应",
              "intents":\(intentsJSON)
            }
          }
        }
        """.utf8)
    }

    private func slotsData() -> Data {
        Data("""
        {
          "schema_version":"nlu_slots.v0.1",
          "stages":{
            "S2_CHECK_RESPONSE":{
              "allowed_intents":["patient_unresponsive","patient_responsive"],
              "slots":{}
            }
          }
        }
        """.utf8)
    }
}
