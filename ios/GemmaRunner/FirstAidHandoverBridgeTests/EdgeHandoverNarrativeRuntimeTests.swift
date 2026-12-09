import FirstAidDomain
import FirstAidReport
import GemmaRunnerCore
import Testing
@testable import FirstAidHandoverBridge

@Suite("Edge handover narrative runtime")
struct EdgeHandoverNarrativeRuntimeTests {
    @Test("A valid one-line output is returned to the existing hard validators")
    func validOutput() async throws {
        let runner = HandoverRunner(result: EdgeInferenceResult(
            ok: true,
            text: "患者无反应且无正常呼吸，已呼叫120并持续按压。",
            latencyMs: 900
        ))
        let runtime = EdgeHandoverNarrativeRuntime(runner: runner)

        let result = try await runtime.generateNarrative(frame: frame())

        #expect(result.ok)
        #expect(result.narrative.contains("120"))
        #expect(!result.fallback)
        let calls = await runner.calls
        #expect(calls.first?.seam == .handoverNarrative)
        #expect(calls.first?.timeoutMs == 8_000)
    }

    @Test(arguments: [
        "",
        "第一行\n第二行",
        "{\"narrative\":\"交接\"}",
        String(repeating: "患", count: 121),
    ])
    func invalidFormatsFallBack(raw: String) async throws {
        let runtime = EdgeHandoverNarrativeRuntime(
            runner: HandoverRunner(result: EdgeInferenceResult(ok: true, text: raw))
        )
        let result = try await runtime.generateNarrative(frame: frame())
        #expect(!result.ok)
        #expect(result.fallback)
        #expect(result.fallbackReason?.hasPrefix("format_guard:") == true)
    }

    @Test("Model failure carries the real fallback reason")
    func modelFailure() async throws {
        let runtime = EdgeHandoverNarrativeRuntime(
            runner: HandoverRunner(result: EdgeInferenceResult(ok: false, error: "timeout"))
        )
        let result = try await runtime.generateNarrative(frame: frame())
        #expect(result.fallbackReason == "timeout")
    }

    private func frame() -> HandoverNarrativePrompt.HandoverNarrativeFrame {
        HandoverNarrativePrompt.HandoverNarrativeFrame(
            sessionId: "session", currentStage: "S9_HANDOVER",
            allowedIntents: ["handover_summary_patch"], facts: .object([:]),
            sourceText: "患者无反应且无正常呼吸，已呼叫120并持续按压。",
            safetyPhrases: [], outputSchema: "text", language: "zh-CN"
        )
    }
}

private actor HandoverRunner: InferenceRunner {
    private let result: EdgeInferenceResult
    private(set) var calls: [(seam: SeamKind, timeoutMs: Int)] = []

    init(result: EdgeInferenceResult) { self.result = result }

    func run(prompt: String, seam: SeamKind, timeoutMs: Int) async throws -> EdgeInferenceResult {
        calls.append((seam, timeoutMs))
        return result
    }
}
