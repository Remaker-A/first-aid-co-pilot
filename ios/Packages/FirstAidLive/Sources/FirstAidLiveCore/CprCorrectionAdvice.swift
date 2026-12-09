import FirstAidVisionMath

/// The one correction to give the rescuer right now.
///
/// Pure, and deliberately not inside the view: the priority order below is a
/// clinical judgement, not a layout decision, and keeping it here means it is
/// covered by `swift test` on macOS rather than only by looking at a phone.
///
/// **Only one correction is ever returned.** A rescuer doing compressions can
/// act on one instruction; a list of three is a list they will read none of.
public struct CprCorrectionAdvice: Equatable, Sendable {

    public enum Kind: Equatable, Sendable {
        case handTooFarLeft
        case handTooFarRight
        case handTooHigh
        case handTooLow
        case rateTooSlow
        case rateTooFast
        case armBent
        case good
    }

    /// Which way to move. Nil when nothing needs moving.
    public enum Arrow: String, Equatable, Sendable {
        case up
        case down
        case left
        case right

        public init?(rawValue raw: String?) {
            guard let raw, let arrow = Arrow(rawValue: raw) else { return nil }
            self = arrow
        }
    }

    /// How loudly to say it.
    public enum Severity: Equatable, Sendable {
        /// Wrong in a way that makes the compressions ineffective.
        case alert
        /// Working, but off target.
        case adjust
        /// On target -- reassurance, not a correction.
        case calm
    }

    public let kind: Kind
    public let arrow: Arrow?
    public let severity: Severity

    public init(kind: Kind, arrow: Arrow?, severity: Severity) {
        self.kind = kind
        self.arrow = arrow
        self.severity = severity
    }

    /// The target compression rate band, inclusive.
    public static let targetRate = 100...120

    /// What to say. One short imperative -- it is read at a glance, mid-compression.
    public var message: String {
        switch kind {
        case .handTooFarLeft: return "手往右移到胸口中央"
        case .handTooFarRight: return "手往左移到胸口中央"
        case .handTooHigh: return "手往下移到两乳头连线中点"
        case .handTooLow: return "手往上移到两乳头连线中点"
        case .rateTooSlow: return "快一点"
        case .rateTooFast: return "慢一点"
        case .armBent: return "手臂伸直，用上半身向下压"
        case .good: return "按压良好"
        }
    }

    /// The correction for a reading, or nil when there is nothing trustworthy to
    /// correct against.
    ///
    /// Returning nil rather than a cheerful default is the safety property here.
    /// Android fills this gap with a demo ticker that invents a hand position and
    /// a rate every 850ms and then draws a red arrow against them -- telling a
    /// rescuer to move their hands based on a measurement that does not exist.
    /// No reading means no advice.
    ///
    /// `engineArrow` is `visual_overlay.correction_arrow`, the rule engine's own
    /// direction. It wins over the one derived here: the engine can see session
    /// history that a single frame cannot.
    public static func advice(
        for metrics: CprLiveMetrics, engineArrow: String? = nil
    ) -> CprCorrectionAdvice? {
        guard metrics.hasUsableReading else { return nil }
        let engine = Arrow(rawValue: engineArrow)

        // Placement first. Compressions in the wrong place do no good at any
        // rate, so this outranks tempo.
        if let position = metrics.handPosition {
            switch position {
            case .left:
                return .init(kind: .handTooFarLeft, arrow: engine ?? .right, severity: .alert)
            case .right:
                return .init(kind: .handTooFarRight, arrow: engine ?? .left, severity: .alert)
            case .tooHigh:
                return .init(kind: .handTooHigh, arrow: engine ?? .down, severity: .alert)
            case .tooLow:
                return .init(kind: .handTooLow, arrow: engine ?? .up, severity: .alert)
            case .center:
                break
            }
        }

        // Then tempo. Outranks posture because a bent arm still moves blood
        // while a wrong rate barely does.
        if let rate = metrics.rateBpm {
            let bpm = Int(rate.rounded())
            if bpm < targetRate.lowerBound {
                return .init(kind: .rateTooSlow, arrow: engine ?? .up, severity: .adjust)
            }
            if bpm > targetRate.upperBound {
                return .init(kind: .rateTooFast, arrow: engine ?? .down, severity: .adjust)
            }
        }

        // `== false`, never `!armStraight`. Nil means the arm was not visible,
        // which is not the same claim as "the arm is bent" and must not raise a
        // correction against the rescuer.
        if metrics.armStraight == false {
            return .init(kind: .armBent, arrow: engine ?? .down, severity: .adjust)
        }

        return .init(kind: .good, arrow: nil, severity: .calm)
    }
}
