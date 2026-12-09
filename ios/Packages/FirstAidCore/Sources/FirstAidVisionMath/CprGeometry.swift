import Foundation
import FirstAidDomain

/// Stateless pose geometry, ported from the free functions at the bottom of
/// `src/vision/cprMetrics.js`.
///
/// These are `internal` on `PosePoint` inputs but re-exposed as `public` overloads
/// taking `PoseLandmark` at the end of the file, so tests and callers can exercise
/// the same math the tracker uses without reconstructing its private point type.
enum CprGeometry {

    /// Port of `midpoint()` (`cprMetrics.js:448`).
    ///
    /// Preserves the JS `a || b || null` fallback: with one endpoint missing this
    /// returns the *other endpoint unchanged*, not a midpoint. That is load-bearing --
    /// it is why a single visible wrist still drives compression detection, and why
    /// `shoulderMid` survives one occluded shoulder. Visibility takes the minimum so
    /// the derived point is never more trusted than its worst input.
    static func midpoint(_ a: PosePoint?, _ b: PosePoint?) -> PosePoint? {
        guard let a else { return b }
        guard let b else { return a }
        return PosePoint(
            x: (a.x + b.x) / 2,
            y: (a.y + b.y) / 2,
            visibility: Swift.min(a.visibility, b.visibility)
        )
    }

    /// Euclidean distance, 0 when either endpoint is missing (`cprMetrics.js:459`).
    static func distance(_ a: PosePoint?, _ b: PosePoint?) -> Double {
        guard let a, let b else { return 0 }
        return hypot(a.x - b.x, a.y - b.y)
    }

    /// Mean visibility over the present points; 0 when none are present.
    static func averageVisibility(_ points: [PosePoint?]) -> Double {
        let visibilities = points.compactMap { $0?.visibility }
        guard !visibilities.isEmpty else { return 0 }
        return visibilities.reduce(0, +) / Double(visibilities.count)
    }

    /// Fraction of the eight required joints whose visibility clears the floor.
    ///
    /// The denominator is always 8, never `points.count` -- see
    /// `BlazePoseLandmarkIndex.required`.
    static func poseCoverage(_ points: [PosePoint?], visibilityFloor: Double) -> Double {
        guard !points.isEmpty else { return 0 }
        let covered = points.filter { point in
            guard let point else { return false }
            return point.visibility >= visibilityFloor
        }.count
        return Double(covered) / Double(BlazePoseLandmarkIndex.required.count)
    }

    /// Interior angle at `b` in degrees, 0-180. Nil when a point is missing or a
    /// limb segment has zero length, where the angle is undefined rather than 0.
    static func angle(_ a: PosePoint?, _ b: PosePoint?, _ c: PosePoint?) -> Double? {
        guard let a, let b, let c else { return nil }
        let bax = a.x - b.x
        let bay = a.y - b.y
        let bcx = c.x - b.x
        let bcy = c.y - b.y
        let magBA = hypot(bax, bay)
        let magBC = hypot(bcx, bcy)
        guard magBA != 0, magBC != 0 else { return nil }
        // Clamp before acos: the dot product can exceed 1 by an ulp for collinear
        // points, which would make acos return NaN and poison arm_straight.
        let cosine = Swift.max(-1, Swift.min(1, (bax * bcx + bay * bcy) / (magBA * magBC)))
        return acos(cosine) * 180 / Double.pi
    }

    /// Nil when the angle is undefined -- distinct from `false`, which would tell the
    /// rescuer to straighten arms we cannot actually see.
    static func isArmStraight(
        shoulder: PosePoint?, elbow: PosePoint?, wrist: PosePoint?, thresholdDeg: Double
    ) -> Bool? {
        guard let angle = angle(shoulder, elbow, wrist) else { return nil }
        return angle >= thresholdDeg
    }

    /// Combines both arms: either arm bent reports bent.
    ///
    /// Deliberately asymmetric (`cprMetrics.js:509`). A false "bent" costs one
    /// unnecessary coaching line; a false "straight" leaves a rescuer compressing
    /// with bent elbows and no correction.
    static func armStraight(
        leftShoulder: PosePoint?, rightShoulder: PosePoint?,
        leftElbow: PosePoint?, rightElbow: PosePoint?,
        leftWrist: PosePoint?, rightWrist: PosePoint?,
        thresholdDeg: Double
    ) -> Bool? {
        let left = isArmStraight(
            shoulder: leftShoulder, elbow: leftElbow, wrist: leftWrist, thresholdDeg: thresholdDeg
        )
        let right = isArmStraight(
            shoulder: rightShoulder, elbow: rightElbow, wrist: rightWrist, thresholdDeg: thresholdDeg
        )
        if left == nil && right == nil { return nil }
        if left == false || right == false { return false }
        return true
    }

    /// Chest-centre reference established by calibration.
    struct HandReference: Equatable {
        var x: Double
        var y: Double
        var shoulderWidth: Double
    }

    /// Port of `classifyHandPosition()` (`cprMetrics.js:522`).
    static func classifyHandPosition(
        wrist: PosePoint?,
        shoulderMid: PosePoint?,
        hipMid: PosePoint?,
        shoulderWidth: Double,
        reference: HandReference?,
        options: CprMetricsOptions
    ) -> HandPosition? {
        // The shoulder/hip guard runs even in calibrated mode, which does not use
        // either point: no torso, no classification at all.
        guard let wrist, let shoulderMid, let hipMid else { return nil }

        if options.handPositionReference == .calibrated {
            return classifyCalibrated(
                wrist: wrist, reference: reference,
                shoulderWidth: shoulderWidth, options: options
            )
        }

        let torsoLen = hipMid.y - shoulderMid.y
        guard torsoLen > 0 else { return nil }

        // Vertical first: hands off the chest entirely is the more urgent error, and
        // reporting a lateral offset for hands on the abdomen would be misleading.
        let top = shoulderMid.y + options.handYTopRatio * torsoLen
        let bottom = shoulderMid.y + options.handYBottomRatio * torsoLen
        if wrist.y < top { return .tooHigh }
        if wrist.y > bottom { return .tooLow }

        let centerX = (shoulderMid.x + hipMid.x) / 2
        let xTol = options.handXToleranceRatio * shoulderWidth
        let xOffset = wrist.x - centerX
        if xOffset < -xTol { return .leftOffset }
        if xOffset > xTol { return .rightOffset }
        return .center
    }

    /// Drift from a calibrated press point (`cprMetrics.js:566`).
    ///
    /// Returns `.center` rather than nil while the reference is still being
    /// collected: during calibration the rescuer is by definition pressing where
    /// they intend to, so there is nothing to correct yet.
    private static func classifyCalibrated(
        wrist: PosePoint,
        reference: HandReference?,
        shoulderWidth: Double,
        options: CprMetricsOptions
    ) -> HandPosition {
        guard let reference else { return .center }
        // JS `reference.shoulderWidth || shoulderWidth || 0`: a zero or NaN median
        // width falls through to the live one.
        let scale = orFallback(reference.shoulderWidth, shoulderWidth)
        guard scale > 0 else { return .center }

        let xTol = options.relativeHandXToleranceRatio * scale
        let yTol = options.relativeHandYToleranceRatio * scale
        let xOffset = wrist.x - reference.x
        let yOffset = wrist.y - reference.y
        // Horizontal wins over vertical here, the opposite of absolute mode. Kept as
        // the JS has it: only a diagonal drift past both tolerances can tell them
        // apart, and changing the order would silently reclassify those frames.
        if xOffset < -xTol { return .leftOffset }
        if xOffset > xTol { return .rightOffset }
        if yOffset < -yTol { return .tooHigh }
        if yOffset > yTol { return .tooLow }
        return .center
    }

    /// Port of `computeQualityScore()` (`cprMetrics.js:596`).
    ///
    /// 40 points for rate, 20 each for arms, hands, and continuity. Nil rate means
    /// nil score: with no measured rate there is no score to report, and emitting 60
    /// would read as "adequate CPR" when nothing has been observed.
    static func qualityScore(
        compressionRate: Double?,
        armStraight: Bool?,
        handPosition: HandPosition?,
        interruptionSeconds: Double?,
        options: CprMetricsOptions
    ) -> Int? {
        guard let compressionRate else { return nil }

        var score: Double = 0
        if compressionRate >= options.rateLowBpm && compressionRate <= options.rateHighBpm {
            score += 40
        } else {
            let target = (options.rateLowBpm + options.rateHighBpm) / 2
            score += Swift.max(0, 40 - abs(compressionRate - target))
        }
        if armStraight == true { score += 20 }
        if handPosition == .center { score += 20 }
        if (interruptionSeconds ?? 0) < options.interruptionTriggerSeconds { score += 20 }

        return Int(Swift.max(0, Swift.min(100, JSNumerics.round(score))))
    }

    /// Peak-to-peak spread of a motion window; 0 for fewer than two samples.
    static func amplitude(_ window: [MotionSample]) -> Double {
        guard window.count >= 2 else { return 0 }
        var minY = Double.infinity
        var maxY = -Double.infinity
        for sample in window {
            if sample.y < minY { minY = sample.y }
            if sample.y > maxY { maxY = sample.y }
        }
        return maxY - minY
    }

    /// Median with non-finite values dropped; nil when nothing finite remains.
    static func median(_ values: [Double]) -> Double? {
        let sorted = values.filter { $0.isFinite }.sorted()
        guard !sorted.isEmpty else { return nil }
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    static func clamp(_ value: Double, _ minValue: Double, _ maxValue: Double) -> Double {
        Swift.max(minValue, Swift.min(maxValue, value))
    }

    /// JS `a || b` on numbers: falls back when `a` is zero or NaN.
    ///
    /// Swift's `??` is not this -- it triggers on nil, and a computed `0.0` is not
    /// nil. Both sites that need it (`shoulderWidth || 0.0001` and
    /// `reference.shoulderWidth || shoulderWidth`) guard a division, so getting the
    /// falsy set wrong means either a divide-by-zero or a NaN propagating into
    /// every tolerance downstream.
    static func orFallback(_ value: Double, _ fallback: Double) -> Double {
        (value != 0 && !value.isNaN) ? value : fallback
    }

    /// `Math.round(v * 1000) / 1000`, the JS `roundMetric` helper.
    static func roundMetric(_ value: Double) -> Double {
        JSNumerics.round(value * 1000) / 1000
    }

    static func round1(_ value: Double) -> Double {
        JSNumerics.round(value * 10) / 10
    }

    static func round2(_ value: Double) -> Double {
        JSNumerics.round(value * 100) / 100
    }
}

// MARK: - Public entry points

/// The stateless half of the CPR math, callable without a tracker.
///
/// `ruleFeedbackEngine` and the overlay renderer both need to classify a single
/// frame; the JS exports these individually for exactly that reason.
public enum CprMath {

    /// Interior angle at `b` in degrees, 0-180. Nil when undefined.
    public static func angle(
        _ a: PoseLandmark?, _ b: PoseLandmark?, _ c: PoseLandmark?
    ) -> Double? {
        CprGeometry.angle(a?.asPoint, b?.asPoint, c?.asPoint)
    }

    /// Nil when the elbow angle is undefined, so "unknown" never reads as "bent".
    public static func isArmStraight(
        shoulder: PoseLandmark?,
        elbow: PoseLandmark?,
        wrist: PoseLandmark?,
        thresholdDeg: Double = 155
    ) -> Bool? {
        CprGeometry.isArmStraight(
            shoulder: shoulder?.asPoint, elbow: elbow?.asPoint,
            wrist: wrist?.asPoint, thresholdDeg: thresholdDeg
        )
    }

    /// Single-frame hand placement against the rescuer's torso proxy.
    public static func classifyHandPosition(
        wrist: PoseLandmark?,
        shoulderMid: PoseLandmark?,
        hipMid: PoseLandmark?,
        shoulderWidth: Double,
        options: CprMetricsOptions = CprMetricsOptions()
    ) -> HandPosition? {
        CprGeometry.classifyHandPosition(
            wrist: wrist?.asPoint,
            shoulderMid: shoulderMid?.asPoint,
            hipMid: hipMid?.asPoint,
            shoulderWidth: shoulderWidth,
            reference: nil,
            options: options
        )
    }

    /// 0-100 composite, nil when no compression rate has been measured.
    public static func qualityScore(
        compressionRate: Double?,
        armStraight: Bool?,
        handPosition: HandPosition?,
        interruptionSeconds: Double?,
        options: CprMetricsOptions = CprMetricsOptions()
    ) -> Int? {
        CprGeometry.qualityScore(
            compressionRate: compressionRate,
            armStraight: armStraight,
            handPosition: handPosition,
            interruptionSeconds: interruptionSeconds,
            options: options
        )
    }
}

extension PoseLandmark {
    var asPoint: PosePoint {
        PosePoint(x: x, y: y, visibility: visibility)
    }
}
