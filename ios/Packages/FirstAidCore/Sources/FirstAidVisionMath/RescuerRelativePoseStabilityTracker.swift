/// Reliability of a hand-held rescuer pose after camera translation and scale
/// have been removed.
public struct RescuerRelativePoseStability: Equatable, Sendable {
    public let score: Double
    public let observedWindowMs: Double
    public let isReliable: Bool

    public init(score: Double, observedWindowMs: Double, isReliable: Bool) {
        self.score = score
        self.observedWindowMs = observedWindowMs
        self.isReliable = isReliable
    }
}

/// Measures shape continuity in rescuer-relative coordinates.
///
/// `CprMetricsTracker` normally judges camera stability from torso translation
/// and scale. The hand-held normalizer deliberately makes both constant, so using
/// that score alone would make readiness automatic after one second. This tracker
/// instead follows torso shape and upper-arm lengths: camera pan/zoom cancels out,
/// true wrist compression motion remains free to vary, and high-confidence joint
/// jumps still make the pose unavailable.
public final class RescuerRelativePoseStabilityTracker {
    public struct Configuration: Equatable, Sendable {
        public var windowMs: Double
        public var featureJitterToleranceRatio: Double
        public var visibilityFloor: Double
        public var reliabilityFloor: Double

        public init(
            windowMs: Double = 1_000,
            featureJitterToleranceRatio: Double = 0.25,
            visibilityFloor: Double = 0.50,
            reliabilityFloor: Double = 0.65
        ) {
            self.windowMs = windowMs
            self.featureJitterToleranceRatio = featureJitterToleranceRatio
            self.visibilityFloor = visibilityFloor
            self.reliabilityFloor = reliabilityFloor
        }
    }

    private struct Sample {
        let timeMs: Double
        let features: [Double]?
    }

    public let configuration: Configuration
    private var samples: [Sample] = []

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    public func reset() {
        samples.removeAll(keepingCapacity: true)
    }

    public func track(frame: PoseFrame, atMs: Double) -> RescuerRelativePoseStability {
        guard atMs.isFinite else {
            reset()
            return RescuerRelativePoseStability(score: 0, observedWindowMs: 0, isReliable: false)
        }
        if let last = samples.last, atMs < last.timeMs {
            reset()
        }

        samples.append(Sample(timeMs: atMs, features: features(from: frame)))
        let minimumTimeMs = atMs - configuration.windowMs
        while let first = samples.first, first.timeMs < minimumTimeMs {
            samples.removeFirst()
        }

        let observedWindowMs: Double
        if let first = samples.first, let last = samples.last, samples.count >= 2 {
            observedWindowMs = max(0, last.timeMs - first.timeMs)
        } else {
            observedWindowMs = 0
        }

        let validFeatures = samples.compactMap(\.features)
        let coverageScore = samples.isEmpty
            ? 0
            : Double(validFeatures.count) / Double(samples.count)
        let observedScore = configuration.windowMs > 0
            ? Self.clamp(observedWindowMs / configuration.windowMs)
            : 0
        let jitterScore = featureStability(validFeatures)
        let score = min(coverageScore, observedScore, jitterScore)
        return RescuerRelativePoseStability(
            score: score,
            observedWindowMs: observedWindowMs,
            isReliable: score >= configuration.reliabilityFloor
        )
    }

    private func features(from frame: PoseFrame) -> [Double]? {
        func landmark(_ index: Int) -> PoseLandmark? {
            guard let point = frame.landmarks[index],
                  point.x.isFinite, point.y.isFinite,
                  point.visibility.isFinite,
                  point.visibility >= configuration.visibilityFloor
            else { return nil }
            return point
        }

        guard let leftShoulder = landmark(BlazePoseLandmarkIndex.leftShoulder),
              let rightShoulder = landmark(BlazePoseLandmarkIndex.rightShoulder),
              let leftElbow = landmark(BlazePoseLandmarkIndex.leftElbow),
              let rightElbow = landmark(BlazePoseLandmarkIndex.rightElbow),
              let leftHip = landmark(BlazePoseLandmarkIndex.leftHip),
              let rightHip = landmark(BlazePoseLandmarkIndex.rightHip)
        else { return nil }

        let shoulderMidX = (leftShoulder.x + rightShoulder.x) / 2
        let shoulderMidY = (leftShoulder.y + rightShoulder.y) / 2
        let hipMidX = (leftHip.x + rightHip.x) / 2
        let hipMidY = (leftHip.y + rightHip.y) / 2
        return [
            rightShoulder.y - leftShoulder.y,
            hipMidX - shoulderMidX,
            hipMidY - shoulderMidY,
            Self.distance(leftHip, rightHip),
            Self.distance(leftShoulder, leftElbow),
            Self.distance(rightShoulder, rightElbow),
        ]
    }

    private func featureStability(_ rows: [[Double]]) -> Double {
        guard rows.count >= 2, let dimensionCount = rows.first?.count, dimensionCount > 0,
              configuration.featureJitterToleranceRatio > 0
        else { return 0 }

        var worstNormalizedDeviation = 0.0
        for dimension in 0..<dimensionCount {
            let values = rows.map { $0[dimension] }
            let mean = values.reduce(0, +) / Double(values.count)
            // Near-zero orientation features still need an absolute reference
            // scale; 0.25 is one quarter of normalized shoulder width.
            let featureScale = max(abs(mean), 0.25)
            let deviation = values.map { abs($0 - mean) / featureScale }.max() ?? 0
            worstNormalizedDeviation = max(worstNormalizedDeviation, deviation)
        }
        return Self.clamp(
            1 - worstNormalizedDeviation / configuration.featureJitterToleranceRatio
        )
    }

    private static func distance(_ lhs: PoseLandmark, _ rhs: PoseLandmark) -> Double {
        let dx = lhs.x - rhs.x
        let dy = lhs.y - rhs.y
        return (dx * dx + dy * dy).squareRoot()
    }

    private static func clamp(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}
