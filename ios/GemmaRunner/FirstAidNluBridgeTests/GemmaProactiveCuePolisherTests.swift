import Testing
import FirstAidDomain
import FirstAidLiveCore
import GemmaRunnerCore
@testable import FirstAidNluBridge

@Suite("Gemma proactive cue polisher — bridge")
struct GemmaProactiveCuePolisherTests {

    @Test("The bridge maps only rule-owned cue fields into the Gemma request")
    func bridgeMapsOnlyRuleOwnedCueFieldsIntoTheGemmaRequest() async {
        let runner = BridgeRecordingRunner(result: EdgeInferenceResult(
            ok: true, text: "保持节奏，继续按压。"
        ))
        let engine = GemmaProactivePolisher(
            runner: runner,
            flags: EdgeGemmaFeatureFlags(enabled: true, proactiveEnabled: true)
        )
        let bridge = GemmaProactiveCuePolisher(polisher: engine)
        let cue = ProactiveCue(
            id: "reassure-45000",
            kind: .reassure,
            stage: .s7CprLoop,
            templateText: "保持这个节奏，继续按压。",
            displayText: "保持这个节奏，继续按压。",
            tone: "calm_firm",
            createdAtMs: 45_000,
            expiresAtMs: 53_000
        )

        let text = await bridge.polish(cue)
        await engine.close()

        #expect(text == "保持节奏，继续按压。")
        let calls = await runner.calls
        #expect(calls.count == 1)
        #expect(calls[0].prompt.contains("[Stage]\nS7_CPR_LOOP"))
        #expect(calls[0].prompt.contains("[Template]\n保持这个节奏，继续按压。"))
        // The cue id is bookkeeping, not content: leaking it would put an
        // arbitrary identifier in front of the model for no reason.
        #expect(!calls[0].prompt.contains("reassure-45000"))
    }
}

private actor BridgeRecordingRunner: InferenceRunner {
    private let result: EdgeInferenceResult
    private(set) var calls: [(prompt: String, seam: SeamKind, timeoutMs: Int)] = []

    init(result: EdgeInferenceResult) {
        self.result = result
    }

    func run(prompt: String, seam: SeamKind, timeoutMs: Int) async throws -> EdgeInferenceResult {
        calls.append((prompt, seam, timeoutMs))
        return result
    }
}
