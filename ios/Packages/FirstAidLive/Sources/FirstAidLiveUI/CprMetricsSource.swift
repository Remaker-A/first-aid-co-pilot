#if os(iOS)
import FirstAidLiveCore
import FirstAidVisionMath
import Foundation

/// Publishes compression metrics to the coach screen.
///
/// A separate `ObservableObject` rather than another `@Published` on
/// `LiveSessionViewModel`, following the precedent `MetronomeBeatSource` already
/// set: the metric cells update five times a second, and hanging them off the
/// view model would re-evaluate the whole screen -- camera layer included -- at
/// that rate.
///
/// This closes the gap that made the readout impossible: `CprMetricsTracker`
/// computes a full eighteen-key `CprQuality` on every camera frame, but the only
/// consumer was the reducer, so rate, hand position and arm posture were
/// discarded before any view could see them.
@MainActor
public final class CprMetricsSource: ObservableObject {

    /// Five times a second.
    ///
    /// Faster than `CprQualityGate`'s 2 Hz because that gate throttles what the
    /// *reducer* sees, and a hand-position correction has to land while the hands
    /// are still in the wrong place. Slower than the camera's 30 Hz because
    /// SwiftUI gains nothing from the other twenty-five frames and the battery
    /// loses.
    public static let publishIntervalMs: Int64 = 200

    @Published public private(set) var metrics: CprLiveMetrics?

    /// **Optional, not `Int64.min`.** A sentinel of `.min` looks like it works
    /// and then traps on the very first frame: `nowMs - Int64.min` overflows.
    /// `CprQualityGate` uses `Int64?` with a `guard let` for exactly this reason.
    private var lastPublishedAtMs: Int64?

    public init() {}

    /// Records a reading, subject to the publish interval.
    public func publish(_ quality: CprQuality, nowMs: Int64) {
        guard let last = lastPublishedAtMs else {
            // The first reading always goes: it is what tells the screen the
            // camera is producing anything at all.
            lastPublishedAtMs = nowMs
            metrics = CprLiveMetrics(quality)
            return
        }

        // `nowMs < last` is a clock that went backwards. Treat it as due rather
        // than latching the gate shut until wall time catches up.
        guard nowMs < last || nowMs - last >= Self.publishIntervalMs else { return }
        lastPublishedAtMs = nowMs
        metrics = CprLiveMetrics(quality)
    }

    /// Publishes a value whose display cadence was already decided by the
    /// off-main-actor pose pipeline.
    public func publishPipelineResult(_ quality: CprQuality) {
        metrics = CprLiveMetrics(quality)
        lastPublishedAtMs = nil
    }

    /// Drops the last reading.
    ///
    /// Called when the camera stops. Leaving the final frame on screen would
    /// have the coach correcting hand position against a measurement of a scene
    /// it can no longer see -- and the rescuer has no way to tell a live reading
    /// from a frozen one.
    public func clear() {
        metrics = nil
        lastPublishedAtMs = nil
    }
}
#endif
