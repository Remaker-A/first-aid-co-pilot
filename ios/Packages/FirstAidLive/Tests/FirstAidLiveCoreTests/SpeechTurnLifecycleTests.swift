import Testing
@testable import FirstAidLiveCore

@Suite("Continuous speech turn lifecycle")
struct SpeechTurnLifecycleTests {
    @Test("a normal endpoint finishes without cancelling and waits for its response")
    func normalEndpointIsGraceful() {
        var lifecycle = SpeechTurnLifecycle()

        #expect(lifecycle.startListening() == [.startRecognition(turnID: 1)])
        lifecycle.notePartial()
        #expect(lifecycle.phase == .capturing)
        #expect(lifecycle.endpointDetected() == [.finishRecognition(turnID: 1)])
        #expect(lifecycle.phase == .finalizing)

        let final = SpeechRecognitionFinal(turnID: 1, text: "他没有反应", confidence: 0.92)
        #expect(lifecycle.finalReceived(text: final.text, confidence: final.confidence) == [
            .deliverFinal(final)
        ])
        #expect(lifecycle.phase == .awaitingResponse)
        #expect(lifecycle.finalReceived(text: final.text, confidence: final.confidence).isEmpty)
    }

    @Test("response playback completes before the next recognition task starts")
    func playbackThenResumes() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()
        _ = lifecycle.endpointDetected()
        _ = lifecycle.finalReceived(text: "他没有反应", confidence: nil)

        lifecycle.responseReady(turnID: 1)
        lifecycle.playbackStarted()
        #expect(lifecycle.phase == .speaking)
        lifecycle.playbackEnded()
        #expect(lifecycle.phase == .cooldown)
        #expect(lifecycle.cooldownExpired() == [.startRecognition(turnID: 2)])
        #expect(lifecycle.phase == .listening)
    }

    @Test("a response with no playback resumes after the start grace")
    func noPlaybackResumesAfterGrace() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()
        _ = lifecycle.endpointDetected()
        _ = lifecycle.finalReceived(text: "未知输入", confidence: nil)

        lifecycle.responseReady(turnID: 1)
        #expect(lifecycle.responseStartGraceExpired() == [.startRecognition(turnID: 2)])
        #expect(lifecycle.phase == .listening)
    }

    @Test("turn timeout asks for a recoverable prompt and never delivers the partial")
    func finalTimeoutDoesNotPromotePartial() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()
        _ = lifecycle.endpointDetected()

        #expect(lifecycle.finalTimedOut() == [
            .recoverableFailure(turnID: 1, reason: .finalTimedOut)
        ])
        #expect(lifecycle.phase == .awaitingResponse)
    }

    @Test("explicit stop is destructive and late finals are ignored")
    func explicitStopCancels() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()

        #expect(lifecycle.stop() == [.cancelRecognition(turnID: 1)])
        #expect(lifecycle.phase == .off)
        #expect(lifecycle.finalReceived(text: "他没有反应", confidence: 0.9).isEmpty)
    }

    @Test("speech playback taking over an active capture cancels the fragment")
    func playbackTakeoverCancelsCapture() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()

        #expect(lifecycle.playbackStarted() == [.cancelRecognition(turnID: 1)])
        #expect(lifecycle.phase == .speaking)
    }

    @Test("a recognizer final arriving before the silence poll is still delivered")
    func spontaneousFinalIsAccepted() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()

        let effects = lifecycle.finalReceived(text: "他没有反应", confidence: 0.88)
        #expect(effects == [
            .deliverFinal(
                SpeechRecognitionFinal(turnID: 1, text: "他没有反应", confidence: 0.88)
            )
        ])
        #expect(lifecycle.phase == .awaitingResponse)
    }

    @Test("a terminal partial recovery keeps its origin through lifecycle delivery")
    func recoveryOriginIsPreserved() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()
        _ = lifecycle.endpointDetected()

        #expect(
            lifecycle.finalReceived(
                text: "现场安全",
                confidence: nil,
                origin: .terminalPartialRecovery
            ) == [
                .deliverFinal(
                    SpeechRecognitionFinal(
                        turnID: 1,
                        text: "现场安全",
                        confidence: nil,
                        origin: .terminalPartialRecovery
                    )
                )
            ]
        )
    }

    @Test("an errored finalization becomes a recoverable failure")
    func finalizingErrorIsRecoverable() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()
        _ = lifecycle.endpointDetected()

        #expect(lifecycle.recognitionEndedWithoutFinal() == [
            .recoverableFailure(turnID: 1, reason: .recognizerEndedWithoutFinal)
        ])
        #expect(lifecycle.phase == .awaitingResponse)
    }

    @Test("an idle recognition task ending rotates without prompting")
    func idleTaskEndRotates() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()

        #expect(lifecycle.recognitionEndedWithoutFinal() == [
            .startRecognition(turnID: 2)
        ])
        #expect(lifecycle.phase == .listening)
    }

    @Test("the response watchdog cannot leave the microphone stuck")
    func responseWatchdogResumes() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()
        _ = lifecycle.endpointDetected()
        _ = lifecycle.finalReceived(text: "他没有反应", confidence: nil)

        #expect(lifecycle.responseWatchdogExpired() == [.startRecognition(turnID: 2)])
        #expect(lifecycle.phase == .listening)
    }

    @Test("a fatal recognition failure cancels the task and enters error")
    func fatalFailureCancels() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        lifecycle.notePartial()

        #expect(lifecycle.fail() == [.cancelRecognition(turnID: 1)])
        #expect(lifecycle.phase == .error)
    }

    @Test("an explicit retry can recover from the error phase")
    func retryAfterFatalFailureStartsFreshTurn() {
        var lifecycle = SpeechTurnLifecycle()
        _ = lifecycle.startListening()
        _ = lifecycle.fail()

        #expect(lifecycle.startListening() == [.startRecognition(turnID: 2)])
        #expect(lifecycle.phase == .listening)
    }
}
