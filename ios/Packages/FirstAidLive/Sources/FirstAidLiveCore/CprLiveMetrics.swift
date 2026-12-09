import FirstAidVisionMath

/// The part of `CprQuality` the rescue screen actually renders.
///
/// A narrow projection rather than passing the full eighteen-key object through:
/// this value is compared for equality every time the metrics source publishes
/// (five times a second during compressions), and most of `CprQuality` --
/// `observedWindowMs`, `frameStability`, the duplicate aliases -- would only
/// make that comparison more expensive without changing a pixel.
///
/// Every field stays optional where `CprQuality`'s is. That is the whole point
/// of the confidence gate upstream: below the visibility floor the tracker
/// reports nil rather than guessing, and a view that coalesced nil to zero would
/// coach against a rate of 0 bpm that was never measured.
public struct CprLiveMetrics: Equatable, Sendable {
    /// Compressions per minute, or nil when too few cycles are in the window.
    public var rateBpm: Double?
    /// Hand placement relative to the chest centre, or nil when unmeasured.
    public var handPosition: WireHandPosition?
    /// Whether the compressing arm is straight, or nil when unmeasured.
    ///
    /// Consumers must test `== false`, never `!armStraight` -- nil means "we
    /// could not see", which is not the same claim as "the arm is bent" and must
    /// not raise a correction.
    public var armStraight: Bool?
    /// Lifetime compression count. Monotonic; does not reset across a pause.
    public var totalCompressions: Int
    /// 0-100 composite, nil whenever the rate is nil.
    public var qualityScore: Int?
    /// Coverage, stability and confidence have all cleared their floors, so the
    /// numbers above are worth showing.
    public var visionReady: Bool

    /// Direct construction, for tests and SwiftUI previews.
    ///
    /// The camera path always goes through `init(_ quality:)`; nothing in the app
    /// builds one of these by hand.
    public init(
        rateBpm: Double? = nil,
        handPosition: WireHandPosition? = nil,
        armStraight: Bool? = nil,
        totalCompressions: Int = 0,
        qualityScore: Int? = nil,
        visionReady: Bool = false
    ) {
        self.rateBpm = rateBpm
        self.handPosition = handPosition
        self.armStraight = armStraight
        self.totalCompressions = totalCompressions
        self.qualityScore = qualityScore
        self.visionReady = visionReady
    }

    public init(_ quality: CprQuality) {
        rateBpm = quality.compressionRate
        handPosition = quality.handPosition
        armStraight = quality.armStraight
        totalCompressions = quality.totalCompressions
        qualityScore = quality.qualityScore
        visionReady = quality.visionReady
    }

    /// Whether there is enough here to coach from.
    ///
    /// The correction hint and the metric cells both gate on this. Without it a
    /// dropped frame or a rescuer momentarily out of shot would leave the last
    /// good reading on screen, and the rescuer would be corrected against a
    /// measurement that no longer describes what their hands are doing.
    public var hasUsableReading: Bool {
        visionReady && rateBpm != nil
    }
}
