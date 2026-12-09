import FirstAidVisionMath
import Foundation

/// Decides which camera frames become `PerceptionEvent`s.
///
/// The camera produces 30 pose frames a second and `SessionReducer` is not built
/// for that: every event it accepts is appended to the session log, aged against
/// TTLs, and run through the full turn pipeline. Thirty turns a second would bury
/// the handover report in noise and burn battery for readings no human could act
/// on.
///
/// **The tracker still sees every frame.** Only submission is throttled, never
/// `CprMetricsTracker.track`. Compression rate is recovered from the oscillation
/// of the wrist's y coordinate, so dropping five of every six frames would alias
/// a 110 bpm compression into nonsense. The split is: track at camera rate, report
/// at human rate.
public struct CprQualityGate: Sendable {

    /// Twice a second. Fast enough that a hand-position correction lands while the
    /// hands are still wrong, slow enough that the log stays readable.
    public static let defaultMinIntervalMs: Int64 = 500

    private let minIntervalMs: Int64
    private var lastSubmittedAtMs: Int64?
    private var lastCompressionsStarted = false

    public init(minIntervalMs: Int64 = CprQualityGate.defaultMinIntervalMs) {
        self.minIntervalMs = minIntervalMs
    }

    /// Whether this reading should be sent to the reducer.
    ///
    /// Three rules, in order:
    ///
    /// 1. **The first reading always goes.** It is what tells the session the
    ///    camera exists at all.
    /// 2. **The start of compressions always goes**, throttle or not. S6 advances
    ///    to S7 on `cpr_state.started`, so holding that reading back leaves the
    ///    rescuer looking at 「双手叠在胸口中央」 while they are already
    ///    compressing. Only the false→true edge bypasses; `compressions_started`
    ///    latches, so without the edge check every subsequent frame would bypass
    ///    too and the throttle would never apply again.
    /// 3. **Otherwise, at most one per interval.**
    public mutating func shouldSubmit(_ quality: CprQuality, nowMs: Int64) -> Bool {
        let startedEdge = quality.compressionsStarted && !lastCompressionsStarted
        lastCompressionsStarted = quality.compressionsStarted

        guard let last = lastSubmittedAtMs else {
            lastSubmittedAtMs = nowMs
            return true
        }

        // `nowMs < last` is a clock that went backwards; treat it as due rather
        // than locking the gate shut until the clock catches up.
        let due = nowMs < last || nowMs - last >= minIntervalMs
        guard due || startedEdge else { return false }

        lastSubmittedAtMs = nowMs
        return true
    }

    public mutating func reset() {
        lastSubmittedAtMs = nil
        lastCompressionsStarted = false
    }
}
