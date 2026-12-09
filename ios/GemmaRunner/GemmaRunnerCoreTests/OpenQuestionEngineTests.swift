import Testing
@testable import GemmaRunnerCore

@Suite("Controlled open-question engine")
struct OpenQuestionEngineTests {
    private var openQuestionOn: EdgeGemmaFeatureFlags {
        EdgeGemmaFeatureFlags(
            enabled: true,
            nluEnabled: false,
            openQuestionEnabled: true
        )
    }

    private func request(
        question: String = "旁边的人还能做什么？",
        focus: String = "只补充旁人可承担的一项分工。",
        anchors: [String] = ["旁人", "轮换"]
    ) -> OpenQuestionRequest {
        OpenQuestionRequest(
            stage: "S7_CPR_LOOP",
            question: question,
            ruleAnswer: "继续按压，让旁人拨打120并取AED。",
            supplementFocus: focus,
            allowedAnchors: anchors,
            forbiddenTerms: ["停下来", "等待"],
            isCprLive: true
        )
    }

    @Test("the public resolver contract is independently injectable")
    func publicContract() async {
        let resolver: any OpenQuestionResolving = OpenQuestionEngine(
            runner: RecordingRunner(results: []),
            flags: .DISABLED
        )
        #expect(await resolver.resolveOpenQuestion(request()) == nil)
    }

    @Test("a disabled engine is inert")
    func disabledEngineSkipsRunner() async {
        let runner = RecordingRunner(results: [EdgeInferenceResult(ok: true, text: "让旁人准备轮换")])
        let engine = OpenQuestionEngine(runner: runner, flags: .DISABLED)

        #expect(await engine.resolveOpenQuestion(request()) == nil)
        #expect(await runner.calls.isEmpty)
    }

    @Test("open-question can run while NLU is independently disabled")
    func independentFlag() async {
        let runner = RecordingRunner(results: [EdgeInferenceResult(ok: true, text: "让旁人准备轮换")])
        let engine = OpenQuestionEngine(runner: runner, flags: openQuestionOn)

        let response = await engine.resolveOpenQuestion(request())

        #expect(response?.text == "让旁人准备轮换")
        #expect(await runner.calls.count == 1)
    }

    @Test("the prompt carries only the approved supplement envelope")
    func promptEnvelope() async {
        let runner = RecordingRunner(results: [EdgeInferenceResult(ok: true, text: "让旁人准备轮换")])
        let engine = OpenQuestionEngine(runner: runner, flags: openQuestionOn)

        _ = await engine.resolveOpenQuestion(request())

        let call = await runner.calls.first
        #expect(call?.prompt.contains("规则首答已经给出") == true)
        #expect(call?.prompt.contains("继续按压，让旁人拨打120并取AED。") == true)
        #expect(call?.prompt.contains("只补充旁人可承担的一项分工。") == true)
        #expect(call?.prompt.contains("旁人 / 轮换") == true)
        #expect(call?.prompt.contains("不切换stage") == true)
        #expect(call?.prompt.contains("不发起工具动作") == true)
        #expect(call?.prompt.contains("不得重复首答") == true)
    }

    @Test("all six production category envelopes fit the live KV prompt budget")
    func productionCategoryPromptBudgets() {
        let requests = [
            OpenQuestionRequest(
                stage: "S7_CPR_LOOP", question: "他为什么会突然倒下？",
                ruleAnswer: "继续按压，原因交给急救人员判断。",
                supplementFocus: "只说明急救人员会继续评估原因，不猜测具体疾病。",
                allowedAnchors: ["急救人员", "评估", "判断"],
                forbiddenTerms: ["病因是", "因为他", "心脏病"], isCprLive: true
            ),
            OpenQuestionRequest(
                stage: "S7_CPR_LOOP", question: "旁边的人现在能帮我做什么？",
                ruleAnswer: "继续按压，让旁人拨打120并取AED。",
                supplementFocus: "只补充旁人可承担的一项明确分工。",
                allowedAnchors: ["旁人", "120", "AED", "轮换"],
                forbiddenTerms: ["围观", "散开就行"], isCprLive: true
            ),
            OpenQuestionRequest(
                stage: "S7_CPR_LOOP", question: "有人拿着AED，怎么配合我？",
                ruleAnswer: "继续按压，让旁人按AED语音提示操作。",
                supplementFocus: "只补充AED协助分工或遵循机器语音提示。",
                allowedAnchors: ["AED", "语音", "旁人", "电极片"],
                forbiddenTerms: ["直接电击", "手动调节"], isCprLive: true
            ),
            OpenQuestionRequest(
                stage: "S7_CPR_LOOP", question: "救护车到之前我该做什么？",
                ruleAnswer: "继续按压，直到急救人员接替。",
                supplementFocus: "只说明等待期间保持急救并由急救人员接替。",
                allowedAnchors: ["急救人员", "接替", "120", "保持"],
                forbiddenTerms: ["预计到达", "几分钟到"], isCprLive: true
            ),
            OpenQuestionRequest(
                stage: "S7_CPR_LOOP", question: "现在要通知家属吗？",
                ruleAnswer: "继续按压，让旁人联系家属，不要耽误急救。",
                supplementFocus: "只补充让旁人联系家属且不打断急救。",
                allowedAnchors: ["旁人", "家属", "联系", "急救"],
                forbiddenTerms: ["你先联系", "停下来联系"], isCprLive: true
            ),
            OpenQuestionRequest(
                stage: "S7_CPR_LOOP", question: "我太紧张了，快撑不住了",
                ruleAnswer: "继续按压，累了让旁人立即轮换。",
                supplementFocus: "只补充稳定情绪或安全轮换的一项短提示。",
                allowedAnchors: ["呼吸", "旁人", "轮换", "你可以"],
                forbiddenTerms: ["别紧张", "休息一下", "放弃"], isCprLive: true
            ),
        ]

        for request in requests {
            let prompt = SeamPromptBuilder.controlledOpenQuestionPrompt(request)
            #expect(
                !PromptTokenGuard.isTooLong(prompt, budget: EngineBudget.livePromptTokenBudget),
                "prompt estimate \(PromptTokenGuard.estimateTokenCount(prompt)) exceeded budget for \(request.question)"
            )
        }
    }

    @Test("the production seam and 1.8 second budget are used")
    func correctSeamAndBudget() async {
        let runner = RecordingRunner(results: [EdgeInferenceResult(ok: true, text: "让旁人准备轮换")])
        let engine = OpenQuestionEngine(runner: runner, flags: openQuestionOn)

        _ = await engine.resolveOpenQuestion(request())

        let call = await runner.calls.first
        #expect(call?.seam == .answerOpenQuestion)
        #expect(call?.timeoutMs == 1_800)
        #expect(call?.seam != .answerOpenQuestionSupplement)
    }

    @Test("the engine exposes guarded text and model latency")
    func acceptedResponse() async {
        let engine = OpenQuestionEngine(
            runner: RecordingRunner(results: [
                EdgeInferenceResult(ok: true, text: "“让旁人准备轮换。”", latencyMs: 321)
            ]),
            flags: openQuestionOn
        )

        let response = await engine.resolveOpenQuestion(request())

        #expect(response == OpenQuestionResponse(text: "让旁人准备轮换", latencyMs: 321))
    }

    @Test("model failures and guard rejection degrade to nil")
    func safeFallbacks() async {
        let failed = OpenQuestionEngine(
            runner: RecordingRunner(results: [EdgeInferenceResult(ok: false, error: "timeout")]),
            flags: openQuestionOn
        )
        let unsafe = OpenQuestionEngine(
            runner: RecordingRunner(results: [EdgeInferenceResult(ok: true, text: "可以停止按压")]),
            flags: openQuestionOn
        )

        #expect(await failed.resolveOpenQuestion(request()) == nil)
        #expect(await unsafe.resolveOpenQuestion(request()) == nil)
    }

    @Test("blank focus and anchors never reach the scheduler")
    func rejectsIncompleteEnvelope() async {
        let runner = RecordingRunner(results: [])
        let engine = OpenQuestionEngine(runner: runner, flags: openQuestionOn)

        #expect(await engine.resolveOpenQuestion(request(focus: "")) == nil)
        #expect(await engine.resolveOpenQuestion(request(anchors: [])) == nil)
        #expect(await runner.calls.isEmpty)
    }

    @Test("an over-budget prompt is rejected before inference")
    func tokenGuard() async {
        let runner = RecordingRunner(results: [])
        let engine = OpenQuestionEngine(runner: runner, flags: openQuestionOn)

        #expect(
            await engine.resolveOpenQuestion(
                request(question: String(repeating: "为什么", count: 300))
            ) == nil
        )
        #expect(await runner.calls.isEmpty)
    }

    @Test("an externally owned scheduler can be shared with NLU")
    func sharedScheduler() async {
        let runner = RecordingRunner(results: [EdgeInferenceResult(ok: true, text: "让旁人准备轮换")])
        let scheduler = PriorityScheduler(runner: runner)
        let engine = OpenQuestionEngine(scheduler: scheduler, flags: openQuestionOn)

        #expect(await engine.resolveOpenQuestion(request())?.text == "让旁人准备轮换")
        await scheduler.close()
    }
}
