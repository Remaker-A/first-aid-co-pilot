import Testing
import Foundation
@testable import FirstAidVisionMath

/// Ports the assertions from `PerceptionSignalTest.kt` that cover the two smoothing
/// types, plus the interruption hold.
///
/// These are the Android reference's, not the JS core's: the smoothers live outside
/// `CprMetricsDeriver.kt` and are instantiated per session in `LiveSessionViewModel.kt`.
/// Without them, raw per-frame output chatters and every flicker becomes a spoken
/// correction.
@Suite("Perception smoothing")
struct PerceptionSmoothingTests {

    /// The exact sequence from `handPositionUsesTwoFrameCorrectionAndThreeFrameRelease`.
    ///
    /// Read it as: a correction takes hold in 2 frames, but takes 3 to let go. The
    /// asymmetry is the safety argument -- a wrong hand position is actively harmful,
    /// so flag it fast; retracting a correction prematurely teaches the rescuer to
    /// ignore the next one.
    @Test("hand position uses two-frame correction and three-frame release")
    func handPositionHysteresis() {
        let hysteresis = HandPositionHysteresis()

        // One frame never establishes anything, not even the first reading.
        #expect(hysteresis.update("left") == nil)
        #expect(hysteresis.update("left") == "left")
        #expect(hysteresis.update("center") == "left")
        #expect(hysteresis.update("center") == "left")
        #expect(hysteresis.update("center") == "center")
    }

    /// Alternating noise is exactly what this exists to suppress: agreeing with the
    /// stable value resets the pending candidate, so a 50/50 flicker never
    /// accumulates the frames it needs to flip.
    @Test("alternating readings never flip the stable value")
    func alternatingReadingsDoNotFlip() {
        let hysteresis = HandPositionHysteresis()
        #expect(hysteresis.update("left") == nil)
        #expect(hysteresis.update("left") == "left")

        for _ in 0..<10 {
            #expect(hysteresis.update("center") == "left")
            #expect(hysteresis.update("left") == "left")
        }
    }

    /// A dropped detection is a release, not a correction: losing the pose must not
    /// retract a live correction as fast as a new one lands.
    @Test("a nil reading releases at the slower rate")
    func nilReleasesSlowly() {
        let hysteresis = HandPositionHysteresis()
        _ = hysteresis.update("right")
        #expect(hysteresis.update("right") == "right")

        // Typed as String? explicitly: a bare `nil` is ambiguous between the raw and
        // WireHandPosition overloads.
        let lost: String? = nil
        #expect(hysteresis.update(lost) == "right")
        #expect(hysteresis.update(lost) == "right")
        #expect(hysteresis.update(lost) == nil)
    }

    @Test("the typed overload agrees with the raw one")
    func typedOverloadMatches() {
        let typed = HandPositionHysteresis()
        let raw = HandPositionHysteresis()

        for value in [WireHandPosition.left, .left, .center, .center, .center, .tooLow, .tooLow] {
            #expect(typed.update(value)?.rawValue == raw.update(value.rawValue))
        }
    }

    @Test("reset returns the hysteresis to its initial state")
    func hysteresisReset() {
        let hysteresis = HandPositionHysteresis()
        _ = hysteresis.update("left")
        #expect(hysteresis.update("left") == "left")

        hysteresis.reset()
        #expect(hysteresis.update("left") == nil)
    }

    /// From `qualityScoreUsesEmaAndNormalizesToPercent`.
    ///
    /// The second call passes 100.0, which normalises to 1.0, so the EMA moves from
    /// 0.5 to 0.3*1.0 + 0.7*0.5 = 0.65 -> 65.
    @Test("quality score uses an EMA and normalises to percent")
    func emaQualityScore() {
        let score = EmaQualityScore(alpha: 0.3)
        #expect(score.update(0.5) == 50)
        #expect(score.update(100.0) == 65)
    }

    /// Both scales the codebase uses are accepted: the JS tracker emits 0-100 while
    /// Android perception signals are 0-1.
    @Test("both the 0-1 and 0-100 scales are accepted")
    func emaAcceptsBothScales() {
        let fraction = EmaQualityScore(alpha: 1)
        #expect(fraction.update(0.8) == 80)

        let percent = EmaQualityScore(alpha: 1)
        #expect(percent.update(80.0) == 80)
    }

    /// A gated frame holds the score rather than decaying it. Occlusions are
    /// constant during real CPR -- the rescuer's own body hides a wrist for a frame
    /// or two -- and pulling the score toward zero would report deterioration that
    /// is not happening.
    @Test("a nil score holds the previous value instead of decaying")
    func nilScoreHolds() {
        let score = EmaQualityScore(alpha: 0.3)
        #expect(score.update(Double?.none) == nil)

        #expect(score.update(0.9) == 90)
        #expect(score.update(Double?.none) == 90)
        #expect(score.update(Double?.none) == 90)
    }

    @Test("the integer overload feeds the tracker's own 0-100 score")
    func integerOverloadMatchesDouble() {
        let ints = EmaQualityScore(alpha: 0.3)
        let doubles = EmaQualityScore(alpha: 0.3)

        for value in [100, 80, 60, 100] {
            #expect(ints.update(value) == doubles.update(Double(value)))
        }
    }

    @Test("the EMA converges toward a steady input")
    func emaConverges() throws {
        let score = EmaQualityScore(alpha: 0.3)
        _ = score.update(0.0)
        var last = 0
        for _ in 0..<40 {
            last = try #require(score.update(100.0))
        }
        #expect(last == 100)
    }

    /// From `interruptionTwoSecondsOrMoreIsNotSmoothed`. Below the 2 s coaching
    /// threshold the exact number is noise that would make the counter twitch; at or
    /// above it, the real value passes straight through because that is the reading
    /// the "don't stop compressions" prompt fires on.
    @Test("interruption of two seconds or more is not smoothed")
    func interruptionSmoothing() {
        #expect(smoothInterruptionSeconds(rawSeconds: 3, previousSeconds: 0.5) == 3)
        #expect(smoothInterruptionSeconds(rawSeconds: 1, previousSeconds: 0.5) == 0.5)
        // Exactly at the threshold passes through: the comparison is >=.
        #expect(smoothInterruptionSeconds(rawSeconds: 2, previousSeconds: 0.5) == 2)
        // With no previous reading there is nothing to hold, so the raw value stands.
        #expect(smoothInterruptionSeconds(rawSeconds: 1, previousSeconds: nil) == 1)
    }

    /// The end-to-end reason these types exist: a noisy stream straight off the
    /// tracker would issue a correction on nearly every flip, while the smoothed
    /// stream settles.
    @Test("smoothing collapses a noisy hand-position stream to few changes")
    func smoothingSuppressesChatter() {
        let hysteresis = HandPositionHysteresis()
        // 24 frames of 2-frame-on / 1-frame-off flicker around a genuine left offset.
        let noisy: [String?] = (0..<24).map { $0 % 3 == 2 ? "center" : "left" }

        var rawChanges = 0
        var previousRaw: String??
        for value in noisy {
            if let previousRaw, previousRaw != value { rawChanges += 1 }
            previousRaw = value
        }

        var smoothedChanges = 0
        var previousSmoothed: String??
        for value in noisy {
            let smoothed = hysteresis.update(value)
            if let previousSmoothed, previousSmoothed != smoothed { smoothedChanges += 1 }
            previousSmoothed = smoothed
        }

        #expect(rawChanges >= 14)
        // One transition: nil -> "left", held for the rest of the stream.
        #expect(smoothedChanges == 1)
    }
}
