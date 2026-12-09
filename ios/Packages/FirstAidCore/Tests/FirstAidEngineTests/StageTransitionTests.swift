import Testing
import FirstAidDomain
@testable import FirstAidEngine

/// Pins the S0-S9 transition table and the CPR go/no-go decision.
///
/// Every expected value here was produced by running the real `getNextStage` and
/// `decideCprStart` in Node and pasting the result — not by reading the code. The
/// generator lived at /tmp/smgen.mjs and drove the same 36 scenarios.
@Suite("Stage transitions")
struct StageTransitionTests {

    // MARK: - Builders

    /// Builds a state directly, bypassing the reducer, so a transition can be probed
    /// in isolation from how the facts got there.
    private func state(
        stage: AgentStage = .s0Init,
        adult: Bool? = nil,
        sceneSafe: Bool? = nil,
        responsive: Bool? = nil,
        normalBreathing: Bool? = nil,
        agonalBreathing: Bool? = nil,
        breathingSource: String? = nil,
        recheckRequired: Bool = false,
        conflicts: [JSONValue] = [],
        emergencyCallStatus: String = "not_started",
        cprStarted: Bool = false
    ) -> SessionState {
        var s = SessionState.initial(timestamp: "2026-01-01T00:00:00.000Z")
        s.currentStage = stage
        s.scope.adultLikely = FactSlot(value: adult.map { .known($0) } ?? .unknown)
        s.scope.sceneSafe = FactSlot(value: sceneSafe.map { .known($0) } ?? .unknown)
        s.confirmedFacts.responsive = FactSlot(value: responsive.map { .known($0) } ?? .unknown)
        s.confirmedFacts.normalBreathing = FactSlot(value: normalBreathing.map { .known($0) } ?? .unknown)
        s.confirmedFacts.agonalBreathing = FactSlot(value: agonalBreathing.map { .known($0) } ?? .unknown)
        s.confirmedFacts.breathingSource = breathingSource
        s.confirmedFacts.recheckRequired = recheckRequired
        s.confirmedFacts.conflicts = conflicts
        s.toolState.emergencyCallStatus = emergencyCallStatus
        s.cprState.started = cprStarted
        return s
    }

    private func event(
        type: EventType = .userResponse,
        source: EventSource = .stt,
        intent: Intent? = nil,
        metadata: [String: JSONValue] = [:],
        quality: JSONValue? = nil,
        rescuerState: JSONValue? = nil,
        deviceState: JSONValue? = nil
    ) -> PerceptionEvent {
        PerceptionEvent(
            eventID: "e1",
            timestamp: "2026-01-01T00:00:01.000Z",
            source: source,
            eventType: type,
            userInput: intent.map { UserInput(intent: $0) },
            cprQuality: quality,
            rescuerState: rescuerState,
            deviceState: deviceState,
            metadata: metadata
        )
    }

    /// Convenience: run the real decision then the transition, as the pipeline does.
    private func advance(_ s: SessionState, _ e: PerceptionEvent? = nil) -> AgentStage {
        StageTransition.next(state: s, event: e, decision: CprStartRule.decide(s))
    }

    // MARK: - The funnel, S0 through S7

    @Test("S0 always advances to scene safety")
    func s0Advances() {
        #expect(advance(state(stage: .s0Init, adult: true)) == .s1SceneSafe)
    }

    @Test("S1 waits for scene safety, from either state or event")
    func s1WaitsForSceneSafe() {
        #expect(advance(state(stage: .s1SceneSafe, adult: true)) == .s1SceneSafe)
        #expect(advance(state(stage: .s1SceneSafe, adult: true, sceneSafe: true)) == .s2CheckResponse)
        // The event metadata path exists so a one-tap "scene is safe" button works
        // without first round-tripping through the reducer.
        #expect(
            advance(state(stage: .s1SceneSafe, adult: true), event(metadata: ["scene_safe": .bool(true)]))
                == .s2CheckResponse
        )
    }

    /// The three-way branch that justifies `responsive` being a Tristate: unknown
    /// must hold position and re-ask, not fall through to either answer.
    @Test("S2 branches three ways on responsiveness")
    func s2BranchesThreeWays() {
        #expect(advance(state(stage: .s2CheckResponse, adult: true)) == .s2CheckResponse)
        #expect(advance(state(stage: .s2CheckResponse, adult: true, responsive: true)) == .monitorResponse)
        #expect(advance(state(stage: .s2CheckResponse, adult: true, responsive: false)) == .s3CheckBreathing)
    }

    /// S3 requires BOTH a breathing observation and a START_CPR decision. A bare
    /// decision without an observation must not advance: absence of a breathing
    /// report is not evidence of arrest.
    @Test("S3 needs an observation as well as the decision")
    func s3NeedsObservationAndDecision() {
        #expect(
            advance(state(stage: .s3CheckBreathing, adult: true, responsive: false, normalBreathing: true))
                == .monitorBreathing
        )
        // Unresponsive, breathing unknown: decision is PREPARE_EMERGENCY_CALL, so stay.
        #expect(
            advance(state(stage: .s3CheckBreathing, adult: true, responsive: false))
                == .s3CheckBreathing
        )
        #expect(
            advance(state(
                stage: .s3CheckBreathing, adult: true, responsive: false,
                normalBreathing: false, breathingSource: "stt"
            )) == .s4SuspectedArrest
        )
    }

    /// `hasBreathingObservation` tested directly, because the S3 conjunction that
    /// uses it is unreachable: START_CPR already implies `normalBreathing == false`
    /// or `agonal == true`, and either satisfies this predicate. Exhaustive search
    /// over all 243 fact combinations found zero states where START_CPR holds without
    /// an observation, in the Node core as well. The conjunction is kept as a
    /// defensive guard mirroring the JS, so the predicate is pinned on its own.
    ///
    /// The `breathingSource != nil` clause is the load-bearing one: it is set even
    /// when the observation resolved to unknown, distinguishing "we looked and could
    /// not tell" from "nobody has looked yet".
    @Test("a touched-but-unresolved breathing slot still counts as observed")
    func breathingObservationDistinguishesUnknownFromAbsent() {
        var untouched = SessionState.ConfirmedFacts()
        #expect(StageTransition.hasBreathingObservation(untouched) == false)

        // Looked, could not tell: source recorded, value still unknown.
        untouched.breathingSource = "vision_pose"
        #expect(StageTransition.hasBreathingObservation(untouched) == true)

        var resolved = SessionState.ConfirmedFacts()
        resolved.normalBreathing = FactSlot(value: .known(true))
        #expect(StageTransition.hasBreathingObservation(resolved) == true)

        var agonal = SessionState.ConfirmedFacts()
        agonal.agonalBreathing = FactSlot(value: .known(true))
        #expect(StageTransition.hasBreathingObservation(agonal) == true)

        // Agonal explicitly false is not, by itself, an observation of breathing.
        var agonalFalse = SessionState.ConfirmedFacts()
        agonalFalse.agonalBreathing = FactSlot(value: .known(false))
        #expect(StageTransition.hasBreathingObservation(agonalFalse) == false)
    }

    /// Agonal gasping is the most commonly missed sign of arrest; it must count as
    /// "no normal breathing" and open the funnel on its own.
    @Test("agonal breathing alone advances to suspected arrest")
    func agonalBreathingAdvances() {
        let s = state(stage: .s3CheckBreathing, adult: true, responsive: false, agonalBreathing: true)
        #expect(CprStartRule.decide(s) == .startCpr)
        #expect(advance(s) == .s4SuspectedArrest)
    }

    @Test("S4 advances only on START_CPR")
    func s4RequiresStartCpr() {
        #expect(
            advance(state(stage: .s4SuspectedArrest, adult: true, responsive: false, normalBreathing: false))
                == .s5CallEmergency
        )
    }

    /// The call counts from `started`, not `connected` — waiting for a connection
    /// before permitting compressions would cost chest-compression time.
    @Test("S5 advances once the call is placed")
    func s5AdvancesOnCallStarted() {
        let base = state(stage: .s5CallEmergency, adult: true, responsive: false, normalBreathing: false)
        #expect(advance(base) == .s5CallEmergency)

        var started = base
        started.toolState.emergencyCallStatus = "started"
        #expect(advance(started) == .s6CprReady)

        // Or the rescuer reports having called themselves.
        #expect(advance(base, event(intent: .emergencyCalled)) == .s6CprReady)
    }

    @Test("S6 advances when compressions begin")
    func s6AdvancesOnCompressions() {
        let base = state(stage: .s6CprReady, adult: true, responsive: false, normalBreathing: false)
        #expect(advance(base) == .s6CprReady)

        var started = base
        started.cprState.started = true
        #expect(advance(started) == .s7CprLoop)

        // A vision-derived quality reading is enough on its own.
        #expect(
            advance(base, event(
                type: .cprQualityUpdate, source: .visionCpr,
                quality: .object(["compression_rate": .int(110)])
            )) == .s7CprLoop
        )
    }

    // MARK: - ROSC and its reversibility

    /// Return of spontaneous circulation must stop compressions. On Android this path
    /// was unreachable by voice for months because the router never emitted these
    /// intents — the reason the cross-language corpus exists.
    @Test("ROSC exits the CPR loop", arguments: [
        Intent.signsOfLife, .patientRecovered, .patientResponsive, .normalBreathing,
    ])
    func roscExitsCprLoop(intent: Intent) {
        let s = state(stage: .s7CprLoop, adult: true, responsive: false, normalBreathing: false)
        #expect(advance(s, event(intent: intent)) == .monitorBreathing)
    }

    @Test("ROSC is also recognised from metadata and patient state")
    func roscFromNonIntentSources() {
        let s = state(stage: .s7CprLoop, adult: true, responsive: false, normalBreathing: false)
        #expect(advance(s, event(metadata: ["signs_of_life": .bool(true)])) == .monitorBreathing)

        var e = event()
        e.patientState = PatientState(signsOfLife: .known(true))
        #expect(advance(s, e) == .monitorBreathing)
    }

    /// Deliberately low-threshold: under-triggering means a re-arrested patient goes
    /// uncompressed, which is far worse than resuming a few seconds early.
    @Test("monitoring is reversible back into compressions", arguments: [
        Intent("continue_cpr"), .noNormalBreathing, .agonalBreathing,
        .patientUnresponsive, .compressionsReported,
    ])
    func monitorReentersCprLoop(intent: Intent) {
        let s = state(stage: .monitorBreathing, adult: true, responsive: false, normalBreathing: true)
        #expect(advance(s, event(intent: intent)) == .s7CprLoop)
    }

    @Test("monitoring holds without a restart signal")
    func monitorHoldsWithoutRestart() {
        #expect(
            advance(state(stage: .monitorBreathing, adult: true, responsive: false, normalBreathing: true))
                == .monitorBreathing
        )
        #expect(
            advance(state(stage: .monitorResponse, adult: true, responsive: true))
                == .monitorResponse
        )
    }

    // MARK: - Assistance

    @Test("fatigue or an AED routes to assistance")
    func assistanceOnFatigueOrAed() {
        let s = state(stage: .s7CprLoop, adult: true, responsive: false, normalBreathing: false)
        #expect(advance(s, event(rescuerState: .object(["fatigue_level": .string("high")]))) == .s8Assistance)
        #expect(advance(s, event(intent: .aedAvailable)) == .s8Assistance)
    }

    /// Checked after ROSC, so a recovering patient is never routed to a fatigue swap
    /// instead of being observed.
    @Test("ROSC outranks assistance in S7")
    func roscOutranksAssistance() {
        let s = state(stage: .s7CprLoop, adult: true, responsive: false, normalBreathing: false)
        var e = event(intent: .signsOfLife, rescuerState: .object(["fatigue_level": .string("high")]))
        e.userInput = UserInput(intent: .signsOfLife)
        #expect(advance(s, e) == .monitorBreathing)
    }

    @Test("S8 returns to the loop when assistance completes")
    func s8ReturnsToLoop() {
        let s = state(stage: .s8Assistance, adult: true, responsive: false, normalBreathing: false)
        #expect(advance(s) == .s8Assistance)
        #expect(advance(s, event(intent: "continue_cpr")) == .s7CprLoop)
    }

    // MARK: - Cross-cutting guards

    /// Handover outranks every other transition; there is no stage from which
    /// paramedics arriving is illegal.
    @Test("handover short-circuits from any stage")
    func handoverShortCircuits() {
        #expect(
            advance(
                state(stage: .s7CprLoop, adult: true, responsive: false, normalBreathing: false),
                event(intent: .paramedicsArrived)
            ) == .s9Handover
        )
        #expect(
            advance(state(stage: .s1SceneSafe, adult: true), event(type: .handoverRequested))
                == .s9Handover
        )
        #expect(
            advance(state(stage: .s1SceneSafe, adult: true), event(metadata: ["ems_arrived": .bool(true)]))
                == .s9Handover
        )
    }

    @Test("S9 is terminal")
    func s9IsTerminal() {
        #expect(advance(state(stage: .s9Handover, adult: true)) == .s9Handover)
    }

    /// Both freeze the stage rather than advancing on facts we do not trust.
    @Test("unresolved conflict and out-of-scope both freeze the stage")
    func conflictAndScopeFreeze() {
        let recheck = state(
            stage: .s3CheckBreathing, adult: true, responsive: false,
            normalBreathing: false, recheckRequired: true
        )
        #expect(CprStartRule.decide(recheck) == .recheckOnConflict)
        #expect(advance(recheck) == .s3CheckBreathing)

        // adult_likely unconfirmed: out of scope for this build.
        let outOfScope = state(stage: .s3CheckBreathing, responsive: false, normalBreathing: false)
        #expect(CprStartRule.decide(outOfScope) == .outOfScope)
        #expect(advance(outOfScope) == .s3CheckBreathing)
    }

    /// A conflict counts as open unless explicitly marked resolved — absent or
    /// malformed resolution keeps the safe direction.
    @Test("only an explicitly resolved conflict unfreezes the flow")
    func conflictResolutionIsExplicit() {
        let open = state(
            stage: .s2CheckResponse, adult: true,
            conflicts: [.object(["resolved": .bool(false)])]
        )
        #expect(advance(open) == .s2CheckResponse)

        let resolved = state(
            stage: .s2CheckResponse, adult: true, responsive: false,
            conflicts: [.object(["resolved": .bool(true)])]
        )
        #expect(advance(resolved) == .s3CheckBreathing)

        // A conflict with no `resolved` key at all is still open.
        let missingKey = state(
            stage: .s2CheckResponse, adult: true, responsive: false,
            conflicts: [.object(["field": .string("responsive")])]
        )
        #expect(advance(missingKey) == .s2CheckResponse)
    }

    /// Vision that has declared itself unreliable is recorded but must not advance
    /// stages — the barrier that keeps a hand-held phone from driving the protocol.
    @Test("recording-only vision cannot start the CPR loop")
    func recordingOnlyVisionIsInert() {
        let s = state(stage: .s6CprReady, adult: true, responsive: false, normalBreathing: false)
        let notReady = event(
            type: .cprQualityUpdate, source: .visionCpr,
            quality: .object(["vision_ready": .bool(false)])
        )
        #expect(advance(s, notReady) == .s6CprReady)

        // Each of the other three demotion signals, independently.
        let demotions: [(String, JSONValue)] = [
            ("perception_mode", .string("recording_only")),
            ("camera_mount", .string("unusable")),
            ("vision_ready", .bool(false)),
        ]
        for (key, value) in demotions {
            let demoted = event(
                type: .cprQualityUpdate, source: .visionCpr,
                metadata: [key: value],
                quality: .object(["compression_rate": .int(110)])
            )
            #expect(advance(s, demoted) == .s6CprReady, "\(key) should demote the event")
        }
    }
}

/// Pins the CPR go/no-go decision independently of stage.
@Suite("CPR start rule")
struct CprStartRuleTests {

    private func facts(
        adult: Bool? = nil, responsive: Bool? = nil,
        normalBreathing: Bool? = nil, agonal: Bool? = nil
    ) -> SessionState {
        var s = SessionState.initial(timestamp: "2026-01-01T00:00:00.000Z")
        s.scope.adultLikely = FactSlot(value: adult.map { .known($0) } ?? .unknown)
        s.confirmedFacts.responsive = FactSlot(value: responsive.map { .known($0) } ?? .unknown)
        s.confirmedFacts.normalBreathing = FactSlot(value: normalBreathing.map { .known($0) } ?? .unknown)
        s.confirmedFacts.agonalBreathing = FactSlot(value: agonal.map { .known($0) } ?? .unknown)
        return s
    }

    /// Ground truth from `decideCprStart` in Node.
    @Test("decision table")
    func decisionTable() {
        // No confirmed adult: out of scope regardless of everything else.
        #expect(CprStartRule.decide(facts(responsive: false, normalBreathing: false)) == .outOfScope)

        // Responsive rules out arrest.
        #expect(CprStartRule.decide(facts(adult: true, responsive: true)) == .monitorAndCallHelp)

        // Unresponsive but breathing normally: monitor, do not compress.
        #expect(
            CprStartRule.decide(facts(adult: true, responsive: false, normalBreathing: true))
                == .monitorAndCallHelp
        )

        // Unresponsive, breathing unknown: prepare the call but do not compress yet.
        #expect(
            CprStartRule.decide(facts(adult: true, responsive: false)) == .prepareEmergencyCall
        )

        // Unresponsive plus no normal breathing: compress.
        #expect(
            CprStartRule.decide(facts(adult: true, responsive: false, normalBreathing: false))
                == .startCpr
        )

        // Agonal gasping counts as absent normal breathing.
        #expect(
            CprStartRule.decide(facts(adult: true, responsive: false, agonal: true)) == .startCpr
        )
    }

    @Test("reason codes accompany the decision")
    func reasonCodes() {
        let codes = CprStartRule.reasonCodes(
            facts(adult: true, responsive: false, normalBreathing: false)
        )
        #expect(codes.contains("adult_scope"))
        #expect(codes.contains("unresponsive"))
        #expect(codes.contains("no_normal_breathing"))

        let scopeCodes = CprStartRule.reasonCodes(facts(responsive: false))
        #expect(scopeCodes.contains("adult_scope_not_confirmed"))
    }
}
