import Foundation
import Testing
import FirstAidDomain
import FirstAidLiveCore
import GemmaRunnerCore
@testable import FirstAidOpenQuestionBridge

private final class OpenQuestionTestClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64

    init(_ value: Int64 = 1_000) { self.value = value }

    func nowMs() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func nowISO8601() -> String { ISO8601Millis.string(fromEpochMs: nowMs()) }

    func advance(by delta: Int64) {
        lock.lock(); value += delta; lock.unlock()
    }
}

private actor OpenQuestionFakeResolver: OpenQuestionResolving {
    private(set) var requests: [OpenQuestionRequest] = []
    private var responses: [OpenQuestionResponse?]
    private var held = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(responses: [OpenQuestionResponse?]) {
        self.responses = responses
    }

    func holdNext() { held = true }

    func release() {
        held = false
        continuation?.resume()
        continuation = nil
    }

    func resolveOpenQuestion(_ request: OpenQuestionRequest) async -> OpenQuestionResponse? {
        requests.append(request)
        if held {
            await withCheckedContinuation { continuation = $0 }
        }
        return responses.isEmpty ? nil : responses.removeFirst()
    }
}

private actor ResultRecorder {
    private(set) var results: [OpenQuestionAnswerResult] = []
    func append(_ result: OpenQuestionAnswerResult) { results.append(result) }
}

@Suite("First-aid open-question bridge", .timeLimit(.minutes(1)))
struct FirstAidOpenQuestionBridgeTests {
    private func plan(
        id: String = "q1",
        question: String = "旁边的人还能做什么？",
        nowMs: Int64 = 1_000
    ) -> OpenQuestionPlan {
        OpenQuestionPlan(
            questionID: id,
            question: question,
            stage: .s7CprLoop,
            category: .bystanderRoles,
            ruleAnswer: "继续按压，让旁人拨打120并取AED。",
            supplementFocus: "只补充旁人可承担的一项分工。",
            allowedAnchors: ["旁人", "轮换"],
            forbiddenTerms: ["停下来", "等待"],
            modelEligible: true,
            isCprLive: true,
            createdAtMs: nowMs,
            speechExpiresAtMs: nowMs + 5_000,
            visibleExpiresAtMs: nowMs + 15_000
        )
    }

    private func waitForRequestCount(_ count: Int, resolver: OpenQuestionFakeResolver) async {
        while await resolver.requests.count < count { await Task.yield() }
    }

    private func waitForResultCount(_ count: Int, recorder: ResultRecorder) async {
        while await recorder.results.count < count { await Task.yield() }
    }

    @Test("the bridge maps the reviewed plan into the independent model request")
    @MainActor
    func mapsPlan() async {
        let resolver = OpenQuestionFakeResolver(
            responses: [OpenQuestionResponse(text: "让旁人准备轮换", latencyMs: 150)]
        )
        let bridge = FirstAidOpenQuestionBridge(resolver: resolver)
        let recorder = ResultRecorder()

        let decision = bridge.submit(plan()) { result in
            Task { await recorder.append(result) }
        }
        #expect(decision == .started)
        await waitForResultCount(1, recorder: recorder)

        let request = await resolver.requests.first
        #expect(request?.stage == "S7_CPR_LOOP")
        #expect(request?.question == "旁边的人还能做什么？")
        #expect(request?.ruleAnswer.contains("继续按压") == true)
        #expect(request?.supplementFocus.contains("分工") == true)
        #expect(request?.allowedAnchors == ["旁人", "轮换"])
        #expect(request?.isCprLive == true)
        #expect(await recorder.results.first?.supplement == "让旁人准备轮换")
    }

    @Test("only one request may be in flight per session")
    @MainActor
    func singleFlight() async {
        let resolver = OpenQuestionFakeResolver(
            responses: [OpenQuestionResponse(text: "让旁人准备轮换", latencyMs: 10)]
        )
        await resolver.holdNext()
        let bridge = FirstAidOpenQuestionBridge(resolver: resolver)

        #expect(bridge.submit(plan()) { _ in } == .started)
        await waitForRequestCount(1, resolver: resolver)
        #expect(bridge.submit(plan(id: "q2", question: "为什么会这样？")) { _ in } == .skipped(.inFlight))
        #expect(await resolver.requests.count == 1)

        await resolver.release()
    }

    @Test("normalised identical questions are deduplicated for 15 seconds")
    @MainActor
    func deduplicatesQuestions() async {
        let clock = OpenQuestionTestClock()
        let resolver = OpenQuestionFakeResolver(responses: [
            OpenQuestionResponse(text: "让旁人准备轮换", latencyMs: 10),
            OpenQuestionResponse(text: "让旁人准备轮换", latencyMs: 10),
        ])
        let bridge = FirstAidOpenQuestionBridge(resolver: resolver, clock: clock)
        let recorder = ResultRecorder()

        #expect(bridge.submit(plan()) { value in Task { await recorder.append(value) } } == .started)
        await waitForResultCount(1, recorder: recorder)

        clock.advance(by: 14_999)
        #expect(
            bridge.submit(plan(id: "q2", question: " 旁边的人还能做什么 ? ")) { _ in }
                == .skipped(.duplicate)
        )

        clock.advance(by: 2)
        #expect(bridge.submit(plan(id: "q3")) { _ in } == .started)
        await waitForRequestCount(2, resolver: resolver)
    }

    @Test("the sliding budget permits 20 model starts per minute")
    @MainActor
    func budget() async {
        let clock = OpenQuestionTestClock()
        let resolver = OpenQuestionFakeResolver(
            responses: (0..<21).map { _ in OpenQuestionResponse(text: "让旁人准备轮换", latencyMs: 1) }
        )
        let bridge = FirstAidOpenQuestionBridge(
            resolver: resolver,
            clock: clock,
            maxCallsPerMinute: 20,
            duplicateWindowMs: 0
        )
        let recorder = ResultRecorder()

        for index in 0..<20 {
            #expect(
                bridge.submit(plan(id: "q\(index)", question: "问题\(index)？")) { value in
                    Task { await recorder.append(value) }
                } == .started
            )
            await waitForResultCount(index + 1, recorder: recorder)
        }
        #expect(bridge.submit(plan(id: "q20", question: "第21个问题？")) { _ in } == .skipped(.budgetExceeded))

        clock.advance(by: 60_001)
        #expect(bridge.submit(plan(id: "q21", question: "窗口外问题？")) { _ in } == .started)
    }

    @Test("invalidating a turn prevents its late model result callback")
    @MainActor
    func invalidationDropsLateResult() async {
        let resolver = OpenQuestionFakeResolver(
            responses: [OpenQuestionResponse(text: "让旁人准备轮换", latencyMs: 10)]
        )
        await resolver.holdNext()
        let bridge = FirstAidOpenQuestionBridge(resolver: resolver)
        let recorder = ResultRecorder()

        #expect(bridge.submit(plan()) { value in Task { await recorder.append(value) } } == .started)
        await waitForRequestCount(1, resolver: resolver)
        bridge.invalidate()
        await resolver.release()
        for _ in 0..<20 { await Task.yield() }

        #expect(await recorder.results.isEmpty)
    }

    @Test("rule-only plans never reach the model")
    @MainActor
    func ineligiblePlan() async {
        let resolver = OpenQuestionFakeResolver(responses: [])
        let bridge = FirstAidOpenQuestionBridge(resolver: resolver)
        let ruleOnly = OpenQuestionPlan(
            questionID: "fallback",
            question: "这是什么情况？",
            stage: .s7CprLoop,
            category: nil,
            ruleAnswer: "继续按压，不能判断的问题交给120急救人员。",
            supplementFocus: "",
            allowedAnchors: [],
            forbiddenTerms: [],
            modelEligible: false,
            isCprLive: true,
            createdAtMs: 1_000,
            speechExpiresAtMs: 6_000,
            visibleExpiresAtMs: 16_000
        )

        #expect(bridge.submit(ruleOnly) { _ in } == .skipped(.ineligible))
        #expect(await resolver.requests.isEmpty)
    }

    @Test("diagnostics contain category rule usage model status and guard reason")
    @MainActor
    func diagnostics() async {
        let runner = BridgeRecordingRunner(result: EdgeInferenceResult(ok: true, text: "可以停止按压"))
        let engine = OpenQuestionEngine(
            runner: runner,
            flags: EdgeGemmaFeatureFlags(enabled: true, openQuestionEnabled: true)
        )
        let bridge = FirstAidOpenQuestionBridge(resolver: engine)
        var diagnostics: [OpenQuestionBridgeDiagnostic] = []
        bridge.onDiagnostic = { diagnostics.append($0) }
        let recorder = ResultRecorder()

        #expect(bridge.submit(plan()) { value in Task { await recorder.append(value) } } == .started)
        await waitForResultCount(1, recorder: recorder)

        let final = diagnostics.last
        #expect(final?.category == "bystander_roles")
        #expect(final?.ruleAnswerUsed == true)
        #expect(final?.modelStatus == .guardRejected)
        #expect(final?.guardRejection == "dangerous_expression")
    }
}

private actor BridgeRecordingRunner: InferenceRunner {
    let result: EdgeInferenceResult
    init(result: EdgeInferenceResult) { self.result = result }
    func run(prompt: String, seam: SeamKind, timeoutMs: Int) async throws -> EdgeInferenceResult {
        result
    }
}
