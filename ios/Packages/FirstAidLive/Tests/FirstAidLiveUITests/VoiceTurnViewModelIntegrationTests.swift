#if os(iOS)
import FirstAidDispatch
import FirstAidDomain
import FirstAidLiveCore
import FirstAidLiveUI
import FirstAidRouting
import Testing

@testable import FirstAidLiveUI

@Suite("Voice turn ViewModel integration")
@MainActor
struct VoiceTurnViewModelIntegrationTests {

    @Test("a stage-valid terminal partial advances and acknowledges only once")
    func acceptedTerminalPartialRecoveryAdvancesOnce() {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(speech: speech)
        viewModel.start()

        speech.emitFinal(
            turnID: 40,
            text: "现场安全",
            confidence: nil,
            origin: .terminalPartialRecovery
        )
        speech.emitFinal(
            turnID: 40,
            text: "现场安全",
            confidence: nil,
            origin: .terminalPartialRecovery
        )

        #expect(viewModel.ui.stage == .s2CheckResponse)
        #expect(speech.readyTurnIDs == [40])
    }

    @Test("a terminal partial never falls through to Gemma NLU or feature C")
    func rejectedTerminalPartialDoesNotInvokeModels() {
        let speech = FakeLiveSpeechRecognizer()
        let nlu = FakeLiveNlu(intent: .noNormalBreathing)
        let answerer = FakeOpenQuestionAnswerer()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            speech: speech,
            clock: MutableClock(epochMs: 1_767_225_600_000),
            idGenerator: SequentialIDGenerator(),
            resolverOptions: IntentResolver.Options(intentNluEnabled: true),
            nlu: nlu,
            openQuestionAnswerer: answerer,
            syncNluDeadlineMs: 700,
            clarifier: ClarifyPrompter()
        )
        viewModel.start()

        speech.emitFinal(
            turnID: 39,
            text: "我很紧张怎么办",
            confidence: nil,
            origin: .terminalPartialRecovery
        )

        #expect(viewModel.ui.stage == .s1SceneSafe)
        #expect(viewModel.clarifyPrompt?.stage == .s1SceneSafe)
        #expect(speech.readyTurnIDs == [39])
        #expect(nlu.resolveCount == 0)
        #expect(answerer.submitCount == 0)
        #expect(viewModel.openQuestionCard == nil)
    }

    @Test("a deterministic speech final is acknowledged exactly once")
    func deterministicFinalAcknowledgedOnce() {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(speech: speech)
        viewModel.start()
        viewModel.tap(.markSceneSafe)

        speech.emitFinal(turnID: 41, text: "他没有反应", confidence: 0.94)
        speech.emitFinal(turnID: 41, text: "他没有反应", confidence: 0.94)

        #expect(viewModel.ui.stage == .s3CheckBreathing)
        #expect(speech.readyTurnIDs == [41])
    }

    @Test("confirming absent normal breathing automatically reaches CPR ready")
    func absentBreathingAutomaticallyAdvancesThroughArrestAndCall() {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(speech: speech)
        viewModel.start()
        viewModel.tap(.markSceneSafe)
        viewModel.tap(.markUnresponsive)
        #expect(viewModel.ui.stage == .s3CheckBreathing)

        speech.emitFinal(
            turnID: 46,
            text: "没有正常呼吸",
            confidence: nil,
            origin: .terminalPartialRecovery
        )

        // S4 is a deterministic conclusion and S5 launches the 120 flow. Neither
        // stage should wait for another rescuer utterance such as「好的，继续」.
        #expect(viewModel.ui.stage == .s6CprReady)
        #expect(viewModel.pendingToolDetail?.type == LiveSessionViewModel.emergencyCallToolType)
        #expect(speech.readyTurnIDs == [46])
    }

    @Test("saying start compressions at S6 starts the CPR loop")
    func startCompressionsSpeechAdvancesToCprLoop() {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(speech: speech)
        viewModel.start()
        viewModel.tap(.markSceneSafe)
        viewModel.tap(.markUnresponsive)
        viewModel.tap(.markNoNormalBreathing)
        #expect(viewModel.ui.stage == .s6CprReady)

        // Closing the 120 sheet releases its independent microphone suspension.
        viewModel.pendingToolDetail = nil
        speech.emitFinal(
            turnID: 47,
            text: "开始按压",
            confidence: nil,
            origin: .terminalPartialRecovery
        )

        #expect(viewModel.ui.stage == .s7CprLoop)
        #expect(viewModel.ui.metronomeBpm == 110)
        #expect(speech.readyTurnIDs == [47])
    }

    @Test("a recoverable finalization failure speaks L3 and acknowledges the turn")
    func recoverableFailureClarifiesAndAcknowledges() throws {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(
            speech: speech,
            clarifier: ClarifyPrompter()
        )
        viewModel.start()
        viewModel.tap(.markSceneSafe)

        speech.emitRecoverableFailure(turnID: 42, reason: .finalTimedOut)

        let prompt = try #require(viewModel.clarifyPrompt)
        #expect(prompt.stage == .s2CheckResponse)
        #expect(speech.readyTurnIDs == [42])
        #expect(viewModel.ui.stage == .s2CheckResponse)
    }

    @Test("voice phase and the locked transcript are projected into UI state")
    func projectsPhaseAndTranscript() {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(speech: speech)

        speech.emitPartial("没有呼吸")
        speech.emitPhase(.capturing)
        #expect(viewModel.ui.partialTranscript == "没有呼吸")
        #expect(viewModel.ui.voiceTurnPhase == .capturing)

        speech.emitPhase(.awaitingResponse)
        #expect(viewModel.ui.partialTranscript == "没有呼吸")
        #expect(viewModel.ui.voiceTurnPhase == .awaitingResponse)
    }

    @Test("typed input never acknowledges a speech turn")
    func typedInputDoesNotAcknowledge() {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(speech: speech)

        viewModel.submitTranscript("他没有反应")

        #expect(speech.readyTurnIDs.isEmpty)
    }

    @Test("synchronous NLU keeps the turn pending and acknowledges its terminal branch")
    func synchronousNluAcknowledgesAfterResolution() async {
        let speech = FakeLiveSpeechRecognizer()
        let nlu = FakeLiveNlu(intent: .noNormalBreathing)
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            speech: speech,
            clock: MutableClock(epochMs: 1_767_225_600_000),
            idGenerator: SequentialIDGenerator(),
            resolverOptions: IntentResolver.Options(intentNluEnabled: true),
            nlu: nlu,
            syncNluDeadlineMs: 700,
            clarifier: ClarifyPrompter()
        )
        viewModel.start()
        viewModel.tap(.markSceneSafe)
        viewModel.tap(.markUnresponsive)
        #expect(viewModel.ui.stage == .s3CheckBreathing)

        speech.emitFinal(turnID: 43, text: "胸口那块我盯着看了半天", confidence: 0.82)
        #expect(speech.readyTurnIDs.isEmpty)

        while speech.readyTurnIDs.isEmpty { await Task.yield() }
        #expect(speech.readyTurnIDs == [43])
        #expect(nlu.resolveCount == 1)
    }

    @Test("a confirm candidate writes no fact until the rescuer approves it")
    func confirmationCandidateRequiresApproval() async {
        let speech = FakeLiveSpeechRecognizer()
        let nlu = FakeLiveNlu(intent: .normalBreathing, disposition: .confirm)
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(), speech: speech,
            clock: MutableClock(epochMs: 1_767_225_600_000),
            idGenerator: SequentialIDGenerator(),
            resolverOptions: IntentResolver.Options(intentNluEnabled: true),
            nlu: nlu, syncNluDeadlineMs: 700, clarifier: ClarifyPrompter()
        )
        viewModel.start()
        viewModel.tap(.markSceneSafe)
        viewModel.tap(.markUnresponsive)

        speech.emitFinal(turnID: 51, text: "胸口那块我盯着看了半天", confidence: 0.9)
        while viewModel.pendingGemmaConfirmation == nil { await Task.yield() }
        #expect(viewModel.ui.stage == .s3CheckBreathing)

        viewModel.confirmPendingGemma()
        #expect(viewModel.pendingGemmaConfirmation == nil)
        #expect(viewModel.gemmaActivity.contains { $0.status == .confirmed })
    }

    @Test("voice rejection is consumed without calling Gemma again")
    func voiceRejectsPendingCandidate() async {
        let speech = FakeLiveSpeechRecognizer()
        let nlu = FakeLiveNlu(intent: .normalBreathing, disposition: .confirm)
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(), speech: speech,
            clock: MutableClock(epochMs: 1_767_225_600_000),
            idGenerator: SequentialIDGenerator(),
            resolverOptions: IntentResolver.Options(intentNluEnabled: true),
            nlu: nlu, syncNluDeadlineMs: 700, clarifier: ClarifyPrompter()
        )
        viewModel.start()
        viewModel.tap(.markSceneSafe)
        viewModel.tap(.markUnresponsive)
        speech.emitFinal(turnID: 52, text: "胸口那块我盯着看了半天", confidence: 0.9)
        while viewModel.pendingGemmaConfirmation == nil { await Task.yield() }

        speech.emitFinal(turnID: 53, text: "不对", confidence: 0.98)
        #expect(viewModel.pendingGemmaConfirmation == nil)
        #expect(viewModel.ui.stage == .s3CheckBreathing)
        #expect(nlu.resolveCount == 1)
        #expect(viewModel.clarifyPrompt != nil)
    }

    @Test("feature C acknowledges after its rule answer without waiting for Gemma")
    func openQuestionRuleAnswerAcknowledgesImmediately() {
        let speech = FakeLiveSpeechRecognizer()
        let answerer = FakeOpenQuestionAnswerer()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            speech: speech,
            clock: MutableClock(epochMs: 1_767_225_600_000),
            idGenerator: SequentialIDGenerator(),
            openQuestionAnswerer: answerer,
            clarifier: ClarifyPrompter()
        )
        viewModel.start()

        speech.emitFinal(turnID: 44, text: "我很紧张怎么办", confidence: 0.91)

        #expect(viewModel.openQuestionCard != nil)
        #expect(speech.readyTurnIDs == [44])
        #expect(answerer.submitCount == 1)
    }

    @Test("an ASR gate rejection also releases the voice turn")
    func gateRejectionAcknowledges() {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(speech: speech)
        viewModel.start()
        speech.onStateChange?(.speaking)

        speech.emitFinal(turnID: 45, text: "我很紧张怎么办", confidence: 0.91)

        #expect(speech.readyTurnIDs == [45])
        #expect(viewModel.ui.stage == .s1SceneSafe)
    }

    @Test("a thermal NLU skip is visible as transient rule mode")
    func thermalSkipIsVisible() {
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            clock: MutableClock(epochMs: 1_767_225_600_000),
            idGenerator: SequentialIDGenerator(),
            gemmaRuntimeEnabled: true
        )
        viewModel.markGemmaReady(backend: "metal", prewarmMs: 2_100)

        viewModel.recordGemmaActivity(
            kind: .stageIntent,
            stage: .s2CheckResponse,
            status: .thermalSkipped,
            latencyMs: nil,
            label: nil,
            disposition: nil,
            reason: "thermal_serious"
        )

        #expect(viewModel.gemmaRuntimeBadgeState == .ruleMode)
        #expect(viewModel.gemmaActivityCounts.fallback == 1)
        #expect(viewModel.gemmaActivity.first?.reason == "thermal_serious")
    }

    @Test("background transitions stop once and foreground starts a fresh turn")
    func backgroundAndForegroundRestartRecognition() {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(speech: speech)
        speech.emitPhase(.capturing)
        speech.emitPartial("尚未提交")

        viewModel.appDidEnterBackground()
        viewModel.appDidEnterBackground()
        #expect(speech.stopCount == 1)
        #expect(viewModel.ui.partialTranscript.isEmpty)

        viewModel.appDidBecomeActive()
        #expect(speech.startCount == 1)
    }

    @Test("the emergency call sheet owns an independent microphone suspension")
    func emergencyCallSheetSuspendsUntilDismissal() {
        let speech = FakeLiveSpeechRecognizer()
        let viewModel = makeViewModel(speech: speech)

        viewModel.pendingToolDetail = LiveSessionViewModel.ToolDetail(
            type: LiveSessionViewModel.emergencyCallToolType,
            detail: .object([:]),
            briefing: nil
        )
        speech.emitCoachSpeaking(false)
        #expect(speech.interactionSuspensions == [true])
        #expect(speech.isMutedForPlayback)

        viewModel.pendingToolDetail = nil
        #expect(speech.interactionSuspensions == [true, false])
        #expect(!speech.isMutedForPlayback)
    }

    private func makeViewModel(
        speech: FakeLiveSpeechRecognizer,
        clarifier: ClarifyPrompter? = nil
    ) -> LiveSessionViewModel {
        LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            speech: speech,
            clock: MutableClock(epochMs: 1_767_225_600_000),
            idGenerator: SequentialIDGenerator(),
            clarifier: clarifier
        )
    }
}

@MainActor
private final class FakeLiveSpeechRecognizer: LiveSpeechRecognizing {
    var onPartial: ((String) -> Void)?
    var onFinal: ((SpeechRecognitionFinal) -> Void)?
    var onPhaseChange: ((VoiceTurnPhase) -> Void)?
    var onRecoverableTurnFailure: ((UInt64, SpeechRecoverableFailureReason) -> Void)?
    var onStateChange: ((MicState) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    var audioFlow = SpeechAudioFlow()
    var isMutedForPlayback = false
    var isOnDevice = true
    private(set) var readyTurnIDs: [UInt64] = []
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var interactionSuspensions: [Bool] = []
    private var coachSpeaking = false
    private var interactionSuspended = false

    func authorize() async -> SpeechRecognitionAvailability { .ready }
    func start() { startCount += 1 }
    func stop() {
        stopCount += 1
        onPhaseChange?(.off)
    }
    func setCoachSpeaking(_ speaking: Bool) {
        coachSpeaking = speaking
        updateMuted()
    }
    func setInteractionSuspended(_ suspended: Bool) {
        interactionSuspended = suspended
        interactionSuspensions.append(suspended)
        updateMuted()
    }
    func markResponseReady(for turnID: UInt64) { readyTurnIDs.append(turnID) }
    func cancelCurrentTurn(reason: SpeechTurnCancellationReason) {}

    func emitPartial(_ text: String) { onPartial?(text) }
    func emitPhase(_ phase: VoiceTurnPhase) { onPhaseChange?(phase) }
    func emitFinal(
        turnID: UInt64,
        text: String,
        confidence: Double?,
        origin: SpeechRecognitionFinalOrigin = .systemFinal
    ) {
        onFinal?(
            SpeechRecognitionFinal(
                turnID: turnID,
                text: text,
                confidence: confidence,
                origin: origin
            )
        )
    }
    func emitRecoverableFailure(
        turnID: UInt64, reason: SpeechRecoverableFailureReason
    ) {
        onRecoverableTurnFailure?(turnID, reason)
    }
    func emitCoachSpeaking(_ speaking: Bool) { setCoachSpeaking(speaking) }

    private func updateMuted() {
        isMutedForPlayback = coachSpeaking || interactionSuspended
    }
}

@MainActor
private final class FakeLiveNlu: LiveNluAugmenting {
    let intent: Intent?
    let disposition: GemmaIntentDisposition
    private(set) var resolveCount = 0

    init(intent: Intent?, disposition: GemmaIntentDisposition = .direct) {
        self.intent = intent
        self.disposition = disposition
    }

    func cachedCandidate(for transcript: String, stage: AgentStage) -> GemmaIntentCandidate? { nil }
    func noteDeterministicMiss(transcript: String, stage: AgentStage) {}
    func resolveNow(
        transcript: String, stage: AgentStage, deadlineMs: Int
    ) async -> GemmaIntentCandidate? {
        resolveCount += 1
        await Task.yield()
        guard let intent else { return nil }
        return GemmaIntentCandidate(
            id: "fake-candidate", transcript: transcript, stage: stage,
            intent: intent, disposition: disposition, confidence: 0.7,
            latencyMs: 10,
            createdAtMs: 1_767_225_600_000,
            expiresAtMs: 1_767_225_608_000
        )
    }
}

@MainActor
private final class FakeOpenQuestionAnswerer: OpenQuestionAnswering {
    private(set) var submitCount = 0

    func submit(
        _ plan: OpenQuestionPlan,
        completion: @escaping @MainActor (OpenQuestionAnswerResult) -> Void
    ) -> OpenQuestionSubmissionDecision {
        submitCount += 1
        return .started
    }

    func invalidate() {}
}
#endif
