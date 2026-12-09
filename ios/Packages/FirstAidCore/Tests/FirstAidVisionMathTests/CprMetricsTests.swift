import Testing
import Foundation
import FirstAidDomain
@testable import FirstAidVisionMath

/// Direct port of `test/vision-cpr-metrics.test.js`.
///
/// These say what the math is *for*, in the same shape as the JS suite, so the two
/// can be read side by side. `CprMetricsParityTests` is the exhaustive check;
/// this is the one you read to find out why a behaviour exists.
@Suite("CPR metrics")
struct CprMetricsTests {

    // MARK: Helpers, mirroring `pt` / `makeLandmarks` / `makeStableLandmarks` in the JS.

    static func pt(_ x: Double, _ y: Double, _ visibility: Double = 1) -> PoseLandmark {
        PoseLandmark(x: x, y: y, visibility: visibility)
    }

    static func makeLandmarks(
        ls: PoseLandmark? = nil, rs: PoseLandmark? = nil,
        le: PoseLandmark? = nil, re: PoseLandmark? = nil,
        lw: PoseLandmark? = nil, rw: PoseLandmark? = nil,
        lh: PoseLandmark? = nil, rh: PoseLandmark? = nil
    ) -> PoseFrame {
        var landmarks: [Int: PoseLandmark] = [:]
        landmarks[BlazePoseLandmarkIndex.leftShoulder] = ls
        landmarks[BlazePoseLandmarkIndex.rightShoulder] = rs
        landmarks[BlazePoseLandmarkIndex.leftElbow] = le
        landmarks[BlazePoseLandmarkIndex.rightElbow] = re
        landmarks[BlazePoseLandmarkIndex.leftWrist] = lw
        landmarks[BlazePoseLandmarkIndex.rightWrist] = rw
        landmarks[BlazePoseLandmarkIndex.leftHip] = lh
        landmarks[BlazePoseLandmarkIndex.rightHip] = rh
        return PoseFrame(landmarks: landmarks)
    }

    /// The `UPRIGHT` torso constant from the JS suite: shoulders at y 0.3, hips at
    /// 0.7, elbows at 0.4. Wrists are supplied per test.
    static func upright(wrist: PoseLandmark) -> PoseFrame {
        makeLandmarks(
            ls: pt(0.4, 0.3), rs: pt(0.6, 0.3),
            le: pt(0.4, 0.4), re: pt(0.6, 0.4),
            lw: wrist, rw: wrist,
            lh: pt(0.4, 0.7), rh: pt(0.6, 0.7)
        )
    }

    static func stable(
        dx: Double = 0, wristX: Double = 0.5, wristY: Double = 0.45, visibility: Double = 1
    ) -> PoseFrame {
        func p(_ x: Double, _ y: Double) -> PoseLandmark { pt(x + dx, y, visibility) }
        return makeLandmarks(
            ls: p(0.4, 0.3), rs: p(0.6, 0.3),
            le: p(0.4, 0.4), re: p(0.6, 0.4),
            lw: p(wristX, wristY), rw: p(wristX, wristY),
            lh: p(0.4, 0.7), rh: p(0.6, 0.7)
        )
    }

    // MARK: - Geometry

    @Test("computeAngle returns 90 and 180 for right and straight joints")
    func angleIsRightAndStraight() throws {
        let right = try #require(CprMath.angle(Self.pt(0, 1), Self.pt(0, 0), Self.pt(1, 0)))
        let straight = try #require(CprMath.angle(Self.pt(-1, 0), Self.pt(0, 0), Self.pt(1, 0)))
        #expect(JSNumerics.round(right) == 90)
        #expect(JSNumerics.round(straight) == 180)
    }

    @Test("computeAngle is nil for a zero-length limb segment")
    func angleIsNilForDegenerateSegment() {
        // Elbow coincident with shoulder: the angle is undefined, and returning 0
        // would read as a maximally bent arm.
        #expect(CprMath.angle(Self.pt(0.4, 0.3), Self.pt(0.4, 0.3), Self.pt(0.5, 0.5)) == nil)
        #expect(CprMath.angle(nil, Self.pt(0, 0), Self.pt(1, 0)) == nil)
    }

    @Test("isArmStraight detects bent vs straight elbow against the 155 deg threshold")
    func armStraightThreshold() {
        #expect(
            CprMath.isArmStraight(
                shoulder: Self.pt(0.4, 0.3), elbow: Self.pt(0.4, 0.5), wrist: Self.pt(0.5, 0.5),
                thresholdDeg: 155
            ) == false
        )
        #expect(
            CprMath.isArmStraight(
                shoulder: Self.pt(0.4, 0.3), elbow: Self.pt(0.45, 0.5), wrist: Self.pt(0.5, 0.7),
                thresholdDeg: 155
            ) == true
        )
    }

    @Test("classifyHandPosition maps wrist offsets to the rule-engine enum")
    func handPositionOffsets() {
        let shoulderMid = Self.pt(0.5, 0.3)
        let hipMid = Self.pt(0.5, 0.7)
        let shoulderWidth = 0.2  // xTol = 0.35 * 0.2 = 0.07
        let midY = 0.45

        func classify(_ wrist: PoseLandmark) -> HandPosition? {
            CprMath.classifyHandPosition(
                wrist: wrist, shoulderMid: shoulderMid, hipMid: hipMid, shoulderWidth: shoulderWidth
            )
        }

        #expect(classify(Self.pt(0.5, midY)) == .center)
        #expect(classify(Self.pt(0.35, midY)) == .leftOffset)
        #expect(classify(Self.pt(0.65, midY)) == .rightOffset)
        #expect(classify(Self.pt(0.5, 0.32)) == .tooHigh)
        #expect(classify(Self.pt(0.5, 0.6)) == .tooLow)
    }

    @Test("computeQualityScore rewards in-range rate, straight arm, centered hands, low interruption")
    func qualityScoreComposition() {
        #expect(
            CprMath.qualityScore(
                compressionRate: 110, armStraight: true, handPosition: .center, interruptionSeconds: 0
            ) == 100
        )
        let poor = CprMath.qualityScore(
            compressionRate: 60, armStraight: false, handPosition: .leftOffset, interruptionSeconds: 5
        )
        #expect((poor ?? 100) < 40)
        // No rate means no score. Not 60, which would read as adequate CPR having
        // been observed when nothing was measured at all.
        #expect(
            CprMath.qualityScore(
                compressionRate: nil, armStraight: nil, handPosition: nil, interruptionSeconds: nil
            ) == nil
        )
    }

    // MARK: - Tracker

    @Test("mirrorX flips horizontal hand-position before wire output")
    func mirrorFlipsHandPosition() throws {
        var mirroredOptions = CprMetricsOptions()
        mirroredOptions.mirrorX = true

        let raw = CprMetricsTracker()
        let mirrored = CprMetricsTracker(options: mirroredOptions)
        let frame = Self.stable(wristX: 0.65)

        #expect(try #require(raw.track(frame: frame, atMs: 0)).handPosition == .right)
        #expect(try #require(mirrored.track(frame: frame, atMs: 0)).handPosition == .left)
    }

    /// A front-camera frame carries its own mirror flag, so the platform layer does
    /// not have to rebuild the tracker when the user flips cameras mid-session.
    @Test("a mirrored frame flips hand-position without a tracker option")
    func mirroredFrameFlipsHandPosition() throws {
        let tracker = CprMetricsTracker()
        var frame = Self.stable(wristX: 0.65)
        frame.mirrored = true
        #expect(try #require(tracker.track(frame: frame, atMs: 0)).handPosition == .left)
    }

    @Test("readiness reports insufficient keypoint coverage")
    func readinessReportsCoverage() throws {
        let tracker = CprMetricsTracker()
        var frame = Self.stable()
        frame.landmarks[BlazePoseLandmarkIndex.leftElbow] = nil
        frame.landmarks[BlazePoseLandmarkIndex.rightElbow] = nil
        frame.landmarks[BlazePoseLandmarkIndex.rightWrist] = nil

        let out = try #require(tracker.track(frame: frame, atMs: 0))

        // 5 of 8 joints present. Confidence stays 1 because it averages only the
        // joints that ARE present -- coverage and confidence answer different
        // questions, and conflating them would let a single well-seen joint imply a
        // well-seen pose.
        #expect(out.poseCoverage == 0.625)
        #expect(out.confidence == 1)
        #expect(out.visionReady == false)
    }

    @Test("readiness stays false when torso frames are unstable")
    func readinessRejectsHorizontalJitter() throws {
        let tracker = CprMetricsTracker()
        var out: CprQuality?
        for (i, dx) in [0.0, 0.12, -0.12, 0.12].enumerated() {
            out = tracker.track(frame: Self.stable(dx: dx), atMs: Double(i) * 250)
        }

        let last = try #require(out)
        #expect(last.poseCoverage == 1)
        #expect(last.observedWindowMs >= 750)
        #expect(last.frameStability < 0.75)
        #expect(last.visionReady == false)
    }

    /// The reason stability ignores vertical drift: a rescuer doing compressions
    /// correctly moves up and down, and penalising that would report "camera
    /// unstable" for textbook CPR.
    @Test("readiness allows normal vertical CPR body motion on a fixed camera")
    func readinessAllowsVerticalMotion() throws {
        let tracker = CprMetricsTracker()
        var out: CprQuality?
        for i in 0..<14 {
            let dy = i % 2 == 0 ? 0.08 : -0.06
            out = tracker.track(
                frame: Self.makeLandmarks(
                    ls: Self.pt(0.4, 0.3 + dy), rs: Self.pt(0.6, 0.3 + dy),
                    le: Self.pt(0.4, 0.4 + dy), re: Self.pt(0.6, 0.4 + dy),
                    lw: Self.pt(0.5, 0.45 + dy), rw: Self.pt(0.5, 0.45 + dy),
                    lh: Self.pt(0.4, 0.7 + dy), rh: Self.pt(0.6, 0.7 + dy)
                ),
                atMs: Double(i) * 100
            )
        }

        let last = try #require(out)
        #expect(last.poseCoverage == 1)
        #expect(last.frameStability >= 0.75)
        #expect(last.visionReady == true)
    }

    @Test("readiness becomes true after stable covered frames")
    func readinessBecomesTrue() throws {
        let tracker = CprMetricsTracker()
        var out: CprQuality?
        for t in [0.0, 250, 500, 750] {
            out = tracker.track(frame: Self.stable(), atMs: t)
        }

        let last = try #require(out)
        #expect(last.poseCoverage == 1)
        #expect(last.confidence == 1)
        #expect(last.observedWindowMs == 750)
        #expect(last.frameStability >= 0.75)
        #expect(last.visionReady == true)
    }

    @Test("derives ~110 bpm from a synthetic sine wrist signal")
    func derivesRateFromSine() throws {
        let tracker = CprMetricsTracker()
        let fps = 50
        let durationSec = 6
        let bpm = 110.0
        var out: CprQuality?

        for i in 0...(fps * durationSec) {
            let tSec = Double(i) / Double(fps)
            let y = 0.45 + 0.05 * sin(2 * Double.pi * (bpm / 60) * tSec)
            out = tracker.track(frame: Self.upright(wrist: Self.pt(0.5, y)), atMs: tSec * 1000)
        }

        let last = try #require(out)
        let rate = try #require(last.compressionRate)
        #expect(rate >= 105 && rate <= 115, "expected rate near 110, got \(rate)")
        #expect(last.compressionsStarted == true)
        #expect(last.totalCompressions >= 8)
    }

    /// Interruption is measured from peak-to-peak wrist travel, not from cycle
    /// detection, so slow or shallow compressions still count as active CPR. A
    /// struggling rescuer must not be told they have stopped.
    @Test("treats sparse but visible wrist motion as active CPR, not interruption")
    func sparseMotionIsNotInterruption() throws {
        let tracker = CprMetricsTracker()
        var out: CprQuality?
        for i in 0...8 {
            let y = i % 2 == 0 ? 0.42 : 0.49
            out = tracker.track(
                frame: Self.upright(wrist: Self.pt(0.5, y)), atMs: Double(i) * 1000
            )
        }

        let last = try #require(out)
        #expect(last.compressionsStarted == true)
        #expect(last.interruptionSeconds < 1)
    }

    @Test("calibrated hand target treats the initial CPR press point as center")
    func calibratedTargetLatches() throws {
        var options = CprMetricsOptions()
        options.handPositionReference = .calibrated
        let tracker = CprMetricsTracker(options: options)

        var out: CprQuality?
        for i in 0..<15 {
            out = tracker.track(
                frame: Self.stable(wristX: 0.5, wristY: 0.64), atMs: Double(i) * 100
            )
        }

        let last = try #require(out)
        // 0.64 is below the absolute mode's chest band, so this would be `too_low`
        // against the torso proxy. Calibrated mode calls it centre precisely because
        // the rescuer established it as their press point.
        #expect(last.handPosition == .center)
        #expect(last.handPositionBasis == .calibratedTarget)
    }

    @Test("calibrated hand target reports drift after the press point moves")
    func calibratedTargetReportsDrift() throws {
        var options = CprMetricsOptions()
        options.handPositionReference = .calibrated
        let tracker = CprMetricsTracker(options: options)

        for i in 0..<15 {
            _ = tracker.track(frame: Self.stable(wristX: 0.5, wristY: 0.64), atMs: Double(i) * 100)
        }

        let drifted = try #require(
            tracker.track(frame: Self.stable(wristX: 0.72, wristY: 0.64), atMs: 1600)
        )
        #expect(drifted.handPosition == .right)

        let low = try #require(
            tracker.track(frame: Self.stable(wristX: 0.5, wristY: 0.82), atMs: 1700)
        )
        #expect(low.handPosition == .tooLow)
    }

    @Test("accumulates interruption seconds once compressions stop")
    func interruptionAccumulates() throws {
        let tracker = CprMetricsTracker()
        let step = 1.0 / 50
        let bpm = 110.0
        var tSec = 0.0
        var out: CprQuality?

        while tSec < 3 {
            let y = 0.45 + 0.05 * sin(2 * Double.pi * (bpm / 60) * tSec)
            _ = tracker.track(frame: Self.upright(wrist: Self.pt(0.5, y)), atMs: tSec * 1000)
            tSec += step
        }
        var paused = 0.0
        while paused < 3.5 {
            out = tracker.track(frame: Self.upright(wrist: Self.pt(0.5, 0.45)), atMs: tSec * 1000)
            paused += step
            tSec += step
        }

        let last = try #require(out)
        #expect(last.interruptionSeconds >= 2)
        // Compressions latch: an interruption never retracts the fact that CPR began.
        #expect(last.compressionsStarted == true)
        // No rate is reported during a pause, and with no rate there is no score.
        #expect(last.compressionRate == nil)
        #expect(last.qualityScore == nil)
    }

    @Test("reports arm_straight=false for a bent elbow frame")
    func bentElbowIsReported() throws {
        let tracker = CprMetricsTracker()
        let out = try #require(
            tracker.track(
                frame: Self.makeLandmarks(
                    ls: Self.pt(0.4, 0.3), rs: Self.pt(0.6, 0.3),
                    le: Self.pt(0.4, 0.5), re: Self.pt(0.6, 0.5),
                    lw: Self.pt(0.5, 0.5), rw: Self.pt(0.5, 0.5),
                    lh: Self.pt(0.4, 0.7), rh: Self.pt(0.6, 0.7)
                ),
                atMs: 0
            )
        )
        #expect(out.armStraight == false)
        #expect(out.armPosture == .bent)
    }

    @Test("low visibility gates derived metrics to nil without guessing")
    func lowVisibilityGates() throws {
        let tracker = CprMetricsTracker()
        func low(_ x: Double, _ y: Double) -> PoseLandmark { Self.pt(x, y, 0.2) }

        let out = try #require(
            tracker.track(
                frame: Self.makeLandmarks(
                    ls: low(0.4, 0.3), rs: low(0.6, 0.3),
                    le: low(0.4, 0.4), re: low(0.6, 0.4),
                    lw: low(0.5, 0.45), rw: low(0.5, 0.45),
                    lh: low(0.4, 0.7), rh: low(0.6, 0.7)
                ),
                atMs: 0
            )
        )
        // Nil, not zero. A consumer coalescing these to 0 would coach against a
        // fabricated 0 bpm and a fabricated 0 quality score.
        #expect(out.compressionRate == nil)
        #expect(out.handPosition == nil)
        #expect(out.armStraight == nil)
        #expect(out.qualityScore == nil)
        #expect(out.confidence < 0.5)
    }

    // MARK: - Behaviours the JS suite does not cover directly

    @Test("reset clears cycle counts and latched state")
    func resetClearsState() throws {
        let tracker = CprMetricsTracker()
        for i in 0...300 {
            let tSec = Double(i) / 50
            let y = 0.45 + 0.05 * sin(2 * Double.pi * (110.0 / 60) * tSec)
            _ = tracker.track(frame: Self.upright(wrist: Self.pt(0.5, y)), atMs: tSec * 1000)
        }
        #expect(try #require(tracker.track(frame: Self.stable(), atMs: 6100)).totalCompressions > 0)

        tracker.reset()

        let afterReset = try #require(tracker.track(frame: Self.stable(), atMs: 7000))
        #expect(afterReset.totalCompressions == 0)
        #expect(afterReset.compressionsStarted == false)
        #expect(afterReset.compressionRate == nil)
        // The readiness window is cleared too, so a fresh session cannot inherit a
        // ready verdict earned by the previous one.
        #expect(afterReset.observedWindowMs == 0)
        #expect(afterReset.frameStability == 0)
        #expect(afterReset.visionReady == false)
    }

    /// The JS substitutes `Date.now()` for a non-finite timestamp. This package has
    /// no ambient clock, so it returns nil instead and the caller decides.
    @Test("a non-finite timestamp yields nil rather than a wall-clock guess")
    func nonFiniteTimestampReturnsNil() {
        let tracker = CprMetricsTracker()
        #expect(tracker.track(frame: Self.stable(), atMs: .nan) == nil)
        #expect(tracker.track(frame: Self.stable(), atMs: .infinity) == nil)
    }

    @Test("the Clock overload reproduces the JS Date.now() fallback")
    func clockOverloadStampsFrames() {
        let clock = MutableClock(epochMs: 1_700_000_000_000)
        let tracker = CprMetricsTracker()
        #expect(tracker.track(frame: Self.stable(), clock: clock).timestampMs == 1_700_000_000_000)
        clock.advance(ms: 250)
        #expect(tracker.track(frame: Self.stable(), clock: clock).timestampMs == 1_700_000_000_250)
    }

    /// The alias pairs exist because `server.js` and the Android snapshot reader
    /// each read a different key. Dropping one would leave a consumer on undefined.
    @Test("Codable keys match the cpr_quality wire contract")
    func codableKeysMatchContract() throws {
        let tracker = CprMetricsTracker()
        let quality = try #require(tracker.track(frame: Self.stable(), atMs: 0))

        let data = try JSONEncoder().encode(quality)
        let object = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )

        #expect(Set(object.keys) == [
            "compressions_started", "started",
            "compression_rate", "current_rate", "average_rate",
            "interruption_seconds",
            "hand_position", "hand_position_basis",
            "arm_straight", "arm_posture",
            "quality_score", "total_compressions",
            "confidence", "vision_ready", "pose_coverage", "frame_stability",
            "observed_window_ms", "timestamp_ms",
        ])
        // Unmeasured fields must serialise as explicit nulls, not vanish: a missing
        // key reads as "this frame said nothing", which would keep a stale value alive.
        #expect(object["compression_rate"] is NSNull)
        #expect(object["quality_score"] is NSNull)
        #expect(object["hand_position"] as? String == "center")
    }

    @Test("hand_position ships the short lateral spellings")
    func wireHandPositionCollapsesLateralCases() {
        #expect(WireHandPosition(.leftOffset).rawValue == "left")
        #expect(WireHandPosition(.rightOffset).rawValue == "right")
        #expect(WireHandPosition(.center).rawValue == "center")
        #expect(WireHandPosition(.tooHigh).rawValue == "too_high")
        #expect(WireHandPosition(.tooLow).rawValue == "too_low")
    }
}
