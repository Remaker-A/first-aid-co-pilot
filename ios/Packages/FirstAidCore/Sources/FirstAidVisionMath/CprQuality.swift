import Foundation
import FirstAidDomain

/// Hand placement as it appears on the `cpr_quality` wire.
///
/// Distinct from `HandPosition` because `toWireHandPosition()` (`cprMetrics.js:416`)
/// collapses the lateral cases: `left_offset` ships as `left`, `right_offset` as
/// `right`, while the vertical cases pass through unchanged. `ruleFeedbackEngine`
/// accepts both spellings, but the contract with `server.js` is the short one.
public enum WireHandPosition: String, Codable, Equatable, Sendable, CaseIterable {
    case center
    case left
    case right
    case tooHigh = "too_high"
    case tooLow = "too_low"

    public init(_ handPosition: HandPosition) {
        switch handPosition {
        case .center: self = .center
        case .leftOffset: self = .left
        case .rightOffset: self = .right
        case .tooHigh: self = .tooHigh
        case .tooLow: self = .tooLow
        }
    }
}

/// Which reference the reported `hand_position` was measured against, so a consumer
/// can tell a torso-geometry guess from a calibrated drift measurement.
public enum HandPositionBasis: String, Codable, Equatable, Sendable {
    case calibratedTarget = "calibrated_target"
    case rescuerTorsoProxy = "rescuer_torso_proxy"
}

/// Text form of `arm_straight`, emitted alongside the boolean.
public enum ArmPosture: String, Codable, Equatable, Sendable {
    case straight
    case bent
}

/// One frame's worth of CPR quality metrics.
///
/// The full 18-key object `CprMetricsTracker.update()` emits (`cprMetrics.js:372`).
/// Several keys are deliberate duplicates -- `compressions_started`/`started` and
/// `compression_rate`/`current_rate` carry identical values -- because
/// `normalizeCprQualityForEvent` in `server.js` and the Android snapshot reader
/// each look up a different one. Dropping either alias would leave one consumer
/// reading undefined.
///
/// Optional fields are genuinely absent measurements, not zeroes. That distinction
/// is the whole point of the confidence gate: below `minConfidence` the tracker
/// reports null for everything pose-derived rather than guessing, and a consumer
/// that coalesced those to 0 would coach against a fabricated 0 bpm.
public struct CprQuality: Codable, Equatable, Sendable {
    /// True once any compression cycle has ever been detected. Latches: it does not
    /// go back to false during an interruption.
    public var compressionsStarted: Bool
    /// Alias of `compressionsStarted`.
    public var started: Bool

    /// Rate over the most recent `recentRateCycles`, in bpm, rounded to 0.1.
    /// Nil when too few cycles are in the window or the estimate falls outside
    /// `minRateBpm ... maxRateBpm`.
    public var compressionRate: Double?
    /// Alias of `compressionRate`.
    public var currentRate: Double?
    /// Rate across every cycle in the 4 s window.
    public var averageRate: Double?

    /// Seconds since wrist motion last exceeded `motionAmplitude`, rounded to 0.01.
    public var interruptionSeconds: Double

    public var handPosition: WireHandPosition?
    public var handPositionBasis: HandPositionBasis?

    public var armStraight: Bool?
    public var armPosture: ArmPosture?

    /// 0-100 composite, nil whenever `compressionRate` is nil.
    public var qualityScore: Int?
    public var totalCompressions: Int

    /// Mean visibility over the eight required joints, rounded to 0.001.
    public var confidence: Double
    /// Coverage, stability and confidence all clear their readiness floors.
    public var visionReady: Bool
    /// Fraction of the eight required joints above `visibilityFloor`, to 0.001.
    public var poseCoverage: Double
    /// 0-1 camera-steadiness estimate, to 0.001.
    public var frameStability: Double
    /// Span of the readiness window actually observed, in ms.
    public var observedWindowMs: Int

    public var timestampMs: Double

    enum CodingKeys: String, CodingKey {
        case compressionsStarted = "compressions_started"
        case started
        case compressionRate = "compression_rate"
        case currentRate = "current_rate"
        case averageRate = "average_rate"
        case interruptionSeconds = "interruption_seconds"
        case handPosition = "hand_position"
        case handPositionBasis = "hand_position_basis"
        case armStraight = "arm_straight"
        case armPosture = "arm_posture"
        case qualityScore = "quality_score"
        case totalCompressions = "total_compressions"
        case confidence
        case visionReady = "vision_ready"
        case poseCoverage = "pose_coverage"
        case frameStability = "frame_stability"
        case observedWindowMs = "observed_window_ms"
        case timestampMs = "timestamp_ms"
    }

    /// Encodes nil as an explicit `null` rather than omitting the key.
    ///
    /// `encodeIfPresent` would drop `compression_rate` entirely on a gated frame,
    /// but the JS object always carries all 18 keys with `null` values. A consumer
    /// distinguishing "key absent" from "explicitly unmeasured" -- which
    /// `sessionReducer` does, see `Tristate` -- would read the omission as "this
    /// frame said nothing about the rate" and keep a stale value alive.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(compressionsStarted, forKey: .compressionsStarted)
        try c.encode(started, forKey: .started)
        try c.encode(compressionRate, forKey: .compressionRate)
        try c.encode(currentRate, forKey: .currentRate)
        try c.encode(averageRate, forKey: .averageRate)
        try c.encode(interruptionSeconds, forKey: .interruptionSeconds)
        try c.encode(handPosition, forKey: .handPosition)
        try c.encode(handPositionBasis, forKey: .handPositionBasis)
        try c.encode(armStraight, forKey: .armStraight)
        try c.encode(armPosture, forKey: .armPosture)
        try c.encode(qualityScore, forKey: .qualityScore)
        try c.encode(totalCompressions, forKey: .totalCompressions)
        try c.encode(confidence, forKey: .confidence)
        try c.encode(visionReady, forKey: .visionReady)
        try c.encode(poseCoverage, forKey: .poseCoverage)
        try c.encode(frameStability, forKey: .frameStability)
        try c.encode(observedWindowMs, forKey: .observedWindowMs)
        try c.encode(timestampMs, forKey: .timestampMs)
    }
}
