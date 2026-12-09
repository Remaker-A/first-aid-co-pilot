import Testing
import FirstAidDomain
import FirstAidEngine
@testable import FirstAidLiveCore

/// Drives a whole rescue through `LiveSession` the way the app does, and pins the
/// stage after each turn.
///
/// This is the test that proves M1 wired anything at all. Every individual piece
/// -- the reducer, the transition table, the validator -- already has its own
/// conformance suite in FirstAidCore; what was never covered is whether the app
/// layer feeds them events they actually accept. Three of the five buttons take a
/// non-obvious reducer path (metadata, device_state, cpr_quality rather than an
/// intent), and getting any of them wrong produces a coach that repeats the same
/// instruction forever instead of crashing.
@Suite("Live session walkthrough")
struct LiveSessionWalkthroughTests {

    /// A deterministic clock so throttle cooldowns are steered rather than raced.
    ///
    /// Time is advanced by 10s between turns for a specific reason: several stage
    /// actions carry `min_interval_ms` (S8's assistance branches use 15000, S7's
    /// continue branch 8000). Running the script at t=0 would let
    /// `ThrottleChecker` suppress actions and make the test assert on nil for
    /// reasons that have nothing to do with the wiring under test.
    private func harness() -> (LiveSession, PerceptionEventFactory, MutableClock) {
        let clock = MutableClock(epochMs: 1_767_225_600_000)  // 2026-01-01T00:00:00Z
        let ids = SequentialIDGenerator()
        let session = LiveSession(sessionID: "sess_walkthrough", clock: clock, idGenerator: ids)
        let events = PerceptionEventFactory(
            sessionID: session.sessionID, clock: clock, idGenerator: ids
        )
        return (session, events, clock)
    }

    @Test("A scripted rescue walks S0 through S9")
    func fullWalkthrough() throws {
        let (session, events, clock) = harness()

        func step(_ event: PerceptionEvent) -> AgentTurnResult {
            let result = session.submit(event)
            clock.advance(ms: 10_000)
            return result
        }

        // S0 -> S1. `session_started` also confirms adult scope; without it every
        // later decision is OUT_OF_SCOPE and the flow never leaves S1.
        var result = step(events.sessionStarted())
        #expect(result.state.currentStage == .s1SceneSafe)
        #expect(result.state.scope.adultLikely.resolved == true)

        // S1 -> S2 on the scene-safe button (metadata path).
        result = step(events.button(.markSceneSafe, stage: .s1SceneSafe))
        #expect(result.state.scope.sceneSafe.resolved == true)
        #expect(result.state.currentStage == .s2CheckResponse)

        // S2 -> S3 on unresponsive (intent path).
        result = step(events.button(.markUnresponsive, stage: .s2CheckResponse))
        #expect(result.state.confirmedFacts.responsive.resolved == false)
        #expect(result.state.currentStage == .s3CheckBreathing)

        // S3 -> S4. Needs both a breathing observation and a START_CPR decision.
        result = step(events.button(.markNoNormalBreathing, stage: .s3CheckBreathing))
        #expect(result.state.confirmedFacts.normalBreathing.resolved == false)
        #expect(result.transition.decision == .startCpr)
        #expect(result.state.currentStage == .s4SuspectedArrest)

        // S4 -> S5. No new information needed; the decision alone advances it, so
        // any event will do. The engine stamps `suspected_cardiac_arrest` here.
        result = step(events.intentEvent(.suspectedCardiacArrest, stage: .s4SuspectedArrest))
        #expect(result.state.currentStage == .s5CallEmergency)
        #expect(result.state.confirmedFacts.suspectedCardiacArrest)

        // S5 must carry the 120 briefing script, which only exists because
        // `LiveSession` injects `callBriefGenerator`. A nil here means the
        // rescuer sees "正在呼叫 120" with nothing to read out.
        let s5Action = try #require(result.action)
        let s5JSON = JSONValue.encodingOrEmpty(s5Action)
        #expect(s5JSON["call_brief"] != nil && s5JSON["call_brief"] != .null)
        let briefingScript = s5JSON["tool_actions"]?.arrayValue?
            .first { $0["type"]?.stringValue == "emergency_call" }?["briefing"]?["script"]?.stringValue
        #expect(briefingScript?.isEmpty == false)

        // A completed GPS lookup at S5 must rebuild the dispatcher script from
        // the updated session state; otherwise the open call sheet keeps only
        // the manual-location briefing.
        let sample = EmergencyLocationSample(
            addressLine: "人民大道 200 号",
            latitude: 31.2304,
            longitude: 121.4737,
            accuracyM: 8,
            capturedAt: "2026-08-11T10:00:00Z"
        )
        result = step(events.attachedGPSLocation(sample))
        let refreshedJSON = JSONValue.encodingOrEmpty(try #require(result.action))
        let refreshedScript = refreshedJSON["call_brief"]?["script"]?.stringValue ?? ""
        #expect(refreshedScript.contains("人民大道 200 号"))
        #expect(refreshedScript.contains("定位精度约8米"))

        // S5 -> S6 on "已拨打120" (device_state path, which persists as
        // tool_state.emergency_call_status).
        result = step(events.button(.markEmergencyCalled, stage: .s5CallEmergency))
        #expect(result.state.toolState.emergencyCallStatus == "started")
        #expect(result.state.currentStage == .s6CprReady)

        // S6 -> S7 on "开始按压" (cpr_quality path -- there is no "ready" fact).
        result = step(events.button(.markCprReady, stage: .s6CprReady))
        #expect(result.state.cprState.started)
        #expect(result.state.currentStage == .s7CprLoop)
        #expect(result.action?.intent == "start_cpr_loop")

        // S7 -> S8 when the AED arrives.
        result = step(events.intentEvent(.aedAvailable, stage: .s7CprLoop))
        #expect(result.state.currentStage == .s8Assistance)

        // S8 -> S7 on resuming compressions.
        result = step(events.intentEvent(Intent("continue_cpr"), stage: .s8Assistance))
        #expect(result.state.currentStage == .s7CprLoop)

        // Handover outranks every stage.
        result = step(events.handoverRequested())
        #expect(result.state.currentStage == .s9Handover)
        #expect(result.state.toolState.handoverGenerated)
    }

    /// Pins the button-loss defect and the escape hatch from it.
    ///
    /// The state machine attaches the tap affordance as `ui.primary_button`;
    /// `ActionValidator.normalizeUi` reads only `ui.primary_action` and nothing
    /// maps between them, so the *validated* action -- the one the dispatcher and
    /// therefore the UI sees -- has no button at all. `AgentTurnResult.candidate`
    /// is the pre-validation action and still carries it.
    ///
    /// Both halves are asserted deliberately. If the rule layer is ever fixed
    /// upstream (in `src/engine/actionValidator.js` and here together, with the
    /// conformance corpus regenerated), the second expectation turns red and
    /// tells whoever did it that the app-layer compensation in
    /// `LiveSessionViewModel.restoringPrimaryButton` can be deleted.
    @Test("The primary button survives on the candidate but not on the validated action")
    func primaryButtonIsOnlyOnTheCandidate() throws {
        let (session, events, clock) = harness()

        func step(_ event: PerceptionEvent) -> AgentTurnResult {
            let result = session.submit(event)
            clock.advance(ms: 10_000)
            return result
        }

        _ = step(events.sessionStarted())
        _ = step(events.button(.markSceneSafe, stage: .s1SceneSafe))
        _ = step(events.button(.markUnresponsive, stage: .s2CheckResponse))
        _ = step(events.button(.markNoNormalBreathing, stage: .s3CheckBreathing))
        let atS5 = step(events.intentEvent(.suspectedCardiacArrest, stage: .s4SuspectedArrest))
        #expect(atS5.state.currentStage == .s5CallEmergency)

        // The candidate has it.
        let candidate = JSONValue.encodingOrEmpty(try #require(atS5.candidate))
        #expect(candidate["ui"]?["primary_button"]?["action"]?.stringValue == "mark_emergency_called")
        #expect(candidate["ui"]?["primary_button"]?["label"]?.stringValue == "已拨打120")

        // The validated action does not -- under either spelling.
        let validated = JSONValue.encodingOrEmpty(try #require(atS5.action))
        let button = validated["ui"]?["primary_button"] ?? .null
        let action = validated["ui"]?["primary_action"] ?? .null
        #expect(button == .null)
        #expect(action == .null)
    }

    /// Reproduces the field report: speech worked, then the coach got stuck
    /// repeating 「我会继续给你一步一步提示」 forever.
    ///
    /// The cause is not the microphone. It is that a perception event arrived
    /// before `session_started`, so `scope.adult_likely` was never confirmed.
    /// `CprStartRule.decide` returns OUT_OF_SCOPE for an unconfirmed adult scope,
    /// `StageTransition.next` returns the *current* stage on OUT_OF_SCOPE, and no
    /// stage of the machine ever asks for `adult_likely` -- so the session is
    /// frozen at S0 permanently. Every turn then emits `out_of_scope_adult_cpr`,
    /// which `allowed_intents.json` does not list for S0_INIT, so the validator
    /// replaces it with `fallback_template`. Same sentence, forever.
    ///
    /// Turning the microphone on and speaking is a perfectly natural way to start
    /// using the app, which makes this trivially reachable.
    @Test("Speaking before the session starts freezes the flow at S0 forever")
    func inputBeforeSessionStartFreezes() {
        let (session, events, clock) = harness()

        // No `sessionStarted()`: the rescuer tapped the mic and talked.
        let (spoken, resolved) = events.transcript(
            "他没有反应", stage: .s0Init, asrConfidence: 0.95
        )
        // The transcript itself resolves fine -- speech is not the problem.
        #expect(resolved.intent == .patientUnresponsive)

        var result = session.submit(spoken)
        clock.advance(ms: 60_000)
        #expect(result.transition.decision == .outOfScope)
        #expect(result.state.currentStage == .s0Init)
        #expect(result.action?.intent == "fallback_template")

        // And it never recovers on its own, however much the rescuer says.
        for phrase in ["他没有呼吸", "他不动了", "怎么办"] {
            let (event, _) = events.transcript(phrase, stage: .s0Init, asrConfidence: 0.95)
            result = session.submit(event)
            clock.advance(ms: 60_000)
            #expect(result.state.currentStage == .s0Init)
            #expect(result.action?.intent == "fallback_template")
        }
    }

    @Test("S9 asks for the report, then confirms it once told the report exists")
    func handoverIsTwoTurns() throws {
        let (session, events, clock) = harness()
        _ = session.submit(events.sessionStarted())
        clock.advance(ms: 10_000)

        let requested = session.submit(events.handoverRequested())
        clock.advance(ms: 10_000)
        #expect(requested.action?.intent == "generate_handover_report")

        let toolTypes = (JSONValue.encodingOrEmpty(try #require(requested.action))["tool_actions"]?
            .arrayValue ?? []).compactMap { $0["type"]?.stringValue }
        #expect(toolTypes.contains("generate_handover_report"))

        // The report itself must be non-empty even from this near-empty session:
        // a blank handover is indistinguishable from a crashed generator.
        let report = session.generateHandoverReport()
        #expect(!report.text.isEmpty)
        #expect(report.json.sessionId == "sess_walkthrough")

        let confirmed = session.submit(events.handoverReportGenerated())
        #expect(confirmed.action?.intent == "explain_handover")
    }

    @Test("S9 stays silent after the report-ready confirmation")
    func handoverDoesNotRepeatForLaterEvents() throws {
        let (session, events, clock) = harness()
        _ = session.submit(events.sessionStarted())
        clock.advance(ms: 10_000)

        let requested = session.submit(events.handoverRequested())
        #expect(requested.action?.intent == "generate_handover_report")
        clock.advance(ms: 10_000)

        let duplicateArrival = session.submit(events.handoverRequested())
        #expect(duplicateArrival.action == nil)
        clock.advance(ms: 10_000)

        let confirmed = session.submit(events.handoverReportGenerated())
        #expect(confirmed.action?.intent == "explain_handover")
        clock.advance(ms: 10_000)

        let lateEvent = session.submit(events.toolResult(type: "unrelated_device_update"))
        #expect(lateEvent.state.currentStage == .s9Handover)
        #expect(lateEvent.action == nil)
    }

    @Test("An unconfirmed adult scope freezes the flow at S0 and never advances")
    func nonAdultScopeIsOutOfScope() throws {
        let (session, events, clock) = harness()

        // The inverse of the walkthrough's first line: what happens when the
        // patient is not a confirmed adult. `StageTransition.next` returns the
        // *current* stage on an OUT_OF_SCOPE decision, and the decision is
        // already out of scope on the opening event -- so the session freezes at
        // S0 without ever emitting the S1 scene-safety instruction.
        var result = session.submit(events.sessionStarted(adultLikely: false))
        clock.advance(ms: 10_000)
        #expect(result.transition.decision == .outOfScope)
        #expect(result.state.currentStage == .s0Init)

        // Still frozen after further input: no button can unstick it, which is
        // the intended behaviour -- this build only covers adult CPR.
        result = session.submit(events.button(.markSceneSafe, stage: .s0Init))
        clock.advance(ms: 10_000)
        #expect(result.transition.decision == .outOfScope)
        #expect(result.state.currentStage == .s0Init)

        // Note the intent is `fallback_template`, NOT `out_of_scope_adult_cpr`.
        // The state machine does emit the out-of-scope action, but it stamps it
        // with the current stage (S0_INIT), and `allowed_intents.json` does not
        // list `out_of_scope_adult_cpr` for S0_INIT -- so `ActionValidator`
        // rejects it and substitutes the generic fallback. The rescuer is still
        // told something, but not the specific 「本版本只支持成人 CPR 指导，请立即
        // 呼叫 120」 line the state machine wrote. That is a FirstAidCore/knowledge
        // table question, not an app-layer one; pinned here so the app layer
        // notices if it ever changes.
        #expect(result.action?.intent == "fallback_template")
    }

    @Test("A spoken report routes through IntentResolver and reduces the same fact")
    func transcriptDrivesTheFlow() throws {
        let (session, events, clock) = harness()
        _ = session.submit(events.sessionStarted())
        clock.advance(ms: 10_000)
        _ = session.submit(events.button(.markSceneSafe, stage: .s1SceneSafe))
        clock.advance(ms: 10_000)

        // Same transition as the `mark_unresponsive` button, but reached through
        // the regex router rather than a tap.
        let (event, resolved) = events.transcript(
            "他没有反应", stage: .s2CheckResponse, asrConfidence: 0.92
        )
        #expect(resolved.intent == .patientUnresponsive)

        let result = session.submit(event)
        #expect(result.state.confirmedFacts.responsive.resolved == false)
        #expect(result.state.currentStage == .s3CheckBreathing)
    }
}
