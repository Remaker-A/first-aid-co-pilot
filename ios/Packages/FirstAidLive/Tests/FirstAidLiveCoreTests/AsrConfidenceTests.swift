import Testing
@testable import FirstAidLiveCore

/// Pins how a recogniser's per-segment scores become the one number the reducer
/// arbitrates on.
///
/// The two cases that carry weight are `allZeroScoresAreUnscored` (0 and nil are
/// the same to `FactArbitration`, but not the same in the handover record) and
/// `longSegmentsCountForMore` (drop the duration weighting and it still returns a
/// plausible-looking number -- just the wrong one).
@Suite("ASR confidence")
struct AsrConfidenceTests {

    private func segment(_ confidence: Double, _ duration: Double) -> AsrConfidence.Segment {
        AsrConfidence.Segment(confidence: confidence, duration: duration)
    }

    @Test("No segments means no score")
    func emptyIsNil() {
        #expect(AsrConfidence.weightedMean([]) == nil)
    }

    @Test("An all-zero result is unscored, not scored zero")
    func allZeroScoresAreUnscored() {
        // This is what every partial result looks like, and -- on some hardware --
        // what on-device finals look like too. Reporting 0.0 would write a
        // conflict row claiming the recogniser judged the utterance worthless.
        #expect(AsrConfidence.weightedMean([segment(0, 1.0), segment(0, 2.0)]) == nil)
    }

    @Test("A single scored segment passes through")
    func singleSegment() {
        let mean = AsrConfidence.weightedMean([segment(0.87, 1.5)])
        #expect(mean != nil)
        #expect(abs((mean ?? 0) - 0.87) < 0.0001)
    }

    @Test("Longer segments count for more than short ones")
    func longSegmentsCountForMore() {
        // 0.9 over 3s and 0.3 over 1s. Duration-weighted that is 0.75; counting
        // segments equally it would be 0.60. The gap straddles nothing important
        // on its own, but it is the difference between clearing
        // `strongConfidenceFloor` (0.75) and not.
        let mean = AsrConfidence.weightedMean([segment(0.9, 3.0), segment(0.3, 1.0)])
        #expect(mean != nil)
        #expect(abs((mean ?? 0) - 0.75) < 0.0001)
        // Stated explicitly so removing the weighting fails here and not only on
        // the tolerance above.
        #expect(abs((mean ?? 0) - 0.60) > 0.0001)
    }

    @Test("Unscored segments drag the mean down rather than being skipped")
    func zeroScoredSegmentsAreKept() {
        // Skipping them would report 0.9 -- the confidence of the half the
        // recogniser was sure about, presented as confidence in the whole
        // utterance. Keeping them reports 0.45, which is below
        // `conflictConfidenceFloor` and biases toward asking the rescuer again.
        let mean = AsrConfidence.weightedMean([segment(0.9, 1.0), segment(0, 1.0)])
        #expect(mean != nil)
        #expect(abs((mean ?? 0) - 0.45) < 0.0001)
    }

    @Test("Missing durations fall back to an unweighted mean instead of nil")
    func zeroDurationsStillScore() {
        // Losing a real score because the recogniser omitted the weights would be
        // worse than weighting them equally.
        let mean = AsrConfidence.weightedMean([segment(0.8, 0), segment(0.4, 0)])
        #expect(mean != nil)
        #expect(abs((mean ?? 0) - 0.6) < 0.0001)
    }

    @Test("Non-finite scores are ignored and out-of-range scores are clamped")
    func malformedInput() {
        let withNaN = AsrConfidence.weightedMean([segment(.nan, 1.0), segment(0.8, 1.0)])
        #expect(withNaN != nil)
        #expect(abs((withNaN ?? 0) - 0.8) < 0.0001)

        let tooHigh = AsrConfidence.weightedMean([segment(2.0, 1.0)])
        #expect(tooHigh == 1.0)

        let negativeDuration = AsrConfidence.weightedMean([segment(0.5, -3.0)])
        #expect(negativeDuration != nil)
        #expect(abs((negativeDuration ?? 0) - 0.5) < 0.0001)
    }
}
