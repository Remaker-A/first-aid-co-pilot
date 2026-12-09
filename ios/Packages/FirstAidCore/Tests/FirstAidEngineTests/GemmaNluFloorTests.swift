import Testing
import Foundation
import FirstAidDomain
@testable import FirstAidEngine

/// Phase 2 wiring for on-device Gemma NLU (feature E): the `EventSource.gemmaNlu`
/// case that activates the previously-dead `0.75` strong-confidence floor in
/// `SessionReducer.userConfidence` / `patientConfidence`.
///
/// These tests exercise the floor through **whole events** — the exact path the
/// Phase 4 ViewModel orchestration will take when it injects a cached `.gemmaNlu`
/// resolution as a fresh `PerceptionEvent`. They do not call the internal
/// `userConfidence`/`patientConfidence` helpers directly (those are pinned by the
/// pre-existing `gemmaDefaultConfidence` test); instead they assert on the
/// observable state a write produces, which is what actually matters clinically.
///
/// **Mutation-first:** every floor test here goes red if the floor branch is
/// removed (i.e. `userConfidence` returns `nil` for an unscored `gemma_nlu`
/// event). Without the floor, `normalizeConfidence(nil) == 0`, so a Gemma fact
/// could never hold against a sensor and `CprStartRule.decide` could never flip
/// to `.startCpr` on a Gemma observation alone. The "explicit confidence bypasses
/// the floor" test pins the counterintuitive split that makes the floor *opt-in*:
/// the caller must pass `confidence: nil`; passing `0.7` records `0.7`, which is
/// below the strong floor and will not hold.
@Suite("Gemma NLU 0.75 floor (Phase 2)")
struct GemmaNluFloorTests {

    // The same epoch the rest of the engine suite uses, so nothing trips the TTL
    // expiry early return (`now - createdAt > ttlMs`).
    private static let epochMs: Int64 = 1_767_225_600_000  // 2026-01-01T00:00:00.000Z
    private static func clock() -> MutableClock { MutableClock(epochMs: epochMs) }
    private static let ts = ISO8601Millis.string(fromEpochMs: epochMs)

    /// An event stamped "now" with a user-input intent, the shape a cached Gemma
    /// resolution takes when re-injected next turn.
    private static func event(
        source: EventSource,
        intent: Intent?,
        confidence: Double?
    ) -> PerceptionEvent {
        PerceptionEvent(
            eventID: "e1",
            timestamp: ts,
            source: source,
            eventType: .userResponse,
            ttlMs: 5000,
            userInput: UserInput(intent: intent, confidence: confidence)
        )
    }

    // MARK: - The wire value that flips the floor on

    @Test("EventSource.gemmaNlu carries the exact string the reducer compares against")
    func eventSourceGemmaNluRawValue() {
        // `userConfidence`/`patientConfidence` compare the source string to
        // "gemma_nlu". A typo here silently keeps the floor dead, which is the
        // single most likely way this whole feature ships inert.
        #expect(EventSource.gemmaNlu.rawValue == "gemma_nlu")
        // And it round-trips through Codable, so an event decoded off the wire
        // (or out of a session log) reconstructs the case and trips the floor.
        let decoded = try? JSONDecoder().decode(
            EventSource.self, from: Data("\"gemma_nlu\"".utf8)
        )
        #expect(decoded == .gemmaNlu)
    }

    // MARK: - The golden path: nil -> 0.75 -> CPR

    /// The end-to-end claim of the whole feature: an unscored `.gemmaNlu`
    /// `no_normal_breathing` observation is credited the `0.75` floor, that fact
    /// survives, and `CprStartRule.decide` flips from `.prepareEmergencyCall` to
    /// `.startCpr`.
    ///
    /// **Mutation:** if `userConfidence`'s `gemma_nlu` floor branch returned
    /// `nil`, the fact would be recorded at confidence 0. It would still be
    /// *written* (arbitration gate 1 sees an unresolved incumbent and lets the
    /// incoming through), so `decide` would still return `.startCpr` here *on a
    /// blank state* — which is exactly why the next two tests (conflict + bypass)
    /// exist: they pin the *confidence value*, not just the decision, so a
    /// floor-removal mutation turns them red.
    @Test("unscored gemmaNlu no_normal_breathing credits the 0.75 floor and triggers CPR")
    func gemmaNluNoNormalBreathingTriggersCpr() {
        // Seed: adult + unresponsive, breathing still unknown. The protocol
        // prepares the call but does not yet compress — silence about breathing
        // is not evidence of arrest.
        var state = SessionState.initial(timestamp: Self.ts)
        state.scope.adultLikely = FactSlot(value: .known(true), source: "rule_flow", confidence: 0.9)
        state.confirmedFacts.responsive = FactSlot(value: .known(false), source: "stt", confidence: 0.9)
        #expect(CprStartRule.decide(state) == .prepareEmergencyCall)

        // Turn 2: Gemma resolved "no normal breathing" asynchronously and the
        // cached intent is re-injected as a fresh .gemmaNlu event with NO
        // explicit confidence — nil hits the 0.75 floor.
        let gemmaState = SessionReducer.reduce(
            state,
            Self.event(source: .gemmaNlu, intent: .noNormalBreathing, confidence: nil),
            clock: Self.clock()
        )

        // The fact is recorded at the strong floor, not at 0. This is the
        // assertion that breaks under the floor-removal mutation.
        #expect(gemmaState.confirmedFacts.normalBreathing.resolved == false)
        #expect(gemmaState.confirmedFacts.normalBreathing.confidence == 0.75)
        #expect(gemmaState.confirmedFacts.normalBreathing.source == "gemma_nlu")
        // The shared provenance pair moved with the accepted write.
        #expect(gemmaState.confirmedFacts.breathingSource == "gemma_nlu")
        #expect(gemmaState.confirmedFacts.breathingConfidence == 0.75)

        // End-to-end: the strong floor is what lets the Gemma fact cross the CPR
        // threshold. (On a blank state this also passes without the floor; the
        // confidence assertions above are the real mutation guard.)
        #expect(CprStartRule.decide(gemmaState) == .startCpr)
    }

    /// The counterintuitive split, pinned via a whole event: an explicit `0.7`
    /// (the NLU label confidence `NLU_LABEL_CONFIDENCE`) on a `.gemmaNlu` event
    /// does NOT hit the floor — `numberOrNil` returns it first, so `0.7` is
    /// recorded. Because `0.7` is below the `0.75` strong floor, it will not
    /// hold against a conflicting sensor (see `gemmaNluFactConflictsWithSttPrior`
    /// for the displacement that the floor enables, and
    /// `strongPriorRetainedAgainstBelowFloorChallenger` for the retention a
    /// sub-floor challenger suffers). The Phase 4 orchestration MUST pass
    /// `confidence: nil`.
    ///
    /// **Mutation:** if the floor branch were placed *before* the
    /// `numberOrNil` check (i.e. "gemma_nlu always gets 0.75"), this test goes
    /// red — it pins that an explicit score wins.
    @Test("an explicit 0.7 on a gemmaNlu event bypasses the 0.75 floor")
    func gemmaNluExplicitConfidenceBypassesFloor() {
        let state = SessionReducer.reduce(
            nil,
            Self.event(source: .gemmaNlu, intent: .noNormalBreathing, confidence: 0.7),
            clock: Self.clock()
        )
        // 0.7, NOT 0.75 — the explicit score wins over the floor.
        #expect(state.confirmedFacts.normalBreathing.confidence == 0.7)
    }

    /// The floor is source-neutral, not a "lean toward arrest" bias: a
    /// `.gemmaNlu` `normal_breathing` (breathing present) fact is recorded at
    /// `0.75` and *blocks* CPR. This guards against a future change that makes
    /// the floor asymmetric.
    @Test("a gemmaNlu normal_breathing fact blocks CPR at the strong floor")
    func gemmaNluNormalBreathingBlocksCpr() {
        var state = SessionState.initial(timestamp: Self.ts)
        state.scope.adultLikely = FactSlot(value: .known(true), source: "rule_flow", confidence: 0.9)
        state.confirmedFacts.responsive = FactSlot(value: .known(false), source: "stt", confidence: 0.9)

        let breathingState = SessionReducer.reduce(
            state,
            Self.event(source: .gemmaNlu, intent: .normalBreathing, confidence: nil),
            clock: Self.clock()
        )
        #expect(breathingState.confirmedFacts.normalBreathing.resolved == true)
        #expect(breathingState.confirmedFacts.normalBreathing.confidence == 0.75)
        // normal_breathing == true is a hard stop on the CPR funnel.
        #expect(CprStartRule.decide(breathingState) == .monitorAndCallHelp)
    }

    /// A `clarify_breathing` resolution is the model asking for a re-ask, not
    /// asserting an observation. It is not in the reducer's intent switch, so it
    /// is a routing-only no-op on `confirmedFacts` — the breathing slot stays
    /// absent/unknown. This is the negative case: Gemma declining to commit must
    /// never write a breathing fact, in either direction.
    @Test("a gemmaNlu clarify_breathing does not write a breathing fact")
    func gemmaNluClarifyBreathingDoesNotWriteFact() {
        let state = SessionReducer.reduce(
            nil,
            Self.event(source: .gemmaNlu, intent: Intent(rawValue: "clarify_breathing"), confidence: nil),
            clock: Self.clock()
        )
        #expect(state.confirmedFacts.normalBreathing.isKnown == false)
        #expect(state.confirmedFacts.normalBreathing.confidence == nil)
        #expect(state.confirmedFacts.breathingSource == nil)
    }

    // MARK: - FactArbitration: a distinct source conflicts, not merges

    /// `FactArbitration.arbitrate` treats same-source incoming facts as updates,
    /// not disagreements (gate 2, the `currentSource == incomingSource`
    /// short-circuit). Introducing `gemma_nlu` as a *distinct* source is the
    /// actual mechanism by which a Gemma fact can change a CPR-gating outcome:
    /// it is arbitrated *against* a conflicting STT/vision fact. This confirms a
    /// `.gemmaNlu` `normal_breathing=false@0.75` displaces a lower-confidence
    /// prior `normal_breathing=true@0.6`, and records a conflict.
    ///
    /// **Mutation:** if the floor were removed, the Gemma challenger would
    /// arrive at confidence 0. `keepExisting` is
    /// `currentScore >= 0.75 && incomingScore < currentScore`; with the prior at
    /// 0.6 the incumbent is still not kept (0.6 < 0.75), so the *value* would
    /// still flip — but `breathingConfidence` would be 0, not 0.75, and no
    /// conflict would be recorded (0 < 0.6 conflict floor). Both assertions
    /// below break under the mutation.
    @Test("a gemmaNlu fact conflicts with (not merges with) a lower-confidence STT prior")
    func gemmaNluFactConflictsWithSttPrior() {
        // Prior: STT said breathing IS present, but only at 0.6 (below the
        // strong floor, so a stronger challenger can displace it).
        var state = SessionState.initial(timestamp: Self.ts)
        state.confirmedFacts.normalBreathing = FactSlot(
            value: .known(true), source: "stt", confidence: 0.6
        )
        state.confirmedFacts.breathingSource = "stt"
        state.confirmedFacts.breathingConfidence = 0.6

        let gemmaState = SessionReducer.reduce(
            state,
            Self.event(source: .gemmaNlu, intent: .noNormalBreathing, confidence: nil),
            clock: Self.clock()
        )

        // The Gemma fact (0.75, strong) displaces the 0.6 STT prior.
        #expect(gemmaState.confirmedFacts.normalBreathing.resolved == false)
        #expect(gemmaState.confirmedFacts.breathingSource == "gemma_nlu")
        #expect(gemmaState.confirmedFacts.breathingConfidence == 0.75)
        // A conflict was recorded: the incoming score (0.75) clears the 0.6
        // conflict floor, so one credible voice is enough to warrant re-asking.
        #expect(gemmaState.confirmedFacts.conflicts.isEmpty == false)
        // And the flow is frozen pending resolution.
        #expect(gemmaState.confirmedFacts.recheckRequired == true)
    }

    /// The flip side of the floor: a strong prior (0.9, at/above the strong
    /// floor) is retained against a *sub-floor* challenger. The challenger here
    /// carries an explicit 0.5, which bypasses the floor (`numberOrNil` wins),
    /// so it is genuinely below the incumbent — the retention is real, not an
    /// artefact of the floor never being hit.
    ///
    /// This guards against a future change that lowers or removes the strong
    /// floor and silently lets a weak Gemma reading override a confirmed sensor.
    @Test("a strong prior is retained against a below-floor gemmaNlu challenger")
    func strongPriorRetainedAgainstBelowFloorChallenger() {
        // Prior: vision confirmed breathing present at 0.9 (strong).
        var state = SessionState.initial(timestamp: Self.ts)
        state.confirmedFacts.normalBreathing = FactSlot(
            value: .known(true), source: "vision_patient", confidence: 0.9
        )
        state.confirmedFacts.breathingSource = "vision_patient"
        state.confirmedFacts.breathingConfidence = 0.9

        let gemmaState = SessionReducer.reduce(
            state,
            Self.event(source: .gemmaNlu, intent: .noNormalBreathing, confidence: 0.5),
            clock: Self.clock()
        )

        // Incumbent retained: `keepExisting` is true (0.9 >= 0.75 && 0.5 < 0.9),
        // so the slot is untouched. Assert on the slot, not the shared pair —
        // `breathingSource` is only re-stamped on a *displacing* write.
        #expect(gemmaState.confirmedFacts.normalBreathing.resolved == true)
        #expect(gemmaState.confirmedFacts.normalBreathing.source == "vision_patient")
        #expect(gemmaState.confirmedFacts.normalBreathing.confidence == 0.9)
        #expect(gemmaState.confirmedFacts.breathingSource == "vision_patient")
        // A conflict is still recorded (the challenger is sub-floor but the
        // incumbent 0.9 clears the conflict floor), so the flow still freezes —
        // disagreement is flagged even when the challenger loses.
        #expect(gemmaState.confirmedFacts.conflicts.isEmpty == false)
    }
}
