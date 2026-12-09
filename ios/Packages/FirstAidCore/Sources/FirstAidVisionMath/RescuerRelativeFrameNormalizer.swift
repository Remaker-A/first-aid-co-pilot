/// Removes camera translation and uniform scale from a selected rescuer's pose.
///
/// Hand-held CPR footage should be judged from the rescuer's body, not from the
/// phone's image plane: a camera operator stepping sideways or moving closer must
/// not look like a change in hand placement, pose stability, or wrist motion. The
/// output remains a `PoseFrame` so the existing CPR math can consume it unchanged.
public struct RescuerRelativeFrameNormalizer: Sendable {
    private static let minimumShoulderWidth = 0.000_1

    public init() {}

    /// Maps every finite source joint into a torso-centred coordinate system.
    ///
    /// The shoulder midpoint and hip midpoint establish the translation anchor;
    /// shoulder width establishes the scale. Values are deliberately not clamped
    /// to `0...1`, because clamping a wrist near a frame edge would distort both
    /// arm-angle and CPR-motion calculations. A missing, non-finite, or degenerate
    /// torso produces `nil`, which callers must treat as an unavailable measurement.
    public func normalize(_ frame: PoseFrame) -> PoseFrame? {
        guard let leftShoulder = finiteLandmark(
                  frame.landmarks[BlazePoseLandmarkIndex.leftShoulder]
              ),
              let rightShoulder = finiteLandmark(
                  frame.landmarks[BlazePoseLandmarkIndex.rightShoulder]
              ),
              let leftHip = finiteLandmark(frame.landmarks[BlazePoseLandmarkIndex.leftHip]),
              let rightHip = finiteLandmark(frame.landmarks[BlazePoseLandmarkIndex.rightHip])
        else {
            return nil
        }

        let shoulderMidX = (leftShoulder.x + rightShoulder.x) / 2
        let shoulderMidY = (leftShoulder.y + rightShoulder.y) / 2
        let hipMidX = (leftHip.x + rightHip.x) / 2
        let hipMidY = (leftHip.y + rightHip.y) / 2
        let torsoCenterX = (shoulderMidX + hipMidX) / 2
        let torsoCenterY = (shoulderMidY + hipMidY) / 2

        let shoulderDX = leftShoulder.x - rightShoulder.x
        let shoulderDY = leftShoulder.y - rightShoulder.y
        let shoulderWidth = (shoulderDX * shoulderDX + shoulderDY * shoulderDY).squareRoot()
        guard torsoCenterX.isFinite,
              torsoCenterY.isFinite,
              shoulderWidth.isFinite,
              shoulderWidth > Self.minimumShoulderWidth
        else {
            return nil
        }

        var normalizedLandmarks: [Int: PoseLandmark] = [:]
        normalizedLandmarks.reserveCapacity(frame.landmarks.count)
        for (index, landmark) in frame.landmarks {
            guard let landmark = finiteLandmark(landmark) else { continue }
            let x = 0.5 + (landmark.x - torsoCenterX) / shoulderWidth
            let y = 0.5 + (landmark.y - torsoCenterY) / shoulderWidth
            guard x.isFinite, y.isFinite else { continue }
            normalizedLandmarks[index] = PoseLandmark(x: x, y: y, visibility: landmark.visibility)
        }

        return PoseFrame(
            landmarks: normalizedLandmarks,
            width: frame.width,
            height: frame.height,
            mirrored: frame.mirrored
        )
    }

    private func finiteLandmark(_ landmark: PoseLandmark?) -> PoseLandmark? {
        guard let landmark, landmark.x.isFinite, landmark.y.isFinite else { return nil }
        return landmark
    }
}
