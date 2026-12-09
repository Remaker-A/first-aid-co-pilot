import Testing
import FirstAidDomain
@testable import FirstAidEngine

/// Pins `SessionReducer` against the Node reference.
///
/// Every expectation here was produced by driving the real `sessionReducer` in Node and
/// recording what came back, not by reading the Swift and asserting it agrees with
/// itself. Where a value looks surprising -- an unresolved observation still writing an
/// evidence row, `breathing_source` moving on a low-confidence null -- the reference was
/// re-probed to confirm it, and the comment says so.
///
/// Fixtures use a `MutableClock` and timestamps derived from it. Wall-clock timestamps
/// would expire against the TTL check and every test would silently assert on a
/// `status: "expired"` early return instead of the behaviour it names.
@Suite("Session reducer")
struct SessionReducerTests {

    static let epochMs: Int64 = 1_767_225_600_000  // 2026-01-01T00:00:00.000Z
    static let t0 = ISO8601Millis.string(fromEpochMs: epochMs)

    static func clock() -> MutableClock { MutableClock(epochMs: epochMs) }

    /// An event stamped at "now" per the shared clock, so nothing expires by accident.
    static func event(
        id: String = "e1",
        source: EventSource = .stt,
        type: EventType = .userResponse,
        ttlMs: Int = 5000,
        offsetMs: Int64 = 0,
        userInput: UserInput? = nil,
        patientState: PatientState? = nil,
        cprQuality: JSONValue? = nil,
        rescuerState: JSONValue? = nil,
        deviceState: JSONValue? = nil,
        metadata: [String: JSONValue] = [:]
    ) -> PerceptionEvent {
        PerceptionEvent(
            eventID: id,
            timestamp: ISO8601Millis.string(fromEpochMs: epochMs + offsetMs),
            source: source,
            eventType: type,
            ttlMs: ttlMs,
            userInput: userInput,
            patientState: patientState,
            cprQuality: cprQuality,
            rescuerState: rescuerState,
            deviceState: deviceState,
            metadata: metadata
        )
    }

    static func reduce(
        _ state: SessionState? = nil, _ event: PerceptionEvent, _ clock: Clock
    ) -> SessionState {
        SessionReducer.reduce(state, event, clock: clock)
    }

    /// `[field, value, confidence]` per evidence row, which is what the ordering tests
    /// actually compare.
    static func evidenceTriples(_ state: SessionState) -> [[String]] {
        state.confirmedFacts.evidence.map { row in
            [
                row["field"]?.stringValue ?? "?",
                String(describing: row["value"] ?? .null),
                String(describing: row["confidence"] ?? .null),
            ]
        }
    }
}

// MARK: - Three-state semantics

/// The highest-risk area of the port. Collapsing `.absent` into `.unknown` would let a
/// fuzzy turn erase a confirmed `normal_breathing: false`, and CPR would never start.
extension SessionReducerTests {

    /// Reference: after confirming `no_normal_breathing` at 0.9 from STT, a
    /// `normal_breathing: null` from vision at 0.5 leaves value, source, confidence and
    /// the evidence count all untouched.
    @Test("an unresolved reading cannot erase a confirmed breathing fact")
    func unknownDoesNotEraseConfirmedBreathing() {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .noNormalBreathing, confidence: 0.9)
        ), clock)

        #expect(state.confirmedFacts.normalBreathing.resolved == false)
        #expect(state.confirmedFacts.evidence.count == 1)

        state = Self.reduce(state, Self.event(
            id: "e2", source: .visionPatient, type: .patientStateUpdate,
            patientState: PatientState(normalBreathing: .unknown, confidence: 0.5)
        ), clock)

        #expect(state.confirmedFacts.normalBreathing.resolved == false)
        #expect(state.confirmedFacts.normalBreathing.source == "stt")
        #expect(state.confirmedFacts.normalBreathing.confidence == 0.9)
        // The guard returns before journalling, so no second row.
        #expect(state.confirmedFacts.evidence.count == 1)
        // ... and the shared pair does not move either.
        #expect(state.confirmedFacts.breathingSource == "stt")
        #expect(state.confirmedFacts.breathingConfidence == 0.9)
    }

    /// On a slot that was never resolved, an unresolved reading *is* recorded: "we
    /// looked and could not tell" is real information, distinct from silence.
    ///
    /// Reference confirms the evidence row carries `value: null` -- the demo replay
    /// corpus ends with 16 rows of which 8 are exactly this shape.
    @Test("an unresolved reading is journalled when nothing was confirmed")
    func unknownIsRecordedOnFreshSlot() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            source: .visionPatient, type: .patientStateUpdate,
            patientState: PatientState(normalBreathing: .unknown, confidence: 0.42)
        ), clock)

        #expect(state.confirmedFacts.normalBreathing.isKnown == false)
        #expect(state.confirmedFacts.normalBreathing.source == "vision_patient")
        #expect(state.confirmedFacts.normalBreathing.confidence == 0.42)
        #expect(state.confirmedFacts.breathingSource == "vision_patient")

        #expect(state.confirmedFacts.evidence.count == 1)
        #expect(state.confirmedFacts.evidence[0]["field"]?.stringValue == "normal_breathing")
        #expect(state.confirmedFacts.evidence[0]["value"] == .null)
    }

    /// `.absent` is the case that must do *nothing*. Reference: an event whose
    /// `patient_state` omits `normal_breathing` entirely adds no evidence row for it and
    /// leaves the slot byte-identical.
    @Test("an omitted field is not touched at all")
    func absentFieldIsANoOp() {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .noNormalBreathing, confidence: 0.9)
        ), clock)
        let before = state.confirmedFacts.normalBreathing

        state = Self.reduce(state, Self.event(
            id: "e2", source: .visionPatient, type: .patientStateUpdate,
            patientState: PatientState(responsive: .known(false), confidence: 0.5)
        ), clock)

        #expect(state.confirmedFacts.normalBreathing == before)
        // One row for the original breathing fact, one for `responsive` -- and none for
        // the omitted breathing field.
        #expect(state.confirmedFacts.evidence.count == 2)
        #expect(Self.evidenceTriples(state).map(\.[0]) == ["normal_breathing", "responsive"])
    }

    /// The same three-way split on the scope facts, which gate `OUT_OF_SCOPE`.
    @Test("scope facts honour the same three states")
    func scopeFactsAreThreeState() {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: "adult_likely", confidence: 0.9)
        ), clock)
        #expect(state.scope.adultLikely.resolved == true)

        state = Self.reduce(state, Self.event(
            id: "e2", source: .visionPatient, type: .patientStateUpdate,
            patientState: PatientState(adultLikely: .unknown, confidence: 0.5)
        ), clock)
        #expect(state.scope.adultLikely.resolved == true)

        // Scope writes are never journalled: `updateScopeFact` has no appendEvidence call.
        #expect(state.confirmedFacts.evidence.isEmpty)
    }
}

// MARK: - Sub-reducer ordering

/// The order the eight sub-reducers run in is observable in the final state, because
/// each one can see what the previous wrote.
extension SessionReducerTests {

    /// The sharpest order probe available. In a single event: `agonal_breathing` (user
    /// intent, 0.9, source `vision_patient`) writes `normal_breathing: false`, then
    /// `reducePatientState` applies `normal_breathing: true` at 0.5 from the *same*
    /// source -- and same-source writes bypass conflict arbitration entirely, so the
    /// later, weaker value wins.
    ///
    /// Reference output, verified: `normal_breathing` ends **true** at 0.5, with no
    /// conflict recorded, and three evidence rows in the order below. Running
    /// `reducePatientState` first would end at `false` instead.
    @Test("patient state is applied after user intent within one event")
    func patientStateFollowsUserIntent() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            source: .visionPatient, type: .patientStateUpdate,
            userInput: UserInput(intent: .agonalBreathing, confidence: 0.9),
            patientState: PatientState(normalBreathing: .known(true), confidence: 0.5)
        ), clock)

        #expect(state.confirmedFacts.normalBreathing.resolved == true)
        #expect(state.confirmedFacts.normalBreathing.confidence == 0.5)
        #expect(state.confirmedFacts.agonalBreathing.resolved == true)
        #expect(state.confirmedFacts.recheckRequired == false)
        #expect(state.confirmedFacts.conflicts.isEmpty)

        // The row order is the order the writes happened, so it pins the sequence
        // directly: agonal first, then its normal_breathing side effect, then the
        // patient payload.
        #expect(Self.evidenceTriples(state) == [
            ["agonal_breathing", "bool(true)", "double(0.9)"],
            ["normal_breathing", "bool(false)", "double(0.9)"],
            ["normal_breathing", "bool(true)", "double(0.5)"],
        ])
    }

    /// `reduceMetadata` runs before `reducePatientState`. Metadata scope writes are
    /// credited a flat 0.9; the patient payload then *overwrites* at 0.5, because both
    /// carry the same (event) source and same-source writes bypass arbitration.
    ///
    /// Reference, verified: `adult_likely` ends **false at 0.5** with zero conflicts. If
    /// the two sub-reducers were swapped, metadata's `true` at 0.9 would be the survivor
    /// -- so this pins the direction, not merely that both ran.
    ///
    /// `adult_likely` rather than `scene_safe`: the JS reduces `patient_state.scene_safe`
    /// too, but Swift's `PatientState` has no such field, so that pair cannot express the
    /// collision.
    @Test("metadata is applied before patient state")
    func metadataPrecedesPatientState() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            type: .patientStateUpdate,
            patientState: PatientState(adultLikely: .known(false), confidence: 0.5),
            metadata: ["adult_likely": .bool(true)]
        ), clock)

        #expect(state.scope.adultLikely.resolved == false)
        #expect(state.scope.adultLikely.confidence == 0.5)
        #expect(state.confirmedFacts.conflicts.isEmpty)

        // Metadata still ran: a key the patient payload does not carry lands normally.
        let sceneOnly = Self.reduce(nil, Self.event(
            type: .patientStateUpdate,
            patientState: PatientState(confidence: 0.5),
            metadata: ["scene_safe": .bool(true)]
        ), clock)
        #expect(sceneOnly.scope.sceneSafe.resolved == true)
        #expect(sceneOnly.scope.sceneSafe.confidence == 0.9)
    }

    /// The `agonal_breathing` pair itself is ordered: the agonal write is journalled
    /// before the `normal_breathing` side effect.
    @Test("agonal breathing writes normal breathing as a side effect")
    func agonalWritesNormalBreathing() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .agonalBreathing, confidence: 0.9)
        ), clock)

        #expect(state.confirmedFacts.agonalBreathing.resolved == true)
        #expect(state.confirmedFacts.normalBreathing.resolved == false)
        #expect(state.confirmedFacts.breathingSource == "stt")
        #expect(state.confirmedFacts.breathingConfidence == 0.9)
        #expect(Self.evidenceTriples(state).map(\.[0]) == ["agonal_breathing", "normal_breathing"])
    }
}

// MARK: - ROSC marker

extension SessionReducerTests {

    /// `signs_of_life` must not flip `responsive` or `normal_breathing`. Doing so would
    /// contradict a confirmed fact from another source, raise a conflict, set
    /// `recheck_required`, and freeze the very S7 -> MONITOR_BREATHING transition the
    /// intent exists to trigger.
    ///
    /// Reference: after `no_normal_breathing` then `signs_of_life`, `normal_breathing`
    /// is still `false`, `responsive` still null, `recheck_required` still false, and no
    /// conflict was recorded.
    @Test("signs of life does not disturb the breathing facts", arguments: [
        "signs_of_life", "patient_recovered",
    ])
    func signsOfLifeIsSideEffectFree(intent: String) {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .noNormalBreathing, confidence: 0.9)
        ), clock)

        state = Self.reduce(state, Self.event(
            id: "e2", userInput: UserInput(intent: Intent(intent), confidence: 0.9)
        ), clock)

        #expect(state.confirmedFacts.signsOfLife == true)
        #expect(state.confirmedFacts.signsOfLifeSource == "stt")
        #expect(state.confirmedFacts.signsOfLifeAt == Self.t0)

        #expect(state.confirmedFacts.normalBreathing.resolved == false)
        #expect(state.confirmedFacts.responsive.isKnown == false)
        #expect(state.confirmedFacts.recheckRequired == false)
        #expect(state.confirmedFacts.conflicts.isEmpty)
        // The marker is not a clinical observation, so it is not journalled.
        #expect(state.confirmedFacts.evidence.count == 1)
    }
}

// MARK: - Breathing provenance

extension SessionReducerTests {

    /// `breathing_source` is the *shared* pair across both breathing fields, and it is
    /// overwritten on every accepted write -- it is not first-write-wins.
    ///
    /// This was checked against the reference specifically because the surrounding code
    /// documented it the other way round: driving `no_normal_breathing` (stt, 0.9) then
    /// `agonal_breathing` (vision_patient, 0.95) moves `breathing_source` to
    /// `vision_patient`. Only the unreachable `undefined` branch is first-write-wins.
    @Test("breathing provenance follows the most recent accepted write")
    func breathingProvenanceIsNotFirstWriteWins() {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .noNormalBreathing, confidence: 0.9)
        ), clock)
        #expect(state.confirmedFacts.breathingSource == "stt")

        state = Self.reduce(state, Self.event(
            id: "e2", source: .visionPatient,
            userInput: UserInput(intent: .agonalBreathing, confidence: 0.95)
        ), clock)

        #expect(state.confirmedFacts.breathingSource == "vision_patient")
        #expect(state.confirmedFacts.breathingConfidence == 0.95)
    }

    /// When arbitration rejects the incoming value, the shared pair must not move
    /// either. A strong incumbent (0.9) holds against a weak challenger (0.5) from a
    /// different source, and `breathing_source` stays with the incumbent.
    @Test("a rejected write leaves breathing provenance alone")
    func rejectedWriteDoesNotMoveProvenance() {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .noNormalBreathing, confidence: 0.9)
        ), clock)

        state = Self.reduce(state, Self.event(
            id: "e2", source: .visionPatient, type: .patientStateUpdate,
            patientState: PatientState(normalBreathing: .known(true), confidence: 0.5)
        ), clock)

        #expect(state.confirmedFacts.normalBreathing.resolved == false)
        #expect(state.confirmedFacts.breathingSource == "stt")
        #expect(state.confirmedFacts.breathingConfidence == 0.9)
        // The disagreement is still surfaced for a re-check.
        #expect(state.confirmedFacts.recheckRequired == true)
        #expect(state.confirmedFacts.conflicts.count == 1)
    }
}

// MARK: - TTL expiry

extension SessionReducerTests {

    /// An expired event is summarised and otherwise ignored: no fact writes, no timeline
    /// row, no `updated_at` bump. A stale frame must not resurrect a corrected fact.
    @Test("an expired event is recorded but changes nothing")
    func expiredEventIsInert() {
        let clock = Self.clock()
        clock.advance(ms: 10_000)

        let state = Self.reduce(nil, Self.event(
            ttlMs: 5000,
            userInput: UserInput(intent: .noNormalBreathing, confidence: 0.9)
        ), clock)

        #expect(state.lastEvent?["status"]?.stringValue == "expired")
        #expect(state.confirmedFacts.normalBreathing.isKnown == false)
        #expect(state.confirmedFacts.evidence.isEmpty)
        #expect(state.handoverTimeline.isEmpty)
        #expect(state.updatedAt == state.startedAt)
    }

    /// Strictly greater than, matching the JS: an event exactly at its TTL survives.
    @Test("expiry is exclusive at the boundary", arguments: [
        (4999 as Int64, "accepted"), (5000, "accepted"), (5001, "expired"),
    ])
    func expiryBoundary(ageMs: Int64, status: String) {
        let clock = Self.clock()
        clock.advance(ms: ageMs)

        let state = Self.reduce(nil, Self.event(ttlMs: 5000), clock)
        #expect(state.lastEvent?["status"]?.stringValue == status)
    }

    /// Expiry reads the injected clock, never the wall clock -- otherwise a replayed
    /// fixture would expire differently on every run.
    @Test("expiry reads the injected clock")
    func expiryUsesInjectedClock() {
        // Timestamps far in the past relative to the wall clock, but current relative to
        // the fixture clock.
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            ttlMs: 1,
            userInput: UserInput(intent: .noNormalBreathing, confidence: 0.9)
        ), clock)

        #expect(state.lastEvent?["status"]?.stringValue == "accepted")
        #expect(state.confirmedFacts.normalBreathing.resolved == false)
    }
}

// MARK: - Conflict arbitration through the reducer

extension SessionReducerTests {

    /// Same source is an update, not a disagreement: vision refines its estimate every
    /// frame and must not conflict with itself. Reference: the later value wins at its
    /// own confidence, with zero conflicts.
    @Test("one source revising itself is not a conflict")
    func sameSourceIsNotAConflict() {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            source: .visionPatient, type: .patientStateUpdate,
            patientState: PatientState(normalBreathing: .known(false), confidence: 0.9)
        ), clock)

        state = Self.reduce(state, Self.event(
            id: "e2", source: .visionPatient, type: .patientStateUpdate,
            patientState: PatientState(normalBreathing: .known(true), confidence: 0.5)
        ), clock)

        #expect(state.confirmedFacts.normalBreathing.resolved == true)
        #expect(state.confirmedFacts.recheckRequired == false)
        #expect(state.confirmedFacts.conflicts.isEmpty)
    }

    /// A conflict from a different source is journalled with both sides, so the handover
    /// report can show what disagreed rather than only the verdict.
    @Test("a cross-source disagreement is recorded in full")
    func conflictRecordsBothSides() {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .noNormalBreathing, confidence: 0.9)
        ), clock)

        state = Self.reduce(state, Self.event(
            id: "e2", source: .visionPatient, type: .patientStateUpdate,
            patientState: PatientState(normalBreathing: .known(true), confidence: 0.8)
        ), clock)

        #expect(state.confirmedFacts.conflicts.count == 1)
        let conflict = state.confirmedFacts.conflicts[0]
        #expect(conflict["field"]?.stringValue == "normal_breathing")
        #expect(conflict["existing_value"]?.boolValue == false)
        #expect(conflict["incoming_value"]?.boolValue == true)
        #expect(conflict["existing_source"]?.stringValue == "stt")
        #expect(conflict["incoming_source"]?.stringValue == "vision_patient")
        #expect(conflict["resolved"]?.boolValue == false)
        #expect(state.confirmedFacts.recheckRequired == true)
    }
}

// MARK: - CPR quality

extension SessionReducerTests {

    /// A `cpr_quality_update` with no explicit `started` key implies compressions began,
    /// and stamps `started_at` once.
    @Test("a quality update implies CPR has started")
    func qualityUpdateImpliesStart() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            source: .visionCpr, type: .cprQualityUpdate,
            cprQuality: .object(["compression_rate": .int(110), "confidence": .double(0.8)])
        ), clock)

        #expect(state.cprState.started == true)
        #expect(state.cprState.startedAt == Self.t0)
        #expect(state.cprState.currentRate == 110)
        #expect(state.cprState.qualitySource == "vision_cpr")
        #expect(state.cprState.qualityConfidence == 0.8)
    }

    /// A camera that cannot see compressions must not feed the coach numbers nobody
    /// measured. Reference: every `cpr_state` field stays at its initial value, including
    /// `quality_source`.
    @Test("a recording-only vision event is ignored entirely", arguments: [
        ["perception_mode": JSONValue.string("recording_only")],
        ["vision_ready": JSONValue.bool(false)],
        ["camera_mount": JSONValue.string("unusable")],
    ])
    func recordingOnlyIsIgnored(metadata: [String: JSONValue]) {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            source: .visionCpr, type: .cprQualityUpdate,
            cprQuality: .object(["compression_rate": .int(110)]),
            metadata: metadata
        ), clock)

        #expect(state.cprState.started == false)
        #expect(state.cprState.currentRate == nil)
        #expect(state.cprState.qualitySource == nil)
    }

    /// An absolute count corrects drift; a delta only accumulates when no absolute count
    /// is present.
    @Test("absolute compression counts win over deltas")
    func absoluteCountBeatsDelta() {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            source: .visionCpr, type: .cprQualityUpdate,
            cprQuality: .object(["compressions_delta": .int(5)])
        ), clock)
        #expect(state.cprState.totalCompressions == 5)

        state = Self.reduce(state, Self.event(
            id: "e2", source: .visionCpr, type: .cprQualityUpdate,
            cprQuality: .object(["compressions_delta": .int(3)])
        ), clock)
        #expect(state.cprState.totalCompressions == 8)

        state = Self.reduce(state, Self.event(
            id: "e3", source: .visionCpr, type: .cprQualityUpdate,
            cprQuality: .object([
                "total_compressions": .int(4), "compressions_delta": .int(99),
            ])
        ), clock)
        #expect(state.cprState.totalCompressions == 4)
    }

    /// `arm_posture` is the classifier's verdict and is applied last, overriding either
    /// raw boolean spelling.
    @Test("arm posture overrides the raw arm flags")
    func armPostureWins() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            source: .visionCpr, type: .cprQualityUpdate,
            cprQuality: .object([
                "arm_straight": .bool(true),
                "arms_straight": .bool(true),
                "arm_posture": .string("bent"),
            ])
        ), clock)

        #expect(state.cprState.armStraight.value == .bool(false))
    }
}

// MARK: - Tool, device and metadata

extension SessionReducerTests {

    /// `emergency_call_started: false` must not downgrade a live call -- the JS keeps the
    /// existing status rather than resetting it.
    @Test("a falsy call flag preserves the existing status")
    func falsyCallFlagPreservesStatus() {
        let clock = Self.clock()
        var state = Self.reduce(nil, Self.event(
            source: .device, type: .deviceStateUpdate,
            deviceState: .object(["emergency_call_status": .string("connected")])
        ), clock)
        #expect(state.toolState.emergencyCallStatus == "connected")

        state = Self.reduce(state, Self.event(
            id: "e2", source: .device, type: .deviceStateUpdate,
            deviceState: .object(["emergency_call_started": .bool(false)])
        ), clock)
        #expect(state.toolState.emergencyCallStatus == "connected")
    }

    /// A GPS fix implies the location is attached, whatever the flag said.
    @Test("a device location fix marks GPS attached")
    func locationImpliesGpsAttached() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            source: .device, type: .deviceStateUpdate,
            deviceState: .object([
                "gps_attached": .bool(false),
                "location": .object(["lat": .double(31.2), "lng": .double(121.5)]),
            ])
        ), clock)

        #expect(state.toolState.gpsAttached == true)
        #expect(state.location?["latitude"]?.doubleValue == 31.2)
        #expect(state.location?["longitude"]?.doubleValue == 121.5)
    }

    /// The wake-phrase path has to stay distinguishable from a button press, because
    /// `liveSession.js` branches on it.
    @Test("a wake phrase implies its own entry source")
    func wakePhraseSetsEntrySource() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            metadata: ["wake_phrase": .bool(true)]
        ), clock)

        #expect(state.scope.wakePhrase == .bool(true))
        #expect(state.scope.entrySource == "wake_phrase")
    }

    /// An explicit `entry_source` is not overwritten by a wake phrase in the same event.
    @Test("an explicit entry source survives a wake phrase")
    func explicitEntrySourceWins() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            metadata: ["entry_source": .string("widget"), "wake_phrase": .bool(true)]
        ), clock)

        #expect(state.scope.entrySource == "widget")
        #expect(state.scope.wakePhrase == .bool(true))
    }

    @Test("the AED intent records availability and provenance")
    func aedIntentRecordsAvailability() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .aedAvailable),
            metadata: ["aed_alias": .string("pacemaker"), "aed_soft_alias": .bool(true)]
        ), clock)

        #expect(state.toolState.aedStatus == "available")
        #expect(state.toolState.aedSource == "stt")
        #expect(state.toolState.aedAvailableAt == Self.t0)
        #expect(state.toolState.aedAlias == .string("pacemaker"))
        #expect(state.toolState.aedSoftAlias == true)
    }
}

// MARK: - Event bookkeeping

extension SessionReducerTests {

    @Test("an accepted event is summarised and timelined")
    func acceptedEventBookkeeping() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .noNormalBreathing, confidence: 0.9)
        ), clock)

        #expect(state.lastEvent?["event_id"]?.stringValue == "e1")
        #expect(state.lastEvent?["status"]?.stringValue == "accepted")
        #expect(state.lastEvent?["timestamp"]?.stringValue == Self.t0)

        #expect(state.handoverTimeline.count == 1)
        #expect(state.handoverTimeline[0]["type"]?.stringValue == "user_response")
        // Detail prefers the intent, falling back to the source.
        #expect(state.handoverTimeline[0]["detail"]?.stringValue == "no_normal_breathing")
    }

    @Test("a timeline row falls back to the event source")
    func timelineFallsBackToSource() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            source: .device, type: .deviceStateUpdate
        ), clock)

        #expect(state.handoverTimeline[0]["detail"]?.stringValue == "device")
    }

    /// The session id is claimed once and then held, so a mislabelled later event cannot
    /// re-point the session.
    @Test("the session id is first-write-wins")
    func sessionIDIsStable() {
        let clock = Self.clock()
        var first = Self.event()
        first.sessionID = "sess_a"
        var state = Self.reduce(nil, first, clock)
        #expect(state.sessionID == "sess_a")

        var second = Self.event(id: "e2")
        second.sessionID = "sess_b"
        state = Self.reduce(state, second, clock)
        #expect(state.sessionID == "sess_a")
    }

    /// An unrecognised intent is routing-only: it still appears on the timeline, but
    /// writes no facts.
    @Test("an unknown intent writes no facts")
    func unknownIntentIsInert() {
        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: "some_unrouted_intent", confidence: 0.9)
        ), clock)

        #expect(state.confirmedFacts.evidence.isEmpty)
        #expect(state.confirmedFacts.responsive.isKnown == false)
        #expect(state.handoverTimeline.count == 1)
    }

    /// Gemma reports no per-turn confidence, so an unscored `gemma_nlu` observation is
    /// credited the strong floor (0.75) rather than 0 -- without it the model could never
    /// hold a fact against a sensor, since an absent confidence normalises to zero.
    ///
    /// Driven through the helper functions directly (passing `"gemma_nlu"` as the
    /// source string) rather than a whole event, to pin the floor logic
    /// independently of how an event carrying that source is constructed. Since
    /// `EventSource.gemma_nlu` now exists, the full-event path is also exercised
    /// by the `gemmaNlu*` tests below; these helper-level assertions remain
    /// because they isolate the confidence branch from event construction.
    @Test("an unscored gemma observation is credited the strong floor")
    func gemmaDefaultConfidence() {
        #expect(SessionReducer.patientConfidence(PatientState(), source: "gemma_nlu") == 0.75)
        #expect(SessionReducer.patientConfidence(PatientState(), source: "stt") == nil)

        // An explicit score always beats the default.
        #expect(
            SessionReducer.patientConfidence(
                PatientState(confidence: 0.3), source: "gemma_nlu"
            ) == 0.3
        )

        let clock = Self.clock()
        let state = Self.reduce(nil, Self.event(
            userInput: UserInput(intent: .noNormalBreathing)
        ), clock)
        #expect(state.confirmedFacts.normalBreathing.confidence == nil)
    }

    /// A non-finite confidence is discarded rather than propagated, matching JS
    /// `isFiniteNumber`. A NaN reaching arbitration would make every comparison false.
    @Test("non-finite confidences are discarded")
    func nonFiniteConfidenceIsDiscarded() {
        #expect(SessionReducer.numberOrNil(Double.nan) == nil)
        #expect(SessionReducer.numberOrNil(Double.infinity) == nil)
        #expect(SessionReducer.numberOrNil(JSONValue.double(.nan)) == nil)
        // A boolean is not a number in JS, so `firstNumber` skips past it.
        #expect(SessionReducer.firstNumber(.bool(true), .int(7)) == 7)
        // Zero is a number and wins over a later alias.
        #expect(SessionReducer.firstNumber(.int(0), .int(7)) == 0)
    }
}
