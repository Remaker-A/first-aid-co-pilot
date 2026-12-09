import Foundation
import FirstAidDomain

/// One entry in the wrist-motion window.
struct MotionSample: Equatable {
    var t: Double
    var y: Double
}

/// One entry in the readiness window: torso anchor plus the scale to judge jitter against.
struct ReadinessSample: Equatable {
    var t: Double
    /// Nil when a shoulder or hip was missing this frame. Kept in the window anyway
    /// so `observedWindowMs` still measures elapsed time honestly.
    var anchor: PosePoint?
    var shoulderWidth: Double
}

/// One entry in the calibration window for the press-point reference.
struct HandReferenceSample: Equatable {
    var t: Double
    var x: Double
    var y: Double
    var shoulderWidth: Double
}

/// Derives CPR quality metrics from a stream of BlazePose frames.
///
/// Port of `class CprMetricsTracker` in `src/vision/cprMetrics.js:96`. Pure math:
/// no camera, no MediaPipe, no Vision, no wall clock unless one is injected.
///
/// Stateful by necessity. Compression rate needs a window of cycle timestamps, the
/// de-trending baseline is an EMA over frames, and interruption is measured from the
/// last frame that moved. None of that can be derived from a single frame, which is
/// why this is a class with `reset()` rather than a set of free functions.
///
/// Boundaries the JS sets and this port keeps:
///
/// - **No depth.** Monocular pose has no scale, so compression *depth* is never
///   estimated. Rate, placement and posture only.
/// - **Silence over guessing.** Below `minConfidence` every pose-derived field is
///   nil rather than a stale or interpolated value.
///
/// Not thread-safe. Feed it from one queue, as the camera delegate already is.
public final class CprMetricsTracker {
    public let options: CprMetricsOptions

    // MARK: Sliding-window state

    /// Slow EMA of wrist y, the de-trending baseline. Nil until the first frame.
    private var baseline: Double?
    /// Sign of the last deviation from baseline. 0 before the first sample, so the
    /// very first frame can never be mistaken for an upward zero crossing.
    private var lastDevSign: Int = 0
    /// Timestamps of detected compressions, pruned to `rateWindowMs`.
    private var cycleTimestamps: [Double] = []
    private var motionWindow: [MotionSample] = []
    private var readinessWindow: [ReadinessSample] = []
    private var handReferenceWindow: [HandReferenceSample] = []
    /// Latches once calibration completes; the reference never moves after that.
    private var handReference: CprGeometry.HandReference?
    private var lastMotionAt: Double?
    private var totalCompressions: Int = 0
    /// Latching: once compressions have started, an interruption does not unset it.
    private var started: Bool = false

    public init(options: CprMetricsOptions = CprMetricsOptions()) {
        self.options = options
    }

    /// Clears every window and counter back to a fresh session.
    public func reset() {
        baseline = nil
        lastDevSign = 0
        cycleTimestamps = []
        motionWindow = []
        readinessWindow = []
        handReferenceWindow = []
        handReference = nil
        lastMotionAt = nil
        totalCompressions = 0
        started = false
    }

    /// Consumes one frame and returns that frame's metrics.
    ///
    /// Returns nil only for a non-finite `atMs`. The JS silently substitutes
    /// `Date.now()` there (`cprMetrics.js:116`), which this package cannot do -- it
    /// has no ambient clock by design, and a wall-clock fallback would make output
    /// nondeterministic and unreplayable against the fixtures. Callers with a real
    /// timestamp never see nil; callers without one should use the `Clock` overload
    /// below, which reproduces the JS fallback explicitly.
    public func track(frame: PoseFrame, atMs: Double) -> CprQuality? {
        guard atMs.isFinite else { return nil }
        return update(frame: frame, t: atMs)
    }

    /// The JS `Date.now()` fallback, with the clock made an argument.
    public func track(frame: PoseFrame, clock: Clock) -> CprQuality {
        update(frame: frame, t: Double(clock.nowMs()))
    }

    // MARK: - Per-frame pipeline

    private func update(frame: PoseFrame, t: Double) -> CprQuality {
        // A mirrored preview and the tracker-wide `mirrorX` option both mean "this
        // x axis is flipped relative to the patient", so either one triggers the
        // correction. They are ORed rather than XORed: a caller that sets both is
        // stating the same fact twice, and cancelling out would put every
        // left/right coaching cue on the wrong side.
        let mirrorX = options.mirrorX || frame.mirrored

        let leftShoulder = frame.point(at: BlazePoseLandmarkIndex.leftShoulder, mirrorX: mirrorX)
        let rightShoulder = frame.point(at: BlazePoseLandmarkIndex.rightShoulder, mirrorX: mirrorX)
        let leftElbow = frame.point(at: BlazePoseLandmarkIndex.leftElbow, mirrorX: mirrorX)
        let rightElbow = frame.point(at: BlazePoseLandmarkIndex.rightElbow, mirrorX: mirrorX)
        let leftWrist = frame.point(at: BlazePoseLandmarkIndex.leftWrist, mirrorX: mirrorX)
        let rightWrist = frame.point(at: BlazePoseLandmarkIndex.rightWrist, mirrorX: mirrorX)
        let leftHip = frame.point(at: BlazePoseLandmarkIndex.leftHip, mirrorX: mirrorX)
        let rightHip = frame.point(at: BlazePoseLandmarkIndex.rightHip, mirrorX: mirrorX)

        let requiredPoints: [PosePoint?] = [
            leftShoulder, rightShoulder,
            leftElbow, rightElbow,
            leftWrist, rightWrist,
            leftHip, rightHip,
        ]

        let confidence = CprGeometry.averageVisibility(requiredPoints)
        let poseCoverage = CprGeometry.poseCoverage(
            requiredPoints, visibilityFloor: options.visibilityFloor
        )
        let shoulderMid = CprGeometry.midpoint(leftShoulder, rightShoulder)
        let hipMid = CprGeometry.midpoint(leftHip, rightHip)

        // JS `distance(...) || 0.0001`: a zero or NaN width becomes a tiny positive
        // epsilon so the ratio divisions below never blow up. It also means every
        // x-tolerance collapses to ~0, i.e. any lateral offset at all reads as
        // off-centre when the shoulders coincide.
        let shoulderWidth = CprGeometry.orFallback(
            CprGeometry.distance(leftShoulder, rightShoulder), 0.0001
        )

        // Readiness is tracked before the confidence gate, so a low-confidence frame
        // still advances the observation window and can pull stability down. That is
        // the point: "vision not ready" has to be reportable during exactly the
        // frames that are too poor to measure.
        let readiness = trackReadiness(
            t: t,
            confidence: confidence,
            poseCoverage: poseCoverage,
            shoulderMid: shoulderMid,
            hipMid: hipMid,
            shoulderWidth: shoulderWidth
        )

        guard confidence >= options.minConfidence else {
            // Gated: no window is advanced, so a run of unusable frames neither
            // invents compressions nor ages out real ones. Interruption is reported
            // as 0 rather than computed -- the JS passes a literal here -- because
            // we cannot tell a pause from a lost detection.
            return emit(
                compressionRate: nil,
                averageRate: nil,
                handPosition: nil,
                armStraight: nil,
                qualityScore: nil,
                interruptionSeconds: 0,
                confidence: confidence,
                readiness: readiness,
                timestampMs: t
            )
        }

        let wristMid = CprGeometry.midpoint(leftWrist, rightWrist)

        var compressionRate: Double?
        var averageRate: Double?
        if let wristMid {
            trackSignal(y: wristMid.y, t: t)
            let rates = computeRates()
            compressionRate = rates.current
            averageRate = rates.average
        }

        let handReference = trackHandReference(wrist: wristMid, t: t, shoulderWidth: shoulderWidth)
        let handPosition = CprGeometry.classifyHandPosition(
            wrist: wristMid,
            shoulderMid: shoulderMid,
            hipMid: hipMid,
            shoulderWidth: shoulderWidth,
            reference: handReference,
            options: options
        )

        let armStraight = CprGeometry.armStraight(
            leftShoulder: leftShoulder, rightShoulder: rightShoulder,
            leftElbow: leftElbow, rightElbow: rightElbow,
            leftWrist: leftWrist, rightWrist: rightWrist,
            thresholdDeg: options.armStraightDeg
        )

        let interruptionSeconds = computeInterruption(t: t)
        let qualityScore = CprGeometry.qualityScore(
            compressionRate: compressionRate,
            armStraight: armStraight,
            handPosition: handPosition,
            interruptionSeconds: interruptionSeconds,
            options: options
        )

        return emit(
            compressionRate: compressionRate,
            averageRate: averageRate,
            handPosition: handPosition,
            armStraight: armStraight,
            qualityScore: qualityScore,
            interruptionSeconds: interruptionSeconds,
            confidence: confidence,
            readiness: readiness,
            timestampMs: t
        )
    }

    // MARK: - Readiness

    private struct Readiness {
        var visionReady: Bool
        var poseCoverage: Double
        var frameStability: Double
        var observedWindowMs: Int
    }

    private func trackReadiness(
        t: Double,
        confidence: Double,
        poseCoverage: Double,
        shoulderMid: PosePoint?,
        hipMid: PosePoint?,
        shoulderWidth: Double
    ) -> Readiness {
        // Both torso ends are required: `midpoint` alone would happily return the
        // lone surviving endpoint, and an "anchor" that is really just the shoulder
        // would look rock-steady while the camera swung.
        let anchor: PosePoint?
        if let shoulderMid, let hipMid {
            anchor = CprGeometry.midpoint(shoulderMid, hipMid)
        } else {
            anchor = nil
        }
        readinessWindow.append(ReadinessSample(t: t, anchor: anchor, shoulderWidth: shoulderWidth))

        let minT = t - options.readinessWindowMs
        while let first = readinessWindow.first, first.t < minT {
            readinessWindow.removeFirst()
        }

        let observedWindowMs = Self.observedWindowMs(readinessWindow.map(\.t))
        let frameStability = computeFrameStability(observedWindowMs: observedWindowMs)
        let visionReady =
            poseCoverage >= options.readinessCoverageFloor
            && frameStability >= options.readinessStabilityFloor
            && confidence >= options.readinessConfidenceFloor

        return Readiness(
            visionReady: visionReady,
            poseCoverage: CprGeometry.roundMetric(poseCoverage),
            frameStability: CprGeometry.roundMetric(frameStability),
            observedWindowMs: Int(JSNumerics.round(observedWindowMs))
        )
    }

    /// How steady the camera is, 0-1, as the worst of three sub-scores.
    ///
    /// Only *horizontal* anchor drift and *scale* drift count against stability.
    /// Vertical torso travel is excluded on purpose: a rescuer performing
    /// compressions moves up and down by design, and penalising it would mark
    /// correct CPR as an unusable camera view.
    private func computeFrameStability(observedWindowMs: Double) -> Double {
        guard readinessWindow.count >= 2, options.readinessWindowMs > 0 else { return 0 }

        let anchors = readinessWindow.compactMap { sample -> (x: Double, width: Double)? in
            guard let anchor = sample.anchor, sample.shoulderWidth > 0 else { return nil }
            return (anchor.x, sample.shoulderWidth)
        }
        guard anchors.count >= 2 else { return 0 }

        let count = Double(anchors.count)
        let meanX = anchors.reduce(0) { $0 + $1.x } / count
        let meanShoulderWidth = anchors.reduce(0) { $0 + $1.width } / count
        guard meanShoulderWidth > 0 else { return 0 }

        var maxAnchorXJitter: Double = 0
        var maxScaleJitter: Double = 0
        for sample in anchors {
            maxAnchorXJitter = max(maxAnchorXJitter, abs(sample.x - meanX))
            maxScaleJitter = max(maxScaleJitter, abs(sample.width - meanShoulderWidth))
        }

        // Jitter is expressed relative to shoulder width so the score is independent
        // of how far the rescuer is from the camera.
        let xJitterRatio = maxAnchorXJitter / meanShoulderWidth
        let scaleJitterRatio = maxScaleJitter / meanShoulderWidth
        let xScore = CprGeometry.clamp(1 - xJitterRatio / options.frameJitterXToleranceRatio, 0, 1)
        let scaleScore = CprGeometry.clamp(
            1 - scaleJitterRatio / options.frameScaleJitterToleranceRatio, 0, 1
        )
        // Caps stability until a full window has actually been observed, so the
        // first frames of a session can never report "ready" on one lucky sample.
        let observedScore = CprGeometry.clamp(observedWindowMs / options.readinessWindowMs, 0, 1)
        return min(xScore, scaleScore, observedScore)
    }

    // MARK: - Calibrated hand reference

    /// Collects press points until a stable median can be taken, then latches.
    ///
    /// Returns nil in absolute mode, which is what makes `classifyHandPosition`
    /// fall through to the torso-proxy branch.
    private func trackHandReference(
        wrist: PosePoint?, t: Double, shoulderWidth: Double
    ) -> CprGeometry.HandReference? {
        guard options.handPositionReference == .calibrated,
              let wrist,
              shoulderWidth > 0
        else { return nil }

        if let handReference { return handReference }

        handReferenceWindow.append(
            HandReferenceSample(t: t, x: wrist.x, y: wrist.y, shoulderWidth: shoulderWidth)
        )
        let minT = t - options.handReferenceWindowMs
        while let first = handReferenceWindow.first, first.t < minT {
            handReferenceWindow.removeFirst()
        }

        let observedWindowMs = Self.observedWindowMs(handReferenceWindow.map(\.t))
        // Both a sample count and a time span are required: 6 samples arriving in
        // 50 ms describe one instant, not a stable press point.
        guard handReferenceWindow.count >= options.handReferenceMinSamples,
              observedWindowMs >= options.handReferenceWindowMs * 0.6
        else { return nil }

        // Median, not mean: one frame where the wrist is misdetected across the
        // torso would drag a mean reference permanently off-centre.
        guard let x = CprGeometry.median(handReferenceWindow.map(\.x)),
              let y = CprGeometry.median(handReferenceWindow.map(\.y)),
              let width = CprGeometry.median(handReferenceWindow.map(\.shoulderWidth))
        else { return nil }

        let reference = CprGeometry.HandReference(x: x, y: y, shoulderWidth: width)
        handReference = reference
        return reference
    }

    // MARK: - Compression detection

    /// Feeds one wrist-y sample into cycle detection and the motion window.
    private func trackSignal(y: Double, t: Double) {
        // A slow EMA de-trends the signal: compressions show up as wrist y
        // oscillating around it, while the rescuer slowly shifting position moves
        // the baseline instead of registering as a compression. The first sample
        // seeds the baseline exactly, so its deviation is 0.
        let updatedBaseline = baseline.map { $0 + options.baselineAlpha * (y - $0) } ?? y
        baseline = updatedBaseline

        // A deviation of exactly 0 counts as positive, which is why the seeded first
        // frame reads as sign +1 and cannot be mistaken for an upward crossing --
        // that needs a preceding -1.
        let sign = (y - updatedBaseline) >= 0 ? 1 : -1

        // Maintain the motion window before the amplitude gate reads it, so the gate
        // sees the current frame. The same amplitude is consulted for cycle gating
        // and for interruption detection.
        motionWindow.append(MotionSample(t: t, y: y))
        let motionMinT = t - options.interruptionWindowMs
        while let first = motionWindow.first, first.t < motionMinT {
            motionWindow.removeFirst()
        }

        // One upward zero crossing (trough -> rise) is one compression -- but only
        // when recent wrist amplitude exceeds `motionAmplitude`. Counting both
        // crossings would double the rate; counting peaks would need a derivative
        // and be far noisier. The slow EMA trails the signal, so sub-threshold
        // jitter (camera noise) crosses the baseline every other frame; without the
        // amplitude gate that would register phantom compressions, and refreshing
        // `lastMotionAt` here would bypass the interruption gate below. A rejected
        // crossing records no cycle and does not refresh `lastMotionAt`, so the
        // interruption detector can see that motion has stopped.
        if lastDevSign == -1 && sign == 1 {
            if CprGeometry.amplitude(motionWindow) >= options.motionAmplitude {
                cycleTimestamps.append(t)
                totalCompressions += 1
                started = true
                lastMotionAt = t
            }
        }
        lastDevSign = sign

        let rateMinT = t - options.rateWindowMs
        while let first = cycleTimestamps.first, first < rateMinT {
            cycleTimestamps.removeFirst()
        }

        // Peak-to-peak travel, not cycle detection, decides "still moving". Slow or
        // shallow presses that never cross the baseline still count as active CPR,
        // so a struggling rescuer is not told they have stopped.
        if lastMotionAt == nil || CprGeometry.amplitude(motionWindow) >= options.motionAmplitude {
            lastMotionAt = t
        }
    }

    /// Current and window-average compression rates in bpm, each nil when unmeasurable.
    private func computeRates() -> (current: Double?, average: Double?) {
        let cycles = cycleTimestamps
        guard cycles.count >= options.minRateCycles else { return (nil, nil) }

        // bpm from n intervals over a span, rejected outright when it lands outside
        // the plausible band -- a wrong number is worse than none.
        func toBpm(count: Int, span: Double) -> Double? {
            guard span > 0, count > 0 else { return nil }
            let bpm = (Double(count) / span) * 60000
            guard bpm >= options.minRateBpm, bpm <= options.maxRateBpm else { return nil }
            return CprGeometry.round1(bpm)
        }

        let average = toBpm(count: cycles.count - 1, span: cycles[cycles.count - 1] - cycles[0])

        // "Current" reads only the most recent handful of cycles, so a rescuer who
        // just sped up is reflected within about two seconds rather than four.
        let recentCount = min(cycles.count, max(2, options.recentRateCycles))
        let recent = Array(cycles.suffix(recentCount))
        let current = toBpm(count: recent.count - 1, span: recent[recent.count - 1] - recent[0])
            ?? average

        return (current, average)
    }

    /// Seconds since the last frame that moved, rounded to 0.01.
    private func computeInterruption(t: Double) -> Double {
        guard let lastMotionAt else { return 0 }
        let seconds = (t - lastMotionAt) / 1000
        return seconds > 0 ? CprGeometry.round2(seconds) : 0
    }

    // MARK: - Output

    private func emit(
        compressionRate: Double?,
        averageRate: Double?,
        handPosition: HandPosition?,
        armStraight: Bool?,
        qualityScore: Int?,
        interruptionSeconds: Double,
        confidence: Double,
        readiness: Readiness,
        timestampMs: Double
    ) -> CprQuality {
        let basis: HandPositionBasis?
        if handPosition != nil {
            basis = (options.handPositionReference == .calibrated && handReference != nil)
                ? .calibratedTarget
                : .rescuerTorsoProxy
        } else {
            basis = nil
        }

        let posture: ArmPosture?
        switch armStraight {
        case true: posture = .straight
        case false: posture = .bent
        default: posture = nil
        }

        return CprQuality(
            compressionsStarted: started,
            started: started,
            compressionRate: compressionRate,
            currentRate: compressionRate,
            averageRate: averageRate,
            interruptionSeconds: interruptionSeconds,
            handPosition: handPosition.map(WireHandPosition.init),
            handPositionBasis: basis,
            armStraight: armStraight,
            armPosture: posture,
            qualityScore: qualityScore,
            totalCompressions: totalCompressions,
            confidence: CprGeometry.roundMetric(confidence),
            visionReady: readiness.visionReady,
            poseCoverage: readiness.poseCoverage,
            frameStability: readiness.frameStability,
            observedWindowMs: readiness.observedWindowMs,
            timestampMs: timestampMs
        )
    }

    /// Elapsed span of a timestamp window; 0 for fewer than two samples.
    private static func observedWindowMs(_ timestamps: [Double]) -> Double {
        guard timestamps.count >= 2 else { return 0 }
        return max(0, timestamps[timestamps.count - 1] - timestamps[0])
    }
}
