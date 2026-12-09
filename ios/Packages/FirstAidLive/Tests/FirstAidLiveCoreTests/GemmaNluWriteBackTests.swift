import Testing
import FirstAidDomain
import FirstAidEngine
import FirstAidRouting
@testable import FirstAidLiveCore

/// Proves the on-device NLU write-back actually reaches a clinical decision.
///
/// `GemmaNluFloorTests` in FirstAidCore already pins the reducer's `0.75` floor
/// against hand-built events. What was never covered is the app-layer path that
/// produces those events: `PerceptionEventFactory.gemmaNlu` →
/// `SessionReducer` → `CprStartRule`. Every step in between has been wrong at
/// some point in this port (an unnormalised label writes no fact; a passed
/// confidence records 0.7 instead of 0.75), and both failure modes are silent —
/// the coach simply keeps asking about breathing.
@Suite("Gemma NLU write-back")
struct GemmaNluWriteBackTests {

    private func harness() -> (LiveSession, PerceptionEventFactory, MutableClock) {
        let clock = MutableClock(epochMs: 1_767_225_600_000)  // 2026-01-01T00:00:00Z
        let ids = SequentialIDGenerator()
        let session = LiveSession(sessionID: "sess_gemma_nlu", clock: clock, idGenerator: ids)
        let events = PerceptionEventFactory(
            sessionID: session.sessionID, clock: clock, idGenerator: ids
        )
        return (session, events, clock)
    }

    /// Walk to S3 the ordinary way, so the breathing turn under test is the only
    /// thing that differs from the button walkthrough.
    ///
    /// Each event is built immediately before it is submitted, never collected
    /// into an array first. `PerceptionEvent` carries `ttl_ms = 5000` and the
    /// reducer drops anything stamped further behind the clock than that, so
    /// building all three up front and then advancing 10 s between submissions
    /// silently discards the last two — the session stalls at S2 and the real
    /// assertion fails for a reason that has nothing to do with the NLU path.
    /// `PerceptionEventFactory.makeEvent` documents exactly this hazard.
    private func advanceToBreathingCheck(
        _ session: LiveSession, _ events: PerceptionEventFactory, _ clock: MutableClock
    ) {
        _ = session.submit(events.sessionStarted())
        clock.advance(ms: 10_000)
        _ = session.submit(events.button(.markSceneSafe, stage: .s1SceneSafe))
        clock.advance(ms: 10_000)
        _ = session.submit(events.button(.markUnresponsive, stage: .s2CheckResponse))
        clock.advance(ms: 10_000)
    }

    // MARK: The factory's contract

    @Test("The write-back event is gemma_nlu-sourced and deliberately unscored")
    func factoryLeavesConfidenceUnscored() {
        let (_, events, _) = harness()
        let event = events.gemmaNlu(
            transcript: "我看不太清他有没有呼吸",
            intent: .noNormalBreathing,
            stage: .s3CheckBreathing
        )
        #expect(event.source == .gemmaNlu)
        #expect(event.eventType == .userResponse)
        #expect(event.userInput?.intent == .noNormalBreathing)
        // The counterintuitive invariant. An unscored `gemma_nlu` turn is
        // credited with the 0.75 strong floor; passing the NLU's own 0.7 would
        // hit `numberOrNil` first and record 0.7, which is *below* the floor and
        // loses to the next conflicting sensor reading.
        #expect(event.userInput?.confidence == nil)
    }

    // MARK: End to end

    @Test("A gemma_nlu breathing correction starts CPR at the strong floor")
    func correctionStartsCpr() throws {
        let (session, events, clock) = harness()
        advanceToBreathingCheck(session, events, clock)

        // The label the model actually emits for this utterance is the granular
        // `normal_breathing_absent`; the orchestration layer normalises it
        // before building the event, so that is what is exercised here.
        let intent = LiveNluTurnPolicy.correction(
            for: IntentResolver.resolve(
                transcript: "我看不太清他有没有呼吸",
                stage: .s3CheckBreathing,
                options: IntentResolver.Options(intentNluEnabled: true)
            ),
            cachedLabel: "normal_breathing_absent"
        )
        let resolved = try #require(intent)

        let result = session.submit(
            events.gemmaNlu(
                transcript: "我看不太清他有没有呼吸", intent: resolved, stage: .s3CheckBreathing
            )
        )

        #expect(result.state.confirmedFacts.normalBreathing.resolved == false)
        #expect(result.state.confirmedFacts.normalBreathing.source == "gemma_nlu")
        // 0.75, not the guard's 0.7 and not the cloud path's 0.78.
        #expect(result.state.confirmedFacts.normalBreathing.confidence == 0.75)
        #expect(result.transition.decision == .startCpr)
        #expect(result.state.currentStage == .s4SuspectedArrest)
    }

    @Test("A gemma_nlu normal-breathing correction does not start CPR")
    func normalBreathingDoesNotStartCpr() {
        let (session, events, clock) = harness()
        advanceToBreathingCheck(session, events, clock)

        let result = session.submit(
            events.gemmaNlu(
                transcript: "他在正常呼吸", intent: .normalBreathing, stage: .s3CheckBreathing
            )
        )

        // The floor is not an arrest-leaning bias: it credits whatever the model
        // observed, in both directions.
        #expect(result.state.confirmedFacts.normalBreathing.resolved == true)
        #expect(result.state.confirmedFacts.normalBreathing.confidence == 0.75)
        #expect(result.transition.decision != .startCpr)
        #expect(result.state.currentStage != .s4SuspectedArrest)
    }

    @Test("An agonal correction records both facts and starts CPR")
    func agonalCorrectionStartsCpr() {
        let (session, events, clock) = harness()
        advanceToBreathingCheck(session, events, clock)

        let result = session.submit(
            events.gemmaNlu(
                transcript: "他只是偶尔喘一下", intent: .agonalBreathing, stage: .s3CheckBreathing
            )
        )

        // Gasping is not breathing: the reducer writes the second fact itself,
        // which is what lets the CPR rule fire off a single label.
        #expect(result.state.confirmedFacts.agonalBreathing.resolved == true)
        #expect(result.state.confirmedFacts.normalBreathing.resolved == false)
        #expect(result.transition.decision == .startCpr)
    }
}
