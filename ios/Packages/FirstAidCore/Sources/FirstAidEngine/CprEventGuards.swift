import FirstAidDomain

/// Gates that decide whether a CPR-quality observation may influence the rules.
///
/// Port of `src/engine/cprEventGuards.js`. Small, but it is the barrier that keeps
/// unreliable vision out of the medical flow: a pose estimate taken from a
/// hand-held phone or a partially-visible patient must be recorded for the session
/// log without being allowed to advance stages or trigger corrections.
public enum CprEventGuards {

    /// Whether a CPR-quality payload is trustworthy enough to act on.
    ///
    /// Non-vision sources (device sensors, the demo script) are trusted outright --
    /// only the vision pipeline has a "looks plausible but is not reliable" failure
    /// mode, so only it is gated.
    public static func isActionableCprQuality(_ event: PerceptionEvent?) -> Bool {
        guard let event, event.cprQuality?.objectValue != nil else { return false }
        guard isVisionCprEvent(event) else { return true }
        return !isExplicitRecordingOnly(event)
    }

    /// Whether vision has explicitly declared itself unreliable for this frame.
    ///
    /// Four independent ways to say so, because the signal can originate in the
    /// camera layer (`camera_mount`), the pose readiness gate (`vision_ready`, which
    /// may appear on either the event metadata or inside the quality payload), or the
    /// session's perception mode. Any one of them demotes the event to
    /// recording-only.
    ///
    /// Note these are all explicit-negative checks: a *missing* `vision_ready` does
    /// not demote the event. That asymmetry is deliberate and matches the Node core --
    /// silence from the readiness gate is not treated as a failure report.
    public static func isExplicitRecordingOnly(_ event: PerceptionEvent?) -> Bool {
        guard let event else { return false }
        let quality = event.cprQuality

        if event.metadata["perception_mode"]?.stringValue == "recording_only" { return true }
        if event.metadata["vision_ready"]?.boolValue == false { return true }
        if quality?["vision_ready"]?.boolValue == false { return true }
        if event.metadata["camera_mount"]?.stringValue == "unusable" { return true }
        return false
    }

    static func isVisionCprEvent(_ event: PerceptionEvent) -> Bool {
        event.source == .visionCpr || event.eventType == .cprQualityUpdate
    }
}
