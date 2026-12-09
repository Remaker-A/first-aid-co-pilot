import FirstAidVisionMath
import Foundation

/// Translates Vision's body-pose output into the `PoseFrame` the CPR math expects.
///
/// Two coordinate systems meet here, and they disagree about which way is up:
///
/// | | origin | y axis |
/// |---|---|---|
/// | Vision (`VNRecognizedPoint`) | bottom-left | grows **up** |
/// | `PoseFrame` / BlazePose | top-left | grows **down** |
///
/// So every y has to become `1 - y`. The x axes agree and are left alone.
///
/// **What goes wrong without the flip is not what it looks like.** The obvious
/// guess is that `too_high` and `too_low` swap. What actually happens is worse and
/// quieter: `CprGeometry.classifyHandPosition` computes
/// `torsoLen = hipMid.y - shoulderMid.y` and bails with `guard torsoLen > 0`. With
/// an un-flipped axis a patient lying head-toward-the-top-of-frame has hips at a
/// *smaller* y than shoulders, so `torsoLen` is negative and the function returns
/// nil on every frame. Hand position is then simply never reported -- no wrong
/// advice, no error, just a coaching channel that is permanently silent while the
/// rest of the metrics keep working. `handPositionSurvivesTheFlip` pins it.
///
/// Lives in the pure target so all of that is testable without a camera; the iOS
/// side does nothing but turn `VNHumanBodyPoseObservation.JointName` into `Joint`.
public enum VisionPoseMapper {

    public struct RegionOfInterest: Equatable, Sendable {
        public static let fullImage = RegionOfInterest(x: 0, y: 0, width: 1, height: 1)

        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        fileprivate var isValid: Bool {
            x.isFinite && y.isFinite && width.isFinite && height.isFinite
                && x >= 0 && y >= 0 && width > 0 && height > 0
                && x + width <= 1 && y + height <= 1
        }
    }

    /// The eight joints the CPR math needs, of the nineteen Vision reports.
    ///
    /// Both Vision and BlazePose name sides from the *subject's* perspective, so
    /// this is a straight rename with no left/right swap. Worth restating because
    /// the mistake is invisible in the output: swapping them still produces a
    /// plausible pose, just with `left_offset` and `right_offset` reversed --
    /// which sends the rescuer's hands further from the sternum, not closer.
    public enum Joint: String, CaseIterable, Sendable {
        case leftShoulder
        case rightShoulder
        case leftElbow
        case rightElbow
        case leftWrist
        case rightWrist
        case leftHip
        case rightHip

        public var blazePoseIndex: Int {
            switch self {
            case .leftShoulder: return BlazePoseLandmarkIndex.leftShoulder
            case .rightShoulder: return BlazePoseLandmarkIndex.rightShoulder
            case .leftElbow: return BlazePoseLandmarkIndex.leftElbow
            case .rightElbow: return BlazePoseLandmarkIndex.rightElbow
            case .leftWrist: return BlazePoseLandmarkIndex.leftWrist
            case .rightWrist: return BlazePoseLandmarkIndex.rightWrist
            case .leftHip: return BlazePoseLandmarkIndex.leftHip
            case .rightHip: return BlazePoseLandmarkIndex.rightHip
            }
        }
    }

    /// One joint exactly as Vision reported it -- **not yet flipped**.
    public struct Point: Equatable, Sendable {
        public let joint: Joint
        /// Normalised, 0 at the left edge. Same convention as `PoseFrame`.
        public let x: Double
        /// Normalised, **0 at the bottom** of the image. Flipped by `poseFrame`.
        public let y: Double
        /// `VNRecognizedPoint.confidence`, which becomes `PoseLandmark.visibility`.
        public let confidence: Double

        public init(joint: Joint, x: Double, y: Double, confidence: Double) {
            self.joint = joint
            self.x = x
            self.y = y
            self.confidence = confidence
        }
    }

    /// Drop joints at or below this confidence.
    ///
    /// Zero rather than a tuned threshold, on purpose. Vision returns an entry for
    /// every joint it knows about, scoring the ones it did not find 0 and placing
    /// them at (0, 0) -- a phantom in the image corner that would drag every
    /// midpoint toward it. Those have to go. Everything above them is left for
    /// `CprMetricsOptions` to judge with its own `visibilityFloor` (0.5) and
    /// `minConfidence` (0.5), which are the numbers the JS oracle uses. Filtering
    /// harder here would gate the pipeline on a threshold that exists nowhere in
    /// the reference implementation, and the divergence would only show up as
    /// slightly different `pose_coverage` numbers.
    public static let defaultConfidenceFloor: Double = 0

    /// Builds a frame in `PoseFrame` coordinates.
    ///
    /// - Parameters:
    ///   - points: Vision joints, y still measured from the bottom.
    ///   - mirrored: True for the front camera. Passed through to `PoseFrame`,
    ///     which flips x downstream -- do not pre-flip it here, or
    ///     `CprMetricsTracker` will flip it a second time and every left/right
    ///     cue lands on the wrong side. The back camera (the one a rescuer
    ///     leaning over a patient would use) is not mirrored.
    public static func poseFrame(
        from points: [Point],
        width: Int,
        height: Int,
        mirrored: Bool = false,
        confidenceFloor: Double = VisionPoseMapper.defaultConfidenceFloor,
        regionOfInterest: RegionOfInterest = .fullImage
    ) -> PoseFrame {
        guard regionOfInterest.isValid else {
            return PoseFrame(landmarks: [:], width: width, height: height, mirrored: mirrored)
        }

        var landmarks: [Int: PoseLandmark] = [:]
        for point in points {
            guard point.confidence.isFinite, point.confidence > confidenceFloor,
                  point.x.isFinite, point.y.isFinite
            else { continue }

            landmarks[point.joint.blazePoseIndex] = PoseLandmark(
                x: regionOfInterest.x + point.x * regionOfInterest.width,
                // The whole reason this type exists.
                y: 1 - (regionOfInterest.y + point.y * regionOfInterest.height),
                visibility: point.confidence
            )
        }
        return PoseFrame(landmarks: landmarks, width: width, height: height, mirrored: mirrored)
    }
}
