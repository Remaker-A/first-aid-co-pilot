import Foundation
import FirstAidDomain

/// Debounces hand-position changes so corrections do not chatter.
///
/// Port of `HandPositionHysteresis` in
/// `android/app/src/main/java/com/firstaid/copilot/live/perception/PerceptionSignal.kt:56`.
/// It lives outside the deriver on Android and is instantiated per session by
/// `LiveSessionViewModel.kt:84`, so it is a peer of the tracker here rather than a
/// stage inside it.
///
/// Without it, pose noise at 30fps flips `hand_position` between `center` and
/// `left` several times a second, and each flip is a spoken correction. The
/// asymmetry is the whole design: a correction latches after 2 agreeing frames
/// (fast, because wrong hand placement is actively harmful), while *clearing* one
/// back to centre or unknown takes 3 (slow, because prematurely retracting a
/// correction teaches the rescuer to ignore it).
///
/// Operates on raw strings rather than `HandPosition` because the Android original
/// sits on the wire values and sees `nil` for "no reading this frame" -- a state the
/// enum cannot express. `update(_ raw: WireHandPosition?)` below is the typed
/// convenience wrapper.
public final class HandPositionHysteresis {
    private let correctionFrames: Int
    private let releaseFrames: Int

    private var stableValue: String?
    private var candidateValue: String?
    private var candidateCount: Int = 0

    public init(correctionFrames: Int = 2, releaseFrames: Int = 3) {
        self.correctionFrames = correctionFrames
        self.releaseFrames = releaseFrames
    }

    /// Feeds one raw reading and returns the currently stable value.
    ///
    /// Note the initial output is nil, not the first reading: a single frame never
    /// establishes a position, so the first `update` of a session always returns nil
    /// even for a confident `center`.
    @discardableResult
    public func update(_ rawValue: String?) -> String? {
        if rawValue == stableValue {
            // Agreeing with the stable value cancels any pending candidate, so an
            // alternating center/left/center/left stream never accumulates enough
            // agreeing frames to flip.
            candidateValue = nil
            candidateCount = 0
            return stableValue
        }

        if rawValue == candidateValue {
            candidateCount += 1
        } else {
            candidateValue = rawValue
            candidateCount = 1
        }

        // "Nothing detected" is treated as a release, not a correction: losing the
        // pose must not retract a live correction as fast as a new one lands.
        let requiredFrames = (rawValue == "center" || rawValue == nil)
            ? releaseFrames : correctionFrames
        if candidateCount >= requiredFrames {
            stableValue = rawValue
            candidateValue = nil
            candidateCount = 0
        }
        return stableValue
    }

    /// Typed wrapper over `update(_ rawValue:)`.
    @discardableResult
    public func update(_ raw: WireHandPosition?) -> WireHandPosition? {
        guard let stable = update(raw?.rawValue) else { return nil }
        return WireHandPosition(rawValue: stable)
    }

    public func reset() {
        stableValue = nil
        candidateValue = nil
        candidateCount = 0
    }
}

/// Exponentially smooths the 0-100 quality score.
///
/// Port of `EmaQualityScore` in `PerceptionSignal.kt:88`, instantiated at
/// `LiveSessionViewModel.kt:85`. The per-frame score jumps whenever a rate estimate
/// crosses the 100-120 band edge; a bare readout would strobe. `alpha = 0.3` means
/// roughly a 3-frame time constant -- fast enough to reflect a genuine change within
/// about a tenth of a second at 30fps.
public final class EmaQualityScore {
    private let alpha: Double
    /// Kept in 0-1 internally, converted to percent only on output.
    private var ema: Double?

    public init(alpha: Double = 0.3) {
        self.alpha = alpha
    }

    /// Feeds one raw score and returns the smoothed percentage.
    ///
    /// A nil input **holds** the previous value rather than decaying it. That is
    /// deliberate on Android: gated frames arrive constantly (the rescuer's body
    /// occludes a wrist for a frame or two) and letting them pull the score toward
    /// zero would report deteriorating CPR that is not happening. It also means a
    /// stale score persists indefinitely once readings stop, so callers must gate on
    /// `vision_ready` rather than trusting this to expire.
    @discardableResult
    public func update(_ rawScore: Double?) -> Int? {
        guard let rawScore else {
            guard let ema else { return nil }
            return Int(JSNumerics.round(ema * 100))
        }
        let normalized = Self.normalizeQuality(rawScore)
        let next = ema.map { alpha * normalized + (1 - alpha) * $0 } ?? normalized
        let clamped = CprGeometry.clamp(next, 0, 1)
        ema = clamped
        return Int(JSNumerics.round(clamped * 100))
    }

    /// Integer overload for the tracker's own `quality_score`, which is 0-100.
    @discardableResult
    public func update(_ rawScore: Int?) -> Int? {
        update(rawScore.map(Double.init))
    }

    public func reset() {
        ema = nil
    }

    /// Accepts both scales the codebase uses: `cprMetrics.js` emits 0-100, while the
    /// Android perception signals are 0-1. Values in (0, 1] are ambiguous and are
    /// read as fractions, so a genuine score of 1/100 is indistinguishable from
    /// 100% -- an accepted quirk of the original, preserved because clamping the
    /// other way would misread every fractional caller.
    private static func normalizeQuality(_ rawScore: Double) -> Double {
        rawScore > 1 ? rawScore / 100 : rawScore
    }
}

/// Holds a sub-2-second interruption reading at its previous value.
///
/// Port of `smoothInterruptionSeconds` in `PerceptionSignal.kt:105`. Below the
/// 2 s coaching threshold the exact number is noise that would make the UI counter
/// twitch; at or above it the real value passes through immediately, because that
/// is the reading the "don't stop compressions" prompt fires on.
public func smoothInterruptionSeconds(
    rawSeconds: Double, previousSeconds: Double?
) -> Double {
    rawSeconds >= 2 ? rawSeconds : (previousSeconds ?? rawSeconds)
}
