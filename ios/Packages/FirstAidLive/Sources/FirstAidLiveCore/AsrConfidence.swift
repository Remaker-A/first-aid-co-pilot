import Foundation

/// Collapses a recogniser's per-segment scores into the single number
/// `UserInput.confidence` carries.
///
/// This is small but not incidental. `PerceptionEvent.UserInput` documents that
/// the ASR backend must report a *real* measurement rather than a constant, and
/// `FactArbitration` explains why: `normalizeConfidence` treats a missing score
/// as 0, so an unscored spoken fact can never clear `conflictConfidenceFloor`
/// (0.6) and can never hold ground against a contradicting sensor reading. A
/// constant would either fake certainty the recogniser never expressed, or
/// permanently under-weight everything the rescuer says.
///
/// Kept here, in the pure target, so the weighting is testable on macOS without
/// a microphone -- `SpeechRecognizerService` only translates
/// `SFTranscriptionSegment` into `Segment` and hands the array over.
public enum AsrConfidence {

    /// One recognised span, as reported by the recogniser.
    ///
    /// Mirrors the two fields of `SFTranscriptionSegment` this needs, so the pure
    /// target never has to import Speech.
    public struct Segment: Equatable, Sendable {
        /// 0...1. **Zero means "no score", not "certainly wrong"** -- it is what
        /// `SFTranscriptionSegment` reports whenever the recogniser has not
        /// computed a value, which is the case for every partial result.
        public let confidence: Double
        /// Seconds of audio this segment covers.
        public let duration: TimeInterval

        public init(confidence: Double, duration: TimeInterval) {
            self.confidence = confidence
            self.duration = duration
        }
    }

    /// Duration-weighted mean score, or nil when the recogniser declined to score.
    ///
    /// Three decisions worth stating:
    ///
    /// 1. **Weighted by duration, not by segment count.** A one-syllable filler and
    ///    a two-second clause should not count equally; the long span carries more
    ///    of the meaning the router will act on. Falls back to an unweighted mean
    ///    when no usable duration is reported, rather than returning nil -- losing a
    ///    real score over a missing weight would be the worse failure.
    ///
    /// 2. **All-zero input returns nil, not 0.** Both end up as 0 inside
    ///    `FactArbitration.normalizeConfidence`, so this changes no arbitration
    ///    outcome; what it changes is the record. A conflict row (and the handover
    ///    report built from it) that reads `confidence: 0` claims the recogniser
    ///    scored the utterance and scored it worthless. `null` says it never
    ///    scored -- which is the truth, and the difference a clinician reading the
    ///    handover would care about.
    ///
    /// 3. **Zero-scored segments inside a partly-scored result are kept**, dragging
    ///    the mean down rather than being skipped. That biases toward a lower
    ///    score, which biases toward re-asking the rescuer -- the direction
    ///    `FactArbitration` names as the conservative one.
    public static func weightedMean(_ segments: [Segment]) -> Double? {
        let usable = segments.filter { $0.confidence.isFinite && $0.confidence > 0 }
        guard !usable.isEmpty else { return nil }

        // Weights come from the whole set, not just the scored part: a long
        // unscored span is evidence of uncertainty and should still count.
        let scored = segments.filter { $0.confidence.isFinite }
        let weights = scored.map { max(0, $0.duration.isFinite ? $0.duration : 0) }
        let totalWeight = weights.reduce(0, +)

        let mean: Double
        if totalWeight > 0 {
            let sum = zip(scored, weights).reduce(0.0) { $0 + $1.0.confidence * $1.1 }
            mean = sum / totalWeight
        } else {
            mean = scored.reduce(0.0) { $0 + $1.confidence } / Double(scored.count)
        }

        guard mean.isFinite else { return nil }
        return min(1, max(0, mean))
    }
}
