import Foundation

/// Which reference frame `hand_position` is measured against.
///
/// Port of the `handPositionReference` string in `cprMetrics.js:80`.
public enum HandPositionReference: String, Codable, Sendable, CaseIterable {
    /// Derive a chest proxy from the rescuer's own shoulder/hip geometry. Works
    /// without ever detecting the patient, at the cost of assuming the rescuer is
    /// leaning over the chest.
    case absolute
    /// Treat the first stable press point as chest centre and report drift from it.
    /// Better when the patient or manikin is not detected at all.
    case calibrated
}

/// The 30 tunables of `DEFAULT_CPR_METRICS_OPTIONS` (`cprMetrics.js:53`).
///
/// Every default here is transcribed from the JS and pinned by
/// `optionDefaultsMatchJavaScript` against the `defaults` block of the generated
/// fixture file, so a change in the JS turns this red rather than drifting quietly.
///
/// Values are `Double` wherever the JS mixes them into floating-point arithmetic
/// (timestamps, ratios, thresholds) and `Int` only for genuine counts. Making
/// `rateWindowMs` an `Int` would force a conversion on the hot path in
/// `t - rateWindowMs`, where `t` is a JS-style `Double` millisecond.
public struct CprMetricsOptions: Equatable, Sendable {
    /// Un-mirror the x axis before any geometry runs. Set for a front camera whose
    /// preview is flipped; see `PoseFrame.mirrored` for the per-frame equivalent.
    public var mirrorX: Bool = false

    /// Mean visibility across the eight required joints below which every
    /// pose-derived field is emitted as null rather than guessed. The web caller
    /// passes 0.62; the library default is deliberately looser.
    public var minConfidence: Double = 0.5
    /// Per-joint visibility that counts as "covered" for `pose_coverage`.
    public var visibilityFloor: Double = 0.5

    public var rateWindowMs: Double = 4000
    /// Below this many compressions in the window, rate is null instead of noisy.
    public var minRateCycles: Int = 3
    /// How many recent cycles define the *current* rate; older cycles in the window
    /// only feed `average_rate`.
    public var recentRateCycles: Int = 4
    /// Rates outside this band are treated as detection artefacts and reported as
    /// null. A rescuer genuinely compressing at 45 bpm therefore shows no rate at
    /// all rather than a low one -- the JS chooses silence over a wrong number.
    public var minRateBpm: Double = 50
    public var maxRateBpm: Double = 160

    public var readinessWindowMs: Double = 1000
    public var readinessCoverageFloor: Double = 0.75
    public var readinessStabilityFloor: Double = 0.7
    public var readinessConfidenceFloor: Double = 0.75

    /// Declared by the JS but read by nothing in it. Kept so the options table stays
    /// a faithful 1:1 port and a future JS change that starts using it is a one-line
    /// diff here rather than a new field.
    public var frameJitterToleranceRatio: Double = 0.15
    public var frameJitterXToleranceRatio: Double = 0.35
    public var frameScaleJitterToleranceRatio: Double = 0.25

    /// EMA rate for the de-trending baseline. Slow on purpose: the baseline must
    /// track the rescuer drifting over the patient without following the
    /// compressions themselves, or every cycle would flatten into it.
    public var baselineAlpha: Double = 0.05
    public var interruptionWindowMs: Double = 1500
    /// Peak-to-peak wrist travel over `interruptionWindowMs` that still counts as
    /// active CPR.
    public var motionAmplitude: Double = 0.006
    public var interruptionTriggerSeconds: Double = 2

    public var armStraightDeg: Double = 155

    public var handPositionReference: HandPositionReference = .absolute
    public var handReferenceWindowMs: Double = 1200
    public var handReferenceMinSamples: Int = 6
    public var relativeHandXToleranceRatio: Double = 0.55
    public var relativeHandYToleranceRatio: Double = 0.65

    public var handXToleranceRatio: Double = 0.35
    /// Vertical band, as a fraction of torso length below the shoulder line, that
    /// counts as the chest.
    public var handYTopRatio: Double = 0.1
    public var handYBottomRatio: Double = 0.6

    public var rateLowBpm: Double = 100
    public var rateHighBpm: Double = 120

    public init() {}
}

// MARK: - Codable

extension CprMetricsOptions: Codable {
    /// JS field names verbatim, so a fixture can carry the options block straight
    /// out of `DEFAULT_CPR_METRICS_OPTIONS`.
    enum CodingKeys: String, CodingKey {
        case mirrorX
        case minConfidence
        case visibilityFloor
        case rateWindowMs
        case minRateCycles
        case recentRateCycles
        case minRateBpm
        case maxRateBpm
        case readinessWindowMs
        case readinessCoverageFloor
        case readinessStabilityFloor
        case readinessConfidenceFloor
        case frameJitterToleranceRatio
        case frameJitterXToleranceRatio
        case frameScaleJitterToleranceRatio
        case baselineAlpha
        case interruptionWindowMs
        case motionAmplitude
        case interruptionTriggerSeconds
        case armStraightDeg
        case handPositionReference
        case handReferenceWindowMs
        case handReferenceMinSamples
        case relativeHandXToleranceRatio
        case relativeHandYToleranceRatio
        case handXToleranceRatio
        case handYTopRatio
        case handYBottomRatio
        case rateLowBpm
        case rateHighBpm
    }

    /// Missing keys fall back to the default, mirroring the JS
    /// `{ ...DEFAULT_CPR_METRICS_OPTIONS, ...options }` spread. That lets a fixture
    /// record only the overrides a case actually sets.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d<T: Decodable>(_ key: CodingKeys, _ current: T) throws -> T {
            try c.decodeIfPresent(T.self, forKey: key) ?? current
        }
        mirrorX = try d(.mirrorX, mirrorX)
        minConfidence = try d(.minConfidence, minConfidence)
        visibilityFloor = try d(.visibilityFloor, visibilityFloor)
        rateWindowMs = try d(.rateWindowMs, rateWindowMs)
        minRateCycles = try d(.minRateCycles, minRateCycles)
        recentRateCycles = try d(.recentRateCycles, recentRateCycles)
        minRateBpm = try d(.minRateBpm, minRateBpm)
        maxRateBpm = try d(.maxRateBpm, maxRateBpm)
        readinessWindowMs = try d(.readinessWindowMs, readinessWindowMs)
        readinessCoverageFloor = try d(.readinessCoverageFloor, readinessCoverageFloor)
        readinessStabilityFloor = try d(.readinessStabilityFloor, readinessStabilityFloor)
        readinessConfidenceFloor = try d(.readinessConfidenceFloor, readinessConfidenceFloor)
        frameJitterToleranceRatio = try d(.frameJitterToleranceRatio, frameJitterToleranceRatio)
        frameJitterXToleranceRatio = try d(.frameJitterXToleranceRatio, frameJitterXToleranceRatio)
        frameScaleJitterToleranceRatio = try d(.frameScaleJitterToleranceRatio, frameScaleJitterToleranceRatio)
        baselineAlpha = try d(.baselineAlpha, baselineAlpha)
        interruptionWindowMs = try d(.interruptionWindowMs, interruptionWindowMs)
        motionAmplitude = try d(.motionAmplitude, motionAmplitude)
        interruptionTriggerSeconds = try d(.interruptionTriggerSeconds, interruptionTriggerSeconds)
        armStraightDeg = try d(.armStraightDeg, armStraightDeg)
        handPositionReference = try d(.handPositionReference, handPositionReference)
        handReferenceWindowMs = try d(.handReferenceWindowMs, handReferenceWindowMs)
        handReferenceMinSamples = try d(.handReferenceMinSamples, handReferenceMinSamples)
        relativeHandXToleranceRatio = try d(.relativeHandXToleranceRatio, relativeHandXToleranceRatio)
        relativeHandYToleranceRatio = try d(.relativeHandYToleranceRatio, relativeHandYToleranceRatio)
        handXToleranceRatio = try d(.handXToleranceRatio, handXToleranceRatio)
        handYTopRatio = try d(.handYTopRatio, handYTopRatio)
        handYBottomRatio = try d(.handYBottomRatio, handYBottomRatio)
        rateLowBpm = try d(.rateLowBpm, rateLowBpm)
        rateHighBpm = try d(.rateHighBpm, rateHighBpm)
    }
}
