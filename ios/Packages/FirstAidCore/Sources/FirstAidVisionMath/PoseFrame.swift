import Foundation

/// BlazePose landmark indices used by the CPR math.
///
/// Port of the `PoseLandmark` index table in `src/vision/cprMetrics.js:20`. Named
/// for the model rather than for the struct below, which carries a *point* -- the JS
/// overloads one name for both concepts and Swift cannot.
public enum BlazePoseLandmarkIndex {
    public static let leftShoulder = 11
    public static let rightShoulder = 12
    public static let leftElbow = 13
    public static let rightElbow = 14
    public static let leftWrist = 15
    public static let rightWrist = 16
    public static let leftHip = 23
    public static let rightHip = 24

    /// The eight joints `pose_coverage` is measured against, in the JS order.
    ///
    /// Coverage divides by this array's count rather than by the number of points
    /// actually supplied (`cprMetrics.js:479` divides by `REQUIRED_POSE_LANDMARKS.length`),
    /// so a caller passing fewer points still reports a fraction of eight.
    public static let required: [Int] = [
        leftShoulder, rightShoulder,
        leftElbow, rightElbow,
        leftWrist, rightWrist,
        leftHip, rightHip,
    ]
}

/// One detected joint in normalised image coordinates: x grows right, y grows down.
public struct PoseLandmark: Equatable, Sendable {
    public var x: Double
    public var y: Double
    /// Detector confidence for this joint. The JS reads `visibility ?? presence ?? 1`;
    /// a caller with only a presence score should pass it here.
    public var visibility: Double

    public init(x: Double, y: Double, visibility: Double = 1) {
        self.x = x
        self.y = y
        self.visibility = visibility
    }
}

/// One frame of pose output.
///
/// Landmarks are keyed by BlazePose index rather than held in a dense array because
/// the detector legitimately omits joints, and `[Int: PoseLandmark]` makes "absent"
/// unrepresentable-as-zero. The JS passes a sparse array whose holes read as
/// `undefined`; a Swift array would have to be `[PoseLandmark?]` and stay
/// index-aligned by hand.
public struct PoseFrame: Equatable, Sendable {
    public var landmarks: [Int: PoseLandmark]

    /// Source frame dimensions.
    ///
    /// Deliberately unused by the metrics: every computation below works in
    /// normalised coordinates, exactly as the JS does, so introducing pixel sizes
    /// into the math would break parity (and would silently make hand-position
    /// tolerances aspect-ratio dependent). They travel with the frame because the
    /// overlay renderer on the platform side needs them, and splitting them into a
    /// second type would mean two objects per frame at 30fps.
    public var width: Int
    public var height: Int

    /// True when the landmarks come from a mirrored preview (front camera), so the
    /// x axis is flipped relative to the patient. See `CprMetricsOptions.mirrorX`
    /// for how this combines with the tracker-wide setting.
    public var mirrored: Bool

    public init(
        landmarks: [Int: PoseLandmark],
        width: Int = 0,
        height: Int = 0,
        mirrored: Bool = false
    ) {
        self.landmarks = landmarks
        self.width = width
        self.height = height
        self.mirrored = mirrored
    }
}

/// A resolved landmark: finite coordinates plus a finite visibility.
///
/// Distinct from `PoseLandmark` because the JS `landmarkPoint()` is a *filter* --
/// it returns null for a missing or non-finite landmark, and every downstream
/// helper is written against "point or null". Keeping that distinction in the type
/// system is what stops a NaN from reaching the trigonometry.
struct PosePoint: Equatable {
    var x: Double
    var y: Double
    var visibility: Double
}

extension PoseFrame {
    /// Port of `landmarkPoint()` (`cprMetrics.js:430`).
    ///
    /// Mirroring flips x in place and does **not** swap the left/right indices: the
    /// JS mirrors the coordinate only, so landmark 15 stays "the wrist the detector
    /// called left" while its x becomes patient-relative. Swapping indices as well
    /// would double-correct and invert every hand-position call.
    func point(at index: Int, mirrorX: Bool) -> PosePoint? {
        guard let landmark = landmarks[index] else { return nil }
        guard landmark.x.isFinite, landmark.y.isFinite else { return nil }
        // JS coerces a non-finite visibility to 1 rather than dropping the point,
        // so a detector that reports NaN confidence still contributes geometry.
        let visibility = landmark.visibility.isFinite ? landmark.visibility : 1
        return PosePoint(
            x: mirrorX ? 1 - landmark.x : landmark.x,
            y: landmark.y,
            visibility: visibility
        )
    }
}
