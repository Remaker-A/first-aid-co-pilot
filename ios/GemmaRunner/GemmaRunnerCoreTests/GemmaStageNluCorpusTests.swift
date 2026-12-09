import Foundation
import Testing
@testable import GemmaRunnerCore

@Suite("Gemma multi-stage Chinese corpus")
struct GemmaStageNluCorpusTests {
    @Test("bundled corpus has seven complete stages and 140 audited cases")
    func bundledCoverage() throws {
        let corpus = try GemmaStageNluCorpus.loadBundled()
        #expect(corpus.cases.count >= 140)

        let grouped = Dictionary(grouping: corpus.cases, by: \.stage)
        #expect(Set(grouped.keys) == GemmaStageNluPolicy.requiredStages)
        for stage in GemmaStageNluPolicy.requiredStages {
            let cases = try #require(grouped[stage])
            #expect(cases.count >= 20)
            let categories = Set(cases.map(\.category))
            #expect(categories.contains("negated_action"))
            #expect(categories.contains("self_correction"))
            #expect(categories.contains("reported_speech"))
            #expect(categories.contains("cross_stage"))
            #expect(categories.contains { $0.hasPrefix("question") })
            #expect(cases.contains { $0.expectedLabel == "none" })
            #expect(cases.contains { $0.expectedLabel != "none" })
        }
    }

    @Test("fixed showcase wording is pinned to the expected model label")
    func showcaseLabels() throws {
        let corpus = try GemmaStageNluCorpus.loadBundled()
        let showcases = Dictionary(
            uniqueKeysWithValues: corpus.cases
                .filter { $0.category == "showcase" }
                .map { ($0.transcript, $0.expectedLabel) }
        )
        #expect(showcases["我已经拍肩叫过他了，整个人还是毫无动静"] == "patient_unresponsive")
        #expect(showcases["盯着胸口看了十秒，完全看不到规律起伏"] == "no_normal_breathing")
        #expect(showcases["和120那边已经保持通话了"] == "emergency_called")
        #expect(showcases["双手都摆到胸口中间了，可以照着节拍来了"] == "continue_cpr")
    }

    @Test("corpus fails closed when a case drifts outside the policy")
    func labelDriftRejected() throws {
        let policy = try GemmaStageNluPolicy.loadBundled()
        let data = Data("""
        {"schema_version":"gemma_stage_nlu_corpus.v1","language":"zh-CN","cases":[
          {"id":"bad","stage":"S2_CHECK_RESPONSE","transcript":"测试","expected_label":"diagnose_stroke","expected_disposition":"direct","category":"positive"}
        ]}
        """.utf8)
        #expect(throws: GemmaStageNluCorpus.LoadError.self) {
            _ = try GemmaStageNluCorpus.load(data: data, policy: policy)
        }
    }
}
