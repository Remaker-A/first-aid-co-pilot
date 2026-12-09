import Foundation
import Testing
@testable import FirstAidVisionMath

@Suite("Rescuer-relative pose normalization")
struct RescuerRelativeFrameNormalizerTests {

    /// A complete, upright rescuer fixture whose coordinates can be translated and
    /// uniformly scaled to model a hand-held camera moving around a stationary
    /// body. All joints are transformed together, so there is no actual CPR wrist
    /// motion in these fixtures.
    private func frame(
        centerX: Double = 0.50,
        centerY: Double = 0.50,
        scale: Double = 1,
        mirrored: Bool = false
    ) -> PoseFrame {
        func point(_ x: Double, _ y: Double) -> PoseLandmark {
            PoseLandmark(
                x: centerX + (x - 0.50) * scale,
                y: centerY + (y - 0.50) * scale,
                visibility: 0.90
            )
        }

        return PoseFrame(
            landmarks: [
                BlazePoseLandmarkIndex.leftShoulder: point(0.40, 0.30),
                BlazePoseLandmarkIndex.rightShoulder: point(0.60, 0.30),
                BlazePoseLandmarkIndex.leftElbow: point(0.40, 0.40),
                BlazePoseLandmarkIndex.rightElbow: point(0.60, 0.40),
                BlazePoseLandmarkIndex.leftWrist: point(0.50, 0.45),
                BlazePoseLandmarkIndex.rightWrist: point(0.50, 0.45),
                BlazePoseLandmarkIndex.leftHip: point(0.40, 0.70),
                BlazePoseLandmarkIndex.rightHip: point(0.60, 0.70),
            ],
            width: 720,
            height: 1280,
            mirrored: mirrored
        )
    }

    private func sameGeometry(_ lhs: PoseFrame, _ rhs: PoseFrame) throws -> Bool {
        for index in BlazePoseLandmarkIndex.required {
            let a = try #require(lhs.landmarks[index])
            let b = try #require(rhs.landmarks[index])
            guard abs(a.x - b.x) < 0.000_000_001,
                  abs(a.y - b.y) < 0.000_000_001,
                  abs(a.visibility - b.visibility) < 0.000_000_001
            else {
                return false
            }
        }
        return lhs.width == rhs.width && lhs.height == rhs.height && lhs.mirrored == rhs.mirrored
    }

    /// Would fail if the normalizer ignored translation, used an absolute rather
    /// than shoulder-relative scale, or dropped image metadata needed downstream.
    @Test("translation and scale collapse to one torso-relative pose")
    func removesCameraTranslationAndScale() throws {
        let normalizer = RescuerRelativeFrameNormalizer()
        let original = try #require(normalizer.normalize(frame(mirrored: true)))
        let moved = try #require(normalizer.normalize(
            frame(centerX: 0.72, centerY: 0.63, scale: 1.35, mirrored: true)
        ))

        #expect(try sameGeometry(original, moved))

        let originalQuality = CprMetricsTracker().track(frame: original, atMs: 0)
        let movedQuality = CprMetricsTracker().track(frame: moved, atMs: 0)
        #expect(originalQuality?.handPosition == movedQuality?.handPosition)
        #expect(originalQuality?.armStraight == movedQuality?.armStraight)
    }

    /// Would fail if a missing torso endpoint, non-finite anchor, or zero shoulder
    /// width were coerced into a fabricated coordinate that looks measurable.
    @Test("missing or degenerate torso anchors are rejected")
    func rejectsDegenerateAnchors() {
        let normalizer = RescuerRelativeFrameNormalizer()

        var missingHip = frame()
        missingHip.landmarks[BlazePoseLandmarkIndex.leftHip] = nil

        var zeroWidth = frame()
        zeroWidth.landmarks[BlazePoseLandmarkIndex.rightShoulder] = PoseLandmark(
            x: 0.40, y: 0.30, visibility: 0.90
        )

        var nonFinite = frame()
        nonFinite.landmarks[BlazePoseLandmarkIndex.leftShoulder] = PoseLandmark(
            x: .nan, y: 0.30, visibility: 0.90
        )

        #expect(normalizer.normalize(missingHip) == nil)
        #expect(normalizer.normalize(zeroWidth) == nil)
        #expect(normalizer.normalize(nonFinite) == nil)
    }

    /// Would fail if a hand-held camera's repeated pan and zoom were allowed to
    /// become wrist motion in the CPR-rate tracker.
    @Test("camera pan and zoom do not manufacture compressions from static hands")
    func removesCameraMotionFromCompressionSignal() throws {
        let normalizer = RescuerRelativeFrameNormalizer()
        let tracker = CprMetricsTracker()
        var last: CprQuality?

        for sample in 0...300 {
            let timeMs = Double(sample) * 20
            let phase = 2 * Double.pi * 110 / 60 * Double(sample) / 50
            let raw = frame(
                centerX: 0.50 + 0.12 * sin(phase),
                centerY: 0.50 + 0.08 * cos(phase),
                scale: 1 + 0.15 * sin(phase)
            )
            last = tracker.track(frame: try #require(normalizer.normalize(raw)), atMs: timeMs)
        }

        let quality = try #require(last)
        #expect(quality.compressionsStarted == false)
        #expect(quality.compressionRate == nil)
        #expect(quality.visionReady == true)
    }

    @Test("relative stability accepts a steady pose after its observation window")
    func relativeStabilityAcceptsSteadyPose() throws {
        let normalizer = RescuerRelativeFrameNormalizer()
        let stability = RescuerRelativePoseStabilityTracker()
        var result: RescuerRelativePoseStability?

        for sample in 0...50 {
            let movedCamera = frame(
                centerX: 0.45 + Double(sample) * 0.002,
                centerY: 0.55,
                scale: 1 + 0.10 * sin(Double(sample) / 8)
            )
            result = stability.track(
                frame: try #require(normalizer.normalize(movedCamera)),
                atMs: Double(sample) * 20
            )
        }

        #expect(result?.isReliable == true)
        #expect((result?.score ?? 0) >= 0.65)
    }

    @Test("high-confidence relative joint jitter does not become vision-ready")
    func relativeStabilityRejectsJointJitter() throws {
        let normalizer = RescuerRelativeFrameNormalizer()
        let stability = RescuerRelativePoseStabilityTracker()
        var result: RescuerRelativePoseStability?

        for sample in 0...50 {
            var jittered = frame()
            let elbowX = sample.isMultiple(of: 2) ? 0.18 : 0.48
            jittered.landmarks[BlazePoseLandmarkIndex.leftElbow] = PoseLandmark(
                x: elbowX,
                y: 0.40,
                visibility: 0.99
            )
            result = stability.track(
                frame: try #require(normalizer.normalize(jittered)),
                atMs: Double(sample) * 20
            )
        }

        #expect(result?.isReliable == false)
        #expect((result?.score ?? 1) < 0.65)
    }
}
