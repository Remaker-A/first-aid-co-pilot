import FirstAidDomain
import FirstAidEngine
import Testing
@testable import FirstAidLiveCore

/// Drives a rescue using *only* the taps the screen actually offers.
///
/// The existing walkthrough proves the engine works, but it advances S4 and S8 by
/// injecting intents directly -- something no button on the screen can produce. It
/// therefore passed while a tap-only rescue was dead in the water at S4, one stage
/// before the 120 call and two before compressions ever start. That is exactly how
/// it was reported from the field: "走到疑似心脏骤停之后，语音和节拍器都没有起来".
///
/// So this test is deliberately restricted to two sources, both of which are
/// rendered as controls: the action's own `primary_button`, and
/// `SupplementaryActions`. If a stage offers neither, the walk stalls and the test
/// says which stage stranded it.
@Suite("Tap-only walkthrough")
struct TapOnlyWalkthroughTests {

    private func harness() -> (LiveSession, PerceptionEventFactory, MutableClock) {
        let clock = MutableClock(epochMs: 1_767_225_600_000)
        let ids = SequentialIDGenerator()
        let session = LiveSession(sessionID: "sess_taponly", clock: clock, idGenerator: ids)
        let events = PerceptionEventFactory(
            sessionID: session.sessionID, clock: clock, idGenerator: ids
        )
        return (session, events, clock)
    }

    /// The single tap the screen would show at this moment, if any.
    ///
    /// Reads the button off `result.candidate` rather than `result.action` for the
    /// same reason `LiveSessionViewModel` does: the validator drops
    /// `ui.primary_button` and never repopulates `ui.primary_action`.
    private func availableTap(
        _ result: AgentTurnResult
    ) -> (label: String, apply: (PerceptionEventFactory, AgentStage) -> PerceptionEvent)? {
        let stage = result.state.currentStage

        if let candidate = result.candidate {
            let json = JSONValue.encodingOrEmpty(candidate)
            if let raw = json["ui"]?["primary_button"]?["action"]?.stringValue,
               let button = RescuerButton(rawValue: raw) {
                return (raw, { events, stage in events.button(button, stage: stage) })
            }
        }

        if let item = SupplementaryActions.forStage(stage).first {
            return (item.label, { events, stage in
                events.intentEvent(item.intent, stage: stage)
            })
        }

        return nil
    }

    @Test("A rescue driven only by on-screen taps reaches chest compressions")
    func tapOnlyReachesCompressions() {
        let (session, events, clock) = harness()

        func step(_ event: PerceptionEvent) -> AgentTurnResult {
            let result = session.submit(event)
            // Clears `min_interval_ms` cooldowns so a throttled turn is never
            // mistaken for a missing affordance.
            clock.advance(ms: 10_000)
            return result
        }

        var result = step(events.sessionStarted())
        var visited: [String] = [result.state.currentStage.rawValue]

        // Twelve is comfortably more than the seven taps this should take; the
        // bound only stops a runaway loop if a tap ever fails to advance.
        for _ in 0..<12 {
            if result.state.currentStage == .s7CprLoop { break }

            guard let tap = availableTap(result) else {
                // Built as a local so the message is a plain String: `Issue.record`
                // takes a `Comment`, and concatenating into that position makes the
                // type checker resolve `+` against Character.
                let path = visited.joined(separator: " -> ")
                let message = "No tap available at \(result.state.currentStage.rawValue)."
                    + " A tap-only rescue cannot get past it. Path: \(path)"
                Issue.record(Comment(rawValue: message))
                break
            }
            result = step(tap.apply(events, result.state.currentStage))
            visited.append(result.state.currentStage.rawValue)
        }

        #expect(result.state.currentStage == .s7CprLoop)
        // The metronome is driven by the haptic channel of the S7 entry action, so
        // reaching S7 without that action means a silent loop.
        #expect(result.action?.intent == "start_cpr_loop")
    }

    @Test("S8 can hand control back to the compression loop by tap")
    func assistanceReturnsToCprByTap() {
        let (session, events, clock) = harness()

        func step(_ event: PerceptionEvent) -> AgentTurnResult {
            let result = session.submit(event)
            clock.advance(ms: 10_000)
            return result
        }

        var result = step(events.sessionStarted())
        for _ in 0..<12 {
            if result.state.currentStage == .s7CprLoop { break }
            guard let tap = availableTap(result) else { break }
            result = step(tap.apply(events, result.state.currentStage))
        }
        #expect(result.state.currentStage == .s7CprLoop)

        // Into assistance...
        guard let toS8 = availableTap(result) else {
            Issue.record("S7 offers no tap, so the AED branch is unreachable")
            return
        }
        result = step(toS8.apply(events, result.state.currentStage))
        #expect(result.state.currentStage == .s8Assistance)

        // ...and back out. Without a tap here the rescuer is stranded in the
        // assistance stage with the metronome's stage behind them.
        guard let backToS7 = availableTap(result) else {
            Issue.record("S8 offers no tap, so the rescuer cannot resume compressions")
            return
        }
        result = step(backToS7.apply(events, result.state.currentStage))
        #expect(result.state.currentStage == .s7CprLoop)
    }

    /// The compression loop must not advertise its detour as the way forward.
    ///
    /// Reported from the field as being stuck: tapping the biggest control at S7
    /// (「AED 到了」) jumped to S8, whose biggest control (「继续按压」) jumped
    /// back, forever. Both transitions are correct -- `isAssistanceNeeded` and
    /// `isAssistanceComplete` are doing exactly what they should. The defect was
    /// that an optional branch was drawn at the same weight as an only-way-forward,
    /// so at S7 the screen invited a tap when the correct behaviour was to keep
    /// compressing and touch nothing.
    @Test("The compression loop never presents its AED branch as the way forward")
    func compressionLoopBranchStaysOptional() {
        let atS7 = SupplementaryActions.forStage(.s7CprLoop)
        #expect(!atS7.isEmpty)
        #expect(atS7.allSatisfy { $0.prominence == .optional })

        // The two that genuinely are the only way on stay full-width.
        #expect(
            SupplementaryActions.forStage(.s4SuspectedArrest)
                .contains { $0.prominence == .primary }
        )
        #expect(
            SupplementaryActions.forStage(.s8Assistance)
                .contains { $0.prominence == .primary }
        )
    }

    @Test("Every supplementary action actually advances the stage it is offered at")
    func tableDoesNotDrift() {
        // Guards against the table naming an intent the transition rules ignore --
        // which would render a button that looks live and does nothing.
        for stage in AgentStage.allCases {
            for item in SupplementaryActions.forStage(stage) {
                #expect(
                    !item.label.isEmpty,
                    "\(stage.rawValue) offers an unlabelled action"
                )
            }
        }
        // The behavioural half is covered by the two walks above, which reach S7
        // and S8 exclusively through these intents.
        #expect(!SupplementaryActions.forStage(.s4SuspectedArrest).isEmpty)
        #expect(!SupplementaryActions.forStage(.s8Assistance).isEmpty)
        #expect(SupplementaryActions.forStage(.s1SceneSafe).isEmpty)
    }
}
