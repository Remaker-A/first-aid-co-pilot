import FirstAidVisionMath
import Testing
@testable import FirstAidLiveCore

@Suite("Rescuer target selector")
struct RescuerTargetSelectorTests {

    /// The candidate bodies are intentionally complete and geometrically sound.
    /// Their only ranking difference is confidence, so selecting `rescuer` here
    /// proves the selector follows a stable associated person rather than Vision's
    /// arbitrary result-array order.
    private func candidate(
        centerX: Double,
        wristY: Double = 0.45,
        confidence: Double,
        halfShoulderWidth: Double = 0.10
    ) -> PoseCandidate? {
        func point(_ x: Double, _ y: Double) -> PoseLandmark {
            PoseLandmark(x: x, y: y, visibility: confidence)
        }

        return PoseCandidate(frame: PoseFrame(
            landmarks: [
                BlazePoseLandmarkIndex.leftShoulder: point(centerX - halfShoulderWidth, 0.30),
                BlazePoseLandmarkIndex.rightShoulder: point(centerX + halfShoulderWidth, 0.30),
                BlazePoseLandmarkIndex.leftElbow: point(centerX - halfShoulderWidth, 0.38),
                BlazePoseLandmarkIndex.rightElbow: point(centerX + halfShoulderWidth, 0.38),
                BlazePoseLandmarkIndex.leftWrist: point(centerX, wristY),
                BlazePoseLandmarkIndex.rightWrist: point(centerX, wristY),
                BlazePoseLandmarkIndex.leftHip: point(centerX - halfShoulderWidth, 0.70),
                BlazePoseLandmarkIndex.rightHip: point(centerX + halfShoulderWidth, 0.70),
            ]
        ))
    }

    private func selectedCandidate(from selection: RescuerSelection) -> PoseCandidate? {
        guard case .tracking(let candidate) = selection else { return nil }
        return candidate
    }

    private func lockedHandheldSelector(
        centerX: Double = 0.62,
        confidence: Double = 0.95
    ) throws -> RescuerTargetSelector {
        var selector = RescuerTargetSelector(mode: .bystanderHandheld)
        let rescuer = try #require(candidate(centerX: centerX, confidence: confidence))
        _ = selector.select([rescuer], atMs: 0)
        _ = selector.select([rescuer], atMs: 150)
        let locked = selector.select([rescuer], atMs: 310)
        #expect(selectedCandidate(from: locked) == rescuer)
        return selector
    }

    /// Would fail if the selector locked immediately, used `results.first`, or
    /// failed to associate the same person after Vision reordered its results.
    @Test("handheld mode locks the best stable rescuer after 300 ms despite result-array reordering")
    func locksStableRescuerAfterObservationWindow() throws {
        var selector = RescuerTargetSelector(mode: .bystanderHandheld)
        let rescuer = try #require(candidate(centerX: 0.62, confidence: 0.95))
        let patient = try #require(candidate(centerX: 0.36, confidence: 0.70))

        let first = selector.select([patient, rescuer], atMs: 0)
        let middle = selector.select([rescuer, patient], atMs: 150)
        let locked = selector.select([patient, rescuer], atMs: 310)

        #expect(first == .searching)
        #expect(middle == .searching)
        #expect(selectedCandidate(from: locked) == rescuer)
    }

    /// Would fail if a single dropped Vision observation cleared identity and let
    /// the next frame start a new, potentially different target.
    @Test("a short occlusion retains the locked rescuer but clears measurement permission")
    func holdsLockedRescuerAcrossShortOcclusion() throws {
        var selector = try lockedHandheldSelector()
        let rescuer = try #require(candidate(centerX: 0.62, confidence: 0.95))

        let missing = selector.select([], atMs: 420)
        let reacquired = selector.select([rescuer], atMs: 480)

        #expect(missing == .temporarilyLost)
        #expect(selectedCandidate(from: reacquired) == rescuer)
    }

    /// Would fail if a candidate can replace the active rescuer in one frame, or
    /// if a sustained, materially better candidate can never take over after the
    /// original target has remained visible.
    @Test("a materially better alternate takes over only after a 400 ms superiority window")
    func requiresSustainedTakeover() throws {
        var selector = try lockedHandheldSelector(confidence: 0.65)
        let rescuer = try #require(candidate(centerX: 0.62, confidence: 0.65))
        let alternate = try #require(candidate(centerX: 0.22, confidence: 1.0))

        _ = selector.select([alternate, rescuer], atMs: 350)
        let beforeWindow = selector.select([rescuer, alternate], atMs: 749)
        let afterWindow = selector.select([alternate, rescuer], atMs: 750)

        #expect(selectedCandidate(from: beforeWindow) == rescuer)
        #expect(selectedCandidate(from: afterWindow) == alternate)
    }

    /// Would fail if hand-held selection ignored repeated wrist motion, used
    /// global image movement instead of the candidate's torso-relative movement,
    /// or accidentally applied the hand-held preference to a fixed camera.
    @Test("only handheld mode prefers a lower-confidence rescuer with repeated torso-relative wrist motion")
    func handheldPrefersActiveRescuerWithoutChangingFixedStandRanking() throws {
        var handheld = RescuerTargetSelector(mode: .bystanderHandheld)
        var fixedStand = RescuerTargetSelector(mode: .fixedStand)
        let patient = try #require(candidate(centerX: 0.22, wristY: 0.45, confidence: 0.95))
        var handheldResult = RescuerSelection.searching
        var fixedStandResult = RescuerSelection.searching

        for (timeMs, rescuerWristY) in [
            (0.0, 0.42),
            (150.0, 0.54),
            (310.0, 0.42),
            (460.0, 0.54),
            (620.0, 0.42),
        ] {
            let rescuer = try #require(candidate(
                centerX: 0.62,
                wristY: rescuerWristY,
                confidence: 0.85
            ))
            handheldResult = handheld.select([patient, rescuer], atMs: timeMs)
            fixedStandResult = fixedStand.select([rescuer, patient], atMs: timeMs)
        }

        let finalRescuer = try #require(candidate(centerX: 0.62, wristY: 0.42, confidence: 0.85))
        #expect(selectedCandidate(from: handheldResult) == finalRescuer)
        #expect(selectedCandidate(from: fixedStandResult) == patient)
    }

    /// The patient can win the initial geometric tie before compressions begin.
    /// Once another body shows sustained torso-relative wrist motion, that
    /// evidence must be strong enough to trigger the normal 400 ms takeover.
    @Test("a patient locked before compressions yields to the active rescuer")
    func motionCanCorrectAnInitiallyWrongHandheldLock() throws {
        var selector = RescuerTargetSelector(mode: .bystanderHandheld)
        let patient = try #require(candidate(centerX: 0.22, wristY: 0.45, confidence: 0.95))

        for timeMs in [0.0, 150.0, 310.0] {
            let stillRescuer = try #require(candidate(
                centerX: 0.62,
                wristY: 0.45,
                confidence: 0.95
            ))
            _ = selector.select([stillRescuer, patient], atMs: timeMs)
        }
        #expect(selectedCandidate(from: selector.select([patient], atMs: 320)) == patient)

        var result = RescuerSelection.searching
        for (index, timeMs) in stride(from: 350.0, through: 1_250.0, by: 100.0).enumerated() {
            let movingRescuer = try #require(candidate(
                centerX: 0.62,
                wristY: index.isMultiple(of: 2) ? 0.42 : 0.58,
                confidence: 0.95
            ))
            result = selector.select([patient, movingRescuer], atMs: timeMs)
        }

        let activeRescuer = try #require(candidate(
            centerX: 0.62,
            wristY: 0.58,
            confidence: 0.95
        ))
        #expect(selectedCandidate(from: result) == activeRescuer)
    }

    /// During real CPR the rescuer leans over the patient, so two torso centers
    /// can be close enough for cross-frame association while still representing
    /// two distinct observations in the same Vision result. The alternate must
    /// remain eligible for motion-based takeover in that geometry.
    @Test("a nearby active rescuer is not merged into the locked patient")
    func nearbyPatientAndRescuerRemainDistinctCandidates() throws {
        var selector = RescuerTargetSelector(mode: .bystanderHandheld)
        let patient = try #require(candidate(centerX: 0.40, wristY: 0.45, confidence: 0.95))

        for timeMs in [0.0, 150.0, 310.0] {
            let stillRescuer = try #require(candidate(
                centerX: 0.58,
                wristY: 0.45,
                confidence: 0.95
            ))
            _ = selector.select([stillRescuer, patient], atMs: timeMs)
        }
        #expect(selectedCandidate(from: selector.select([patient], atMs: 320)) == patient)

        var result = RescuerSelection.searching
        for (index, timeMs) in stride(from: 350.0, through: 1_250.0, by: 100.0).enumerated() {
            let movingRescuer = try #require(candidate(
                centerX: 0.58,
                wristY: index.isMultiple(of: 2) ? 0.42 : 0.58,
                confidence: 0.95
            ))
            result = selector.select([patient, movingRescuer], atMs: timeMs)
        }

        let activeRescuer = try #require(candidate(
            centerX: 0.58,
            wristY: 0.58,
            confidence: 0.95
        ))
        #expect(selectedCandidate(from: result) == activeRescuer)
    }

    @Test("a nearby larger patient cannot inherit the locked rescuer identity")
    func shoulderScaleProtectsCrossFrameIdentity() throws {
        var selector = try lockedHandheldSelector(centerX: 0.58)
        let patient = try #require(candidate(
            centerX: 0.52,
            confidence: 0.95,
            halfShoulderWidth: 0.20
        ))
        let rescuer = try #require(candidate(centerX: 0.62, confidence: 0.95))

        let selection = selector.select([patient, rescuer], atMs: 350)

        #expect(selectedCandidate(from: selection) == rescuer)
    }

    @Test("a long callback gap resets both pending and locked identity")
    func longInputGapRequiresFreshContinuousObservation() throws {
        let rescuer = try #require(candidate(centerX: 0.62, confidence: 0.95))

        var pendingSelector = RescuerTargetSelector(mode: .bystanderHandheld)
        _ = pendingSelector.select([rescuer], atMs: 0)
        #expect(pendingSelector.select([rescuer], atMs: 1_000) == .searching)
        #expect(pendingSelector.select([rescuer], atMs: 1_150) == .searching)
        #expect(selectedCandidate(from: pendingSelector.select([rescuer], atMs: 1_310)) == rescuer)

        var lockedSelector = try lockedHandheldSelector()
        #expect(lockedSelector.select([rescuer], atMs: 1_000) == .searching)
    }

    @Test("an old lock expires even when empty callbacks keep arriving")
    func emptyCallbacksDoNotRefreshLockedIdentity() throws {
        let rescuer = try #require(candidate(centerX: 0.62, confidence: 0.95))
        var selector = try lockedHandheldSelector()

        #expect(selector.select([], atMs: 420) == .temporarilyLost)
        #expect(selector.select([rescuer], atMs: 900) == .searching)
    }

    /// Would fail if a restarted camera stream with a new timestamp origin kept
    /// the former session's target in its occlusion grace window.
    @Test("a backwards capture timestamp clears target identity instead of extending loss grace")
    func backwardTimestampResetsSelection() throws {
        var selector = try lockedHandheldSelector()

        let afterTimestampReset = selector.select([], atMs: 50)

        #expect(afterTimestampReset == .searching)
    }
}
