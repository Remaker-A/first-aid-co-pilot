import Testing
@testable import GemmaRunnerCore

/// Feature D: the proactive-cue polisher only ever rewords a template that was
/// already chosen deterministically, and it declines rather than degrade.
@Suite("Gemma proactive polisher")
struct GemmaProactivePolisherTests {

    private let enabled = EdgeGemmaFeatureFlags(
        enabled: true,
        proactiveEnabled: true,
        proactiveTimeoutMs: 1_500
    )

    private let request = ProactivePolishRequest(
        kind: .aedReminder,
        stage: "S7_CPR_LOOP",
        templateText: "如有旁人，请尽快取 AED；你继续按压。",
        tone: "calm_firm"
    )

    @Test("An enabled polisher uses the lowest-priority seam and returns guarded text")
    func enabledPolisherUsesLowestPrioritySeamAndReturnsGuardedText() async {
        let runner = RecordingRunner(results: [
            EdgeInferenceResult(ok: true, text: "请旁人尽快取AED，你继续按压。"),
        ])
        let polisher = GemmaProactivePolisher(runner: runner, flags: enabled)

        let text = await polisher.polish(request)
        await polisher.close()

        #expect(text == "请旁人尽快取AED，你继续按压。")
        let calls = await runner.calls
        #expect(calls.count == 1)
        #expect(calls.first?.seam == .polish)
        #expect(calls.first?.timeoutMs == 1_500)
        #expect(calls.first?.prompt.contains(request.templateText) == true)
    }

    @Test("A disabled flag never enqueues model work")
    func disabledFlagNeverEnqueuesModelWork() async {
        let runner = RecordingRunner(results: [
            EdgeInferenceResult(ok: true, text: "请旁人尽快取AED，你继续按压。"),
        ])
        let polisher = GemmaProactivePolisher(runner: runner, flags: .DISABLED)

        let text = await polisher.polish(request)
        await polisher.close()

        #expect(text == nil)
        let calls = await runner.calls
        #expect(calls.isEmpty)
    }

    @Test("A model failure or unsafe output falls back by returning nil")
    func modelFailureOrUnsafeOutputFallsBackByReturningNil() async {
        let failureRunner = RecordingRunner(results: [
            EdgeInferenceResult(ok: false, error: "timeout"),
        ])
        let failurePolisher = GemmaProactivePolisher(runner: failureRunner, flags: enabled)
        let failureText = await failurePolisher.polish(request)
        #expect(failureText == nil)
        await failurePolisher.close()

        let unsafeRunner = RecordingRunner(results: [
            EdgeInferenceResult(ok: true, text: "旁人取AED，你停止按压。"),
        ])
        let unsafePolisher = GemmaProactivePolisher(runner: unsafeRunner, flags: enabled)
        let unsafeText = await unsafePolisher.polish(request)
        #expect(unsafeText == nil)
        await unsafePolisher.close()
    }
}
