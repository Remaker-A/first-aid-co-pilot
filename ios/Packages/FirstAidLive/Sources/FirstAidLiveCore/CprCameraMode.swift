import FirstAidVisionMath

/// The explicitly selected physical camera setup for a CPR coaching session.
///
/// The application deliberately does not infer this from image content. A wrong
/// inference could make a hand-held camera look like an unstable fixed camera,
/// or vice versa, and create unsafe feedback.
public enum CprCameraMode: String, Codable, CaseIterable, Equatable, Sendable {
    case fixedStand
    case bystanderHandheld
}

/// A finite point in a normalised camera coordinate space.
///
/// Coordinates are not clamped to `0...1`: the hand-held normalisation stage
/// intentionally produces values outside the source image when a body joint is
/// near an edge. What matters to the selector is that the geometry is finite.
public struct NormalizedPoint: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init?(x: Double, y: Double) {
        guard x.isFinite, y.isFinite else { return nil }
        self.x = x
        self.y = y
    }
}

/// A single human-pose observation reduced to the geometry required to identify
/// a CPR rescuer across frames.
///
/// It stays independent of Vision so the selection state machine can be tested
/// on macOS and does not retain image data. The four torso anchors are required
/// because an association without a finite torso position is unsafe; other CPR
/// keypoints may be absent and are reflected in `coverage`.
public struct PoseCandidate: Equatable, Sendable {
    public let frame: PoseFrame
    public let torsoCenter: NormalizedPoint?
    public let shoulderWidth: Double
    public let coverage: Double
    public let confidence: Double

    public init?(frame: PoseFrame) {
        func usable(_ index: Int) -> PoseLandmark? {
            guard let landmark = frame.landmarks[index],
                  landmark.x.isFinite,
                  landmark.y.isFinite,
                  landmark.visibility.isFinite,
                  landmark.visibility > 0
            else {
                return nil
            }
            return landmark
        }

        let observed = BlazePoseLandmarkIndex.required.compactMap(usable)
        let coverage = Double(observed.count) / Double(BlazePoseLandmarkIndex.required.count)
        let confidence = observed.isEmpty
            ? 0
            : observed.map(\.visibility).reduce(0, +) / Double(observed.count)

        guard let leftShoulder = usable(BlazePoseLandmarkIndex.leftShoulder),
              let rightShoulder = usable(BlazePoseLandmarkIndex.rightShoulder),
              let leftHip = usable(BlazePoseLandmarkIndex.leftHip),
              let rightHip = usable(BlazePoseLandmarkIndex.rightHip)
        else {
            return nil
        }

        let shoulderWidth = Self.distance(leftShoulder, rightShoulder)
        guard shoulderWidth.isFinite, shoulderWidth > 0.000_1 else { return nil }

        let shoulderMidX = (leftShoulder.x + rightShoulder.x) / 2
        let shoulderMidY = (leftShoulder.y + rightShoulder.y) / 2
        let hipMidX = (leftHip.x + rightHip.x) / 2
        let hipMidY = (leftHip.y + rightHip.y) / 2
        guard let torsoCenter = NormalizedPoint(
            x: (shoulderMidX + hipMidX) / 2,
            y: (shoulderMidY + hipMidY) / 2
        ) else {
            return nil
        }

        self.frame = frame
        self.torsoCenter = torsoCenter
        self.shoulderWidth = shoulderWidth
        self.coverage = coverage
        self.confidence = confidence
    }

    private static func distance(_ lhs: PoseLandmark, _ rhs: PoseLandmark) -> Double {
        let dx = lhs.x - rhs.x
        let dy = lhs.y - rhs.y
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// The public, safety-oriented result of rescuer association.
///
/// `temporarilyLost` intentionally carries no candidate: callers must clear CPR
/// corrections rather than keep drawing or speaking from a previously selected
/// body while its current pose cannot be measured.
public enum RescuerSelection: Equatable, Sendable {
    case searching
    case tracking(candidate: PoseCandidate)
    case temporarilyLost
}
