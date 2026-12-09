import FirstAidVisionMath
import Testing
@testable import FirstAidLiveCore

/// Runs Vision-shaped input through the mapper and the real CPR math, and pins the
/// axis convention against the failure it causes when it is wrong.
///
/// These assert on `CprMetricsTracker` output rather than on the mapper's own
/// dictionary on purpose. A test that only checked `y == 1 - visionY` would pass
/// just as happily with the convention backwards -- it would be asserting the
/// implementation, not the behaviour. What actually matters is that a wrist on the
/// sternum reads as `center` and a wrist on the throat reads as `too_high`.
@Suite("Vision pose mapping")
struct VisionPoseMapperTests {

    /// A patient supine with the head toward the top of the frame, and the
    /// rescuer's hands wherever the caller puts them.
    ///
    /// All coordinates are **Vision's**: y is measured up from the bottom edge, so
    /// the shoulders (nearer the top of the image) carry the *larger* y. That is
    /// the whole point of the fixture -- feed it through unflipped and the torso
    /// reads as inverted.
    private func joints(
        wristX: Double, wristVisionY: Double, confidence: Double = 0.9
    ) -> [VisionPoseMapper.Point] {
        func point(_ joint: VisionPoseMapper.Joint, _ x: Double, _ y: Double)
            -> VisionPoseMapper.Point
        {
            VisionPoseMapper.Point(joint: joint, x: x, y: y, confidence: confidence)
        }
        return [
            point(.leftShoulder, 0.40, 0.75),
            point(.rightShoulder, 0.60, 0.75),
            point(.leftElbow, 0.45, 0.70),
            point(.rightElbow, 0.55, 0.70),
            point(.leftWrist, wristX, wristVisionY),
            point(.rightWrist, wristX, wristVisionY),
            point(.leftHip, 0.44, 0.45),
            point(.rightHip, 0.56, 0.45),
        ]
    }

    private func handPosition(wristX: Double, wristVisionY: Double) -> WireHandPosition? {
        let frame = VisionPoseMapper.poseFrame(
            from: joints(wristX: wristX, wristVisionY: wristVisionY),
            width: 720, height: 1280
        )
        return CprMetricsTracker().track(frame: frame, atMs: 0)?.handPosition
    }

    // After the flip the torso spans y 0.25 (shoulders) to 0.55 (hips), so the
    // chest band `[0.1, 0.6] * torsoLen` below the shoulder line is y 0.28...0.43.
    // Vision y is 1 minus each of those.

    @Test("Hands on the sternum read as centred")
    func centred() {
        #expect(handPosition(wristX: 0.50, wristVisionY: 0.65) == .center)
    }

    @Test("Hands up on the throat read as too high, not too low")
    func tooHigh() {
        // Flipped y 0.20 -- above the chest band, toward the head.
        #expect(handPosition(wristX: 0.50, wristVisionY: 0.80) == .tooHigh)
    }

    @Test("Hands down on the abdomen read as too low")
    func tooLow() {
        // Flipped y 0.50 -- below the chest band, toward the hips.
        #expect(handPosition(wristX: 0.50, wristVisionY: 0.50) == .tooLow)
    }

    @Test("Lateral drift is reported on the side it actually happened")
    func lateralOffsets() {
        // x tolerance is 0.35 * shoulder width (0.20) = 0.07 either side of 0.50.
        #expect(handPosition(wristX: 0.40, wristVisionY: 0.65) == .left)
        #expect(handPosition(wristX: 0.60, wristVisionY: 0.65) == .right)
    }

    /// The mutation this file exists for.
    ///
    /// Builds exactly what the mapper would produce with the `1 - y` removed, and
    /// shows the result is not "inverted feedback" but *no feedback*:
    /// `classifyHandPosition` computes `torsoLen = hipMid.y - shoulderMid.y`, gets
    /// a negative number, and returns nil for every frame. Nothing logs, nothing
    /// throws, and `quality_score` still comes back -- the hand-position channel
    /// just goes silent for the whole resuscitation.
    @Test("Without the y flip, hand position is never reported at all")
    func unflippedAxisSilencesHandPositionEntirely() {
        let raw = joints(wristX: 0.50, wristVisionY: 0.65)
        var landmarks: [Int: PoseLandmark] = [:]
        for point in raw {
            landmarks[point.joint.blazePoseIndex] = PoseLandmark(
                x: point.x,
                y: point.y,  // <- the bug: Vision's y used as-is
                visibility: point.confidence
            )
        }
        let unflipped = PoseFrame(landmarks: landmarks, width: 720, height: 1280)
        let quality = CprMetricsTracker().track(frame: unflipped, atMs: 0)

        #expect(quality?.handPosition == nil)
        // Everything else still looks healthy, which is what makes it hard to spot:
        // the pose is fully covered and confident, it is only the torso that is
        // upside down.
        #expect((quality?.confidence ?? 0) > 0.5)
        #expect((quality?.poseCoverage ?? 0) == 1.0)

        // And the mapper, on the identical input, does report a position.
        #expect(handPosition(wristX: 0.50, wristVisionY: 0.65) == .center)
    }

    /// Vision returns an entry for every joint it knows about, scoring the ones it
    /// did not find 0 and placing them at (0, 0) -- a phantom in the image corner.
    ///
    /// The second half is the part that matters. A kept phantom does not produce
    /// an obviously broken reading; it drags the hip midpoint sideways, which
    /// moves the chest centre, which turns a perfectly centred pair of hands into
    /// a lateral-offset correction. The rescuer gets told to move *off* the
    /// sternum, confidently.
    @Test("Joints Vision did not find are dropped rather than placed at the origin")
    func zeroConfidenceJointsAreDropped() {
        // The left hip appears *only* as the phantom -- replacing the real one, the
        // way an undetected joint actually arrives.
        var points = joints(wristX: 0.50, wristVisionY: 0.65).filter { $0.joint != .leftHip }
        points.append(VisionPoseMapper.Point(joint: .leftHip, x: 0, y: 0, confidence: 0))

        let frame = VisionPoseMapper.poseFrame(from: points, width: 720, height: 1280)
        #expect(frame.landmarks[BlazePoseLandmarkIndex.leftHip] == nil)
        #expect(frame.landmarks.count == 7)

        // Now build the same frame with the phantom kept, and watch centred hands
        // become a `right` correction: the hip midpoint moves from x 0.50 to 0.28,
        // pulling chest centre to 0.39, which puts a wrist at 0.50 more than the
        // 0.07 tolerance to the right of it.
        var withPhantom: [Int: PoseLandmark] = [:]
        for point in points {
            withPhantom[point.joint.blazePoseIndex] = PoseLandmark(
                x: point.x, y: 1 - point.y, visibility: max(point.confidence, 0.9)
            )
        }
        let poisoned = PoseFrame(landmarks: withPhantom, width: 720, height: 1280)
        #expect(CprMetricsTracker().track(frame: poisoned, atMs: 0)?.handPosition == .right)
        #expect(handPosition(wristX: 0.50, wristVisionY: 0.65) == .center)
    }

    @Test("Mirroring is passed through, not applied here")
    func mirroringIsDeferred() {
        // `CprMetricsTracker` flips x itself when the frame says it is mirrored.
        // Pre-flipping here as well would cancel out and put every left/right cue
        // on the wrong side.
        let frame = VisionPoseMapper.poseFrame(
            from: joints(wristX: 0.40, wristVisionY: 0.65),
            width: 720, height: 1280, mirrored: true
        )
        #expect(frame.mirrored)
        // x is untouched by the mapper.
        #expect(frame.landmarks[BlazePoseLandmarkIndex.leftWrist]?.x == 0.40)

        // And the tracker acts on it: the same wrist that reads `left` unmirrored
        // reads `right` once the frame is declared mirrored.
        let mirrored = CprMetricsTracker().track(frame: frame, atMs: 0)?.handPosition
        #expect(handPosition(wristX: 0.40, wristVisionY: 0.65) == .left)
        #expect(mirrored == .right)
    }

    @Test("Every Vision joint maps to a distinct BlazePose index")
    func indicesAreDistinct() {
        let indices = VisionPoseMapper.Joint.allCases.map(\.blazePoseIndex)
        #expect(Set(indices).count == VisionPoseMapper.Joint.allCases.count)
        // And they are the eight the metrics require -- no more, no fewer.
        #expect(Set(indices) == Set(BlazePoseLandmarkIndex.required))
    }

    @Test("ROI-local joints are projected back into full-image coordinates")
    func regionOfInterestCoordinatesReturnToFullImageSpace() {
        let point = VisionPoseMapper.Point(
            joint: .leftWrist,
            x: 0.50,
            y: 0.75,
            confidence: 0.9
        )
        let frame = VisionPoseMapper.poseFrame(
            from: [point],
            width: 720,
            height: 1280,
            regionOfInterest: .init(x: 0.25, y: 0.20, width: 0.50, height: 0.60)
        )

        let wrist = frame.landmarks[BlazePoseLandmarkIndex.leftWrist]
        #expect(wrist?.x == 0.50)
        #expect(abs((wrist?.y ?? 0) - 0.35) < 0.000_001)
    }
}
