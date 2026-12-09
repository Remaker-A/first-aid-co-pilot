import Testing
@testable import FirstAidLiveCore

@Suite("Spatial guidance trust gate")
struct SpatialGuidanceGateTests {
    @Test("3D projection must stay on the same 2D rescuer")
    func projectedIdentityMatching() {
        let locked: [SpatialJoint: SpatialProjectedPoint] = [
            .leftShoulder: .init(x: 0.40, y: 0.30),
            .rightShoulder: .init(x: 0.60, y: 0.30),
            .leftWrist: .init(x: 0.48, y: 0.48),
            .rightWrist: .init(x: 0.52, y: 0.48),
        ]
        // Vision 3D projections use a bottom-left origin.
        let samePerson: [SpatialJoint: SpatialProjectedPoint] = [
            .leftShoulder: .init(x: 0.41, y: 0.69),
            .rightShoulder: .init(x: 0.59, y: 0.70),
            .leftWrist: .init(x: 0.49, y: 0.51),
            .rightWrist: .init(x: 0.53, y: 0.52),
        ]
        let bystander: [SpatialJoint: SpatialProjectedPoint] = [
            .leftShoulder: .init(x: 0.76, y: 0.69),
            .rightShoulder: .init(x: 0.91, y: 0.69),
            .leftWrist: .init(x: 0.82, y: 0.49),
            .rightWrist: .init(x: 0.88, y: 0.49),
        ]

        #expect(SpatialIdentityMatcher.matches(lockedTopLeft: locked, projectedBottomLeft: samePerson))
        #expect(!SpatialIdentityMatcher.matches(lockedTopLeft: locked, projectedBottomLeft: bystander))
    }

    @Test func noLidarIsUnavailable() {
        let gate = SpatialGuidanceGate()
        #expect(gate.evaluate(.init(hasLidar: false)) == .unavailable(.lidarNotSupported))
    }

    @Test func visionOnlyIsLimited() {
        let gate = SpatialGuidanceGate()
        #expect(gate.evaluate(.init(hasLidar: true, hasVision3D: true)) == .limited(.visionEstimateOnly))
    }

    @Test func mismatchInvalidatesActiveImmediately() {
        let gate = SpatialGuidanceGate(requiredStableSamples: 2)
        let good = SpatialEvidence.trusted(timestampMs: 1_000)
        #expect(gate.evaluate(good) == .calibrating)
        #expect(gate.evaluate(.trusted(timestampMs: 1_033)) == .active)
        #expect(gate.evaluate(.trusted(timestampMs: 1_066, identityMatched: false)) == .limited(.identityMismatch))
    }

    @Test func staleDepthNeverActivates() {
        let gate = SpatialGuidanceGate(requiredStableSamples: 1)
        #expect(gate.evaluate(.trusted(timestampMs: 1_000, depthAgeMs: 251)) == .limited(.staleDepth))
    }
}
