import Foundation

public enum SpatialUnavailableReason: String, Equatable, Sendable {
    case lidarNotSupported
    case depthConfigurationFailed
}

public enum SpatialLimitation: String, Equatable, Sendable {
    case visionEstimateOnly
    case targetNotLocked
    case identityMismatch
    case staleDepth
    case insufficientDepthCoverage
    case deviceMoving
}

public enum SpatialGuidanceStatus: Equatable, Sendable {
    case inactive
    case checkingHardware
    case calibrating
    case active
    case limited(SpatialLimitation)
    case unavailable(SpatialUnavailableReason)
}

/// A display-only result from the experimental 3D branch.
///
/// It deliberately carries no `CprQuality` and cannot be submitted to the
/// medical reducer. `usesMeasuredDepth` is true only when Vision reports that
/// LiDAR, rather than its reference-height estimate, contributed to the pose.
public struct SpatialGuidanceUpdate: Equatable, Sendable {
    public var status: SpatialGuidanceStatus
    public var depthAgeMs: Double?
    public var usesMeasuredDepth: Bool
    public var timestampMs: Double

    public init(
        status: SpatialGuidanceStatus,
        depthAgeMs: Double? = nil,
        usesMeasuredDepth: Bool = false,
        timestampMs: Double
    ) {
        self.status = status
        self.depthAgeMs = depthAgeMs
        self.usesMeasuredDepth = usesMeasuredDepth
        self.timestampMs = timestampMs
    }
}

public enum SpatialGuidancePresentation {
    public static func label(for status: SpatialGuidanceStatus) -> String {
        switch status {
        case .inactive: "空间指导未启用"
        case .checkingHardware: "正在检查 LiDAR"
        case .calibrating: "空间定位校准中"
        case .active: "LiDAR 空间定位已锁定"
        case .limited(.visionEstimateOnly): "仅有 3D 估计，已限制空间提示"
        case .limited(.targetNotLocked): "正在锁定施救者"
        case .limited(.identityMismatch): "3D 目标不一致，已暂停空间提示"
        case .limited(.staleDepth): "深度画面过期，已暂停空间提示"
        case .limited(.insufficientDepthCoverage): "LiDAR 覆盖不足，已限制空间提示"
        case .limited(.deviceMoving): "手机正在移动，已暂停空间提示"
        case .unavailable(.lidarNotSupported): "本机无 LiDAR，已保留平面指导"
        case .unavailable(.depthConfigurationFailed): "深度相机不可用，已保留平面指导"
        }
    }
}

public enum SpatialJoint: CaseIterable, Equatable, Hashable, Sendable {
    case leftShoulder
    case rightShoulder
    case leftWrist
    case rightWrist
}

public struct SpatialProjectedPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Confirms that Vision's 3D body is the same person selected by the safe 2D
/// pipeline. The coordinate-origin conversion is kept in this pure boundary so
/// the camera adapter cannot accidentally compare vertically mirrored bodies.
public enum SpatialIdentityMatcher {
    public static func matches(
        lockedTopLeft: [SpatialJoint: SpatialProjectedPoint],
        projectedBottomLeft: [SpatialJoint: SpatialProjectedPoint],
        maximumMeanDistance: Double = 0.12,
        minimumJointCount: Int = 3
    ) -> Bool {
        let distances = SpatialJoint.allCases.compactMap { joint -> Double? in
            guard let locked = lockedTopLeft[joint],
                  let projected = projectedBottomLeft[joint],
                  locked.x.isFinite, locked.y.isFinite,
                  projected.x.isFinite, projected.y.isFinite
            else { return nil }
            let dx = locked.x - projected.x
            let dy = locked.y - (1 - projected.y)
            return (dx * dx + dy * dy).squareRoot()
        }
        guard distances.count >= minimumJointCount else { return false }
        return distances.reduce(0, +) / Double(distances.count) <= maximumMeanDistance
    }
}

public struct SpatialEvidence: Equatable, Sendable {
    public var hasLidar: Bool
    public var depthConfigured: Bool
    public var hasVision3D: Bool
    public var targetLocked: Bool
    public var identityMatched: Bool
    public var depthCoverageSufficient: Bool
    public var deviceStable: Bool
    public var depthAgeMs: Double?
    public var timestampMs: Double?

    public init(
        hasLidar: Bool,
        depthConfigured: Bool = false,
        hasVision3D: Bool = false,
        targetLocked: Bool = false,
        identityMatched: Bool = false,
        depthCoverageSufficient: Bool = false,
        deviceStable: Bool = true,
        depthAgeMs: Double? = nil,
        timestampMs: Double? = nil
    ) {
        self.hasLidar = hasLidar
        self.depthConfigured = depthConfigured
        self.hasVision3D = hasVision3D
        self.targetLocked = targetLocked
        self.identityMatched = identityMatched
        self.depthCoverageSufficient = depthCoverageSufficient
        self.deviceStable = deviceStable
        self.depthAgeMs = depthAgeMs
        self.timestampMs = timestampMs
    }

    public static func trusted(
        timestampMs: Double,
        depthAgeMs: Double = 0,
        identityMatched: Bool = true
    ) -> SpatialEvidence {
        SpatialEvidence(
            hasLidar: true,
            depthConfigured: true,
            hasVision3D: true,
            targetLocked: true,
            identityMatched: identityMatched,
            depthCoverageSufficient: true,
            deviceStable: true,
            depthAgeMs: depthAgeMs,
            timestampMs: timestampMs
        )
    }
}

public final class SpatialGuidanceGate {
    public let requiredStableSamples: Int
    public let maximumDepthAgeMs: Double
    private var stableSamples = 0

    public init(requiredStableSamples: Int = 5, maximumDepthAgeMs: Double = 250) {
        self.requiredStableSamples = max(1, requiredStableSamples)
        self.maximumDepthAgeMs = maximumDepthAgeMs
    }

    public func reset() {
        stableSamples = 0
    }

    public func evaluate(_ evidence: SpatialEvidence) -> SpatialGuidanceStatus {
        guard evidence.hasLidar else { return fail(.unavailable(.lidarNotSupported)) }
        guard evidence.depthConfigured else {
            if evidence.hasVision3D { return fail(.limited(.visionEstimateOnly)) }
            return fail(.unavailable(.depthConfigurationFailed))
        }
        guard evidence.hasVision3D else { return fail(.limited(.visionEstimateOnly)) }
        guard evidence.targetLocked else { return fail(.limited(.targetNotLocked)) }
        guard evidence.identityMatched else { return fail(.limited(.identityMismatch)) }
        guard evidence.deviceStable else { return fail(.limited(.deviceMoving)) }
        guard evidence.depthCoverageSufficient else {
            return fail(.limited(.insufficientDepthCoverage))
        }
        guard let depthAgeMs = evidence.depthAgeMs,
              depthAgeMs.isFinite,
              depthAgeMs >= 0,
              depthAgeMs <= maximumDepthAgeMs
        else { return fail(.limited(.staleDepth)) }

        stableSamples += 1
        return stableSamples >= requiredStableSamples ? .active : .calibrating
    }

    private func fail(_ status: SpatialGuidanceStatus) -> SpatialGuidanceStatus {
        stableSamples = 0
        return status
    }
}
