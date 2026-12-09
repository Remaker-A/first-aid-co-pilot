import Testing
import FirstAidDomain
@testable import FirstAidEngine

/// Pins conflict arbitration for clinical facts.
///
/// Every expectation was produced by driving the real `sessionReducer` in Node and
/// recording what it did, not by reading the code. The full surface was mapped by
/// feeding contradictory breathing observations at varying confidence and source.
///
/// This matters because these numbers decide whether CPR starts: if a low-confidence
/// "patient is breathing" can displace a confirmed "not breathing", the funnel to
/// compressions never completes.
@Suite("Fact arbitration")
struct FactArbitrationTests {

    /// The observed decision table. `existing` is always `false` (no normal
    /// breathing) and `incoming` always `true`, from a different source.
    ///
    /// Read the rows as: does the newer, contradicting observation win?
    @Test("confidence decides which observation survives", arguments: [
        // existing, incoming, incoming wins?, conflict recorded?
        (0.9,  0.5,  false, true),   // strong incumbent beats weak challenger
        (0.9,  0.9,  true,  true),   // equal confidence: newer wins
        (0.75, 0.74, false, true),   // exactly at the strong floor, challenger below
        (0.75, 0.75, true,  true),   // equal at the floor: newer wins (strictly-less)
        (0.74, 0.5,  true,  true),   // incumbent just under the floor: cannot hold
        (0.5,  0.5,  true,  false),  // neither clears 0.6: overwrite, no conflict
        (0.6,  0.5,  true,  true),   // one side at the floor is enough to flag
        (0.5,  0.6,  true,  true),   // ... from either direction
    ])
    func confidenceDecidesOutcome(
        existing: Double, incoming: Double, incomingWins: Bool, conflictRecorded: Bool
    ) {
        let outcome = FactArbitration.arbitrate(
            field: "normal_breathing",
            currentValue: false, incomingValue: true,
            currentSource: "stt", incomingSource: "vision_patient",
            currentConfidence: existing, incomingConfidence: incoming,
            timestamp: "2026-01-01T00:00:00.000Z", eventID: "e2"
        )
        #expect(outcome.shouldKeepExisting == !incomingWins)
        #expect((outcome.conflict != nil) == conflictRecorded)
    }

    /// Missing confidence normalises to 0, so an unscored observation can neither
    /// raise a conflict on its own nor defend a fact against a scored challenger.
    @Test("absent confidence behaves as zero")
    func absentConfidenceIsZero() {
        #expect(FactArbitration.normalizeConfidence(nil) == 0)
        #expect(FactArbitration.normalizeConfidence(.nan) == 0)
        #expect(FactArbitration.normalizeConfidence(.infinity) == 0)

        // nil incumbent, 0.9 challenger: challenger wins and the conflict is flagged
        // because its own confidence clears the floor.
        let a = FactArbitration.arbitrate(
            field: "normal_breathing", currentValue: false, incomingValue: true,
            currentSource: "stt", incomingSource: "vision_patient",
            currentConfidence: nil, incomingConfidence: 0.9,
            timestamp: "t", eventID: nil
        )
        #expect(a.shouldKeepExisting == false)
        #expect(a.conflict != nil)

        // 0.9 incumbent, nil challenger: incumbent holds.
        let b = FactArbitration.arbitrate(
            field: "normal_breathing", currentValue: false, incomingValue: true,
            currentSource: "stt", incomingSource: "vision_patient",
            currentConfidence: 0.9, incomingConfidence: nil,
            timestamp: "t", eventID: nil
        )
        #expect(b.shouldKeepExisting == true)
        #expect(b.conflict != nil)

        // Neither scored: overwrite, and nothing worth flagging.
        let c = FactArbitration.arbitrate(
            field: "normal_breathing", currentValue: false, incomingValue: true,
            currentSource: "stt", incomingSource: "vision_patient",
            currentConfidence: nil, incomingConfidence: nil,
            timestamp: "t", eventID: nil
        )
        #expect(c.shouldKeepExisting == false)
        #expect(c.conflict == nil)
    }

    /// A sensor revising its own reading is an update, not a disagreement.
    /// Vision refines its estimate continuously; without this it would conflict with
    /// itself every frame and pin `recheck_required` permanently true.
    @Test("same source never conflicts")
    func sameSourceNeverConflicts() {
        let outcome = FactArbitration.arbitrate(
            field: "normal_breathing", currentValue: false, incomingValue: true,
            currentSource: "stt", incomingSource: "stt",
            currentConfidence: 0.9, incomingConfidence: 0.5,
            timestamp: "t", eventID: nil
        )
        #expect(outcome.shouldKeepExisting == false)
        #expect(outcome.conflict == nil)
    }

    @Test("agreeing or unresolved observations are not conflicts")
    func agreementIsNotConflict() {
        for (current, incoming) in [(true, true), (false, false)] {
            let outcome = FactArbitration.arbitrate(
                field: "f", currentValue: current, incomingValue: incoming,
                currentSource: "a", incomingSource: "b",
                currentConfidence: 0.9, incomingConfidence: 0.9,
                timestamp: "t", eventID: nil
            )
            #expect(outcome.conflict == nil)
            #expect(outcome.shouldKeepExisting == false)
        }

        // An unresolved side cannot conflict with anything.
        let unresolved = FactArbitration.arbitrate(
            field: "f", currentValue: nil, incomingValue: true,
            currentSource: "a", incomingSource: "b",
            currentConfidence: 0.9, incomingConfidence: 0.9,
            timestamp: "t", eventID: nil
        )
        #expect(unresolved.conflict == nil)
        #expect(unresolved.shouldKeepExisting == false)
    }
}

/// Pins the three-state semantics of fact updates.
///
/// This suite exists because collapsing "absent" and "unknown" is the single most
/// likely silent parity bug in the whole port, and its failure mode is that CPR
/// never starts.
@Suite("Tristate fact updates")
struct FactSlotUpdateTests {

    private func state() -> SessionState {
        .initial(timestamp: "2026-01-01T00:00:00.000Z")
    }

    /// `.absent` means the event never mentioned the fact. Nothing may change --
    /// not the value, not the provenance, not the evidence log.
    @Test("absent leaves a confirmed fact untouched")
    func absentIsANoOp() {
        var s = state()
        s.confirmedFacts.normalBreathing = FactSlot(value: .known(false), source: "stt", confidence: 0.9)

        s.applyFact(
            \.confirmedFacts.normalBreathing, fieldName: "normal_breathing",
            incoming: .absent, source: "vision_patient", confidence: 0.95,
            timestamp: "t", eventID: "e"
        )

        #expect(s.confirmedFacts.normalBreathing.resolved == false)
        #expect(s.confirmedFacts.normalBreathing.source == "stt")
        #expect(s.confirmedFacts.evidence.isEmpty)
    }

    /// The safety-critical case. A fuzzy turn that addresses breathing but cannot
    /// resolve it must not erase a confirmed `false` -- doing so would stall the
    /// funnel to compressions on a patient who is not breathing.
    @Test("explicit unknown never erases a confirmed fact")
    func unknownDoesNotEraseConfirmedFact() {
        var s = state()
        s.confirmedFacts.normalBreathing = FactSlot(value: .known(false), source: "stt", confidence: 0.9)

        s.applyFact(
            \.confirmedFacts.normalBreathing, fieldName: "normal_breathing",
            incoming: .unknown, source: "vision_patient", confidence: 0.2,
            timestamp: "t", eventID: "e"
        )

        #expect(s.confirmedFacts.normalBreathing.resolved == false)
        #expect(s.confirmedFacts.normalBreathing.source == "stt")
        #expect(s.confirmedFacts.normalBreathing.confidence == 0.9)
    }

    /// On a fact that was never resolved, an explicit unknown is recorded -- it is
    /// real information ("we looked and could not tell"), distinct from silence.
    @Test("unknown is recorded when nothing was confirmed")
    func unknownRecordedOnUnsetFact() {
        var s = state()
        s.applyFact(
            \.confirmedFacts.normalBreathing, fieldName: "normal_breathing",
            incoming: .unknown, source: "vision_patient", confidence: 0.2,
            timestamp: "t", eventID: "e"
        )

        #expect(s.confirmedFacts.normalBreathing.isKnown == false)
        #expect(s.confirmedFacts.normalBreathing.source == "vision_patient")
    }

    @Test("known values are written and journalled")
    func knownValueIsWritten() {
        var s = state()
        s.applyFact(
            \.confirmedFacts.normalBreathing, fieldName: "normal_breathing",
            incoming: .known(false), source: "stt", confidence: 0.88,
            timestamp: "2026-01-01T00:00:01.000Z", eventID: "e1"
        )

        #expect(s.confirmedFacts.normalBreathing.resolved == false)
        #expect(s.confirmedFacts.normalBreathing.confidence == 0.88)
        #expect(s.confirmedFacts.evidence.count == 1)
        #expect(s.confirmedFacts.evidence[0]["field"]?.stringValue == "normal_breathing")
        #expect(s.confirmedFacts.evidence[0]["value"]?.boolValue == false)
    }

    /// End-to-end on the pair that decides CPR: a strong "not breathing" survives a
    /// weaker contradiction, and the disagreement is surfaced for a re-check rather
    /// than silently resolved.
    @Test("a weak contradiction cannot flip a strong breathing fact")
    func weakContradictionCannotFlipBreathing() {
        var s = state()
        s.applyFact(
            \.confirmedFacts.normalBreathing, fieldName: "normal_breathing",
            incoming: .known(false), source: "stt", confidence: 0.9,
            timestamp: "t1", eventID: "e1"
        )
        s.applyFact(
            \.confirmedFacts.normalBreathing, fieldName: "normal_breathing",
            incoming: .known(true), source: "vision_patient", confidence: 0.5,
            timestamp: "t2", eventID: "e2"
        )

        #expect(s.confirmedFacts.normalBreathing.resolved == false)
        #expect(s.confirmedFacts.recheckRequired == true)
        #expect(s.confirmedFacts.conflicts.count == 1)
    }
}
