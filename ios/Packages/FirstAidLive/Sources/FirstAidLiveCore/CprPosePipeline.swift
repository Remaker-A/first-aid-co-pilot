import FirstAidVisionMath
import Foundation

/// Why a processed camera frame was prevented from producing CPR feedback.
///
/// These are deliberately technical, non-identifying values: they are safe to
/// surface in an on-device diagnostics panel without retaining an image or a
/// person identifier.
public enum CprPosePipelineRejectionReason: String, Equatable, Sendable {
    case invalidTimestamp
    case staleFrame
    case targetSearching
    case targetTemporarilyLost
    case visionRequestFailed
    case sourceTimedOut
    case insufficientProcessedRate
    case normalizationFailed
    case visionNotReady
}

/// The diagnostic-only form of rescuer selection.
///
/// Unlike `RescuerSelection`, this value carries no `PoseCandidate` and therefore
/// no body geometry. It is safe to retain in a bounded timing diagnostic window.
public enum CprPoseTargetState: String, Equatable, Sendable {
    case searching
    case tracking
    case temporarilyLost

    init(_ selection: RescuerSelection) {
        switch selection {
        case .searching: self = .searching
        case .tracking: self = .tracking
        case .temporarilyLost: self = .temporarilyLost
        }
    }
}

/// A bounded, non-identifying diagnostic summary of the CPR pose pipeline.
///
/// It retains no image, pose, body identity, or transcript. The pipeline sends
/// current-frame facts plus p50/p95 summaries from at most four seconds of 30 Hz
/// data, which is enough to diagnose latency without allowing a long emergency
/// session to grow memory use. Standalone callers may also use the `record...`
/// methods as a small bounded timing accumulator.
public struct CprPosePipelineDiagnostics: Equatable, Sendable {
    /// Four seconds of source data at the target 30 fps.
    public static let maximumRecentMeasurements = 120

    public private(set) var mode: CprCameraMode
    public private(set) var candidateCount: Int
    /// Selection state only; never the selected candidate's joint coordinates.
    public private(set) var selection: CprPoseTargetState
    public private(set) var captureTimeMs: Double?
    public private(set) var processingTimeMs: Double?
    public private(set) var frameAgeMs: Double?
    public private(set) var rejectionReason: CprPosePipelineRejectionReason?
    /// Whether the Vision request that produced this update used a narrowed ROI.
    public private(set) var roiActive: Bool
    /// Camera input cadence, measured at the capture delegate before mailbox
    /// replacement. It can be higher than processed FPS when Vision is busy.
    public private(set) var captureFps: Double?
    /// The actual cadence reaching the pipeline after mailbox replacement.
    public private(set) var processedFps: Double?
    public private(set) var inferenceP50Ms: Double?
    public private(set) var inferenceP95Ms: Double?
    public private(set) var frameAgeP50Ms: Double?
    public private(set) var frameAgeP95Ms: Double?

    private var recentInferenceLatenciesMs: [Double] = []
    private var recentFrameAgesMs: [Double] = []
    private var recentCaptureTimesMs: [Double] = []
    private var recentProcessingTimesMs: [Double] = []

    public init(
        mode: CprCameraMode,
        candidateCount: Int = 0,
        selection: CprPoseTargetState = .searching,
        captureTimeMs: Double? = nil,
        processingTimeMs: Double? = nil,
        frameAgeMs: Double? = nil,
        roiActive: Bool = false,
        captureFps: Double? = nil,
        processedFps: Double? = nil,
        inferenceP50Ms: Double? = nil,
        inferenceP95Ms: Double? = nil,
        frameAgeP50Ms: Double? = nil,
        frameAgeP95Ms: Double? = nil,
        rejectionReason: CprPosePipelineRejectionReason? = nil
    ) {
        self.mode = mode
        self.candidateCount = candidateCount
        self.selection = selection
        self.captureTimeMs = captureTimeMs
        self.processingTimeMs = processingTimeMs
        self.frameAgeMs = frameAgeMs
        self.roiActive = roiActive
        self.captureFps = captureFps
        self.processedFps = processedFps
        self.inferenceP50Ms = inferenceP50Ms
        self.inferenceP95Ms = inferenceP95Ms
        self.frameAgeP50Ms = frameAgeP50Ms
        self.frameAgeP95Ms = frameAgeP95Ms
        self.rejectionReason = rejectionReason
    }

    /// Adds a single Vision-request duration to the bounded rolling window.
    public mutating func recordInferenceLatency(ms: Double) {
        guard ms.isFinite, ms >= 0 else { return }
        CprPoseDiagnosticMath.append(ms, to: &recentInferenceLatenciesMs)
        inferenceP50Ms = CprPoseDiagnosticMath.percentile(recentInferenceLatenciesMs, percent: 0.50)
        inferenceP95Ms = CprPoseDiagnosticMath.percentile(recentInferenceLatenciesMs, percent: 0.95)
    }

    /// Adds one capture-to-processing age. Negative/invalid ages are excluded
    /// from latency percentiles but remain visible as the current `frameAgeMs`.
    public mutating func recordFrameAge(ms: Double) {
        guard ms.isFinite, ms >= 0 else { return }
        CprPoseDiagnosticMath.append(ms, to: &recentFrameAgesMs)
        frameAgeP50Ms = CprPoseDiagnosticMath.percentile(recentFrameAgesMs, percent: 0.50)
        frameAgeP95Ms = CprPoseDiagnosticMath.percentile(recentFrameAgesMs, percent: 0.95)
    }

    /// Records a processed pipeline input timestamp. This is useful when the
    /// platform does not supply the capture-delegate rate separately.
    public mutating func recordCaptureTimestamp(ms: Double) {
        guard ms.isFinite else { return }
        CprPoseDiagnosticMath.appendMonotonic(ms, to: &recentCaptureTimesMs)
        captureFps = CprPoseDiagnosticMath.framesPerSecond(
            recentCaptureTimesMs,
            withinLastMs: 1_000
        )
    }

    /// Records one completed pipeline timestamp for effective processed FPS.
    public mutating func recordProcessingTimestamp(ms: Double) {
        guard ms.isFinite else { return }
        CprPoseDiagnosticMath.appendMonotonic(ms, to: &recentProcessingTimesMs)
        processedFps = CprPoseDiagnosticMath.framesPerSecond(
            recentProcessingTimesMs,
            withinLastMs: 1_000
        )
    }
}

/// The pipeline-owned rolling history is intentionally separate from the value
/// sent across queues. Otherwise every retained per-frame diagnostics value would
/// share these Array buffers and force copy-on-write allocations on the next
/// camera frame.
private struct CprPoseDiagnosticsHistory {
    private var recentInferenceLatenciesMs: [Double] = []
    private var recentFrameAgesMs: [Double] = []
    private var recentCaptureTimesMs: [Double] = []
    private var recentProcessingTimesMs: [Double] = []

    func processedFps(withinLastMs windowMs: Double = 1_000) -> Double? {
        CprPoseDiagnosticMath.framesPerSecond(
            recentProcessingTimesMs,
            withinLastMs: windowMs
        )
    }

    mutating func recordInferenceLatency(ms: Double) {
        guard ms.isFinite, ms >= 0 else { return }
        CprPoseDiagnosticMath.append(ms, to: &recentInferenceLatenciesMs)
    }

    mutating func recordFrameAge(ms: Double) {
        guard ms.isFinite, ms >= 0 else { return }
        CprPoseDiagnosticMath.append(ms, to: &recentFrameAgesMs)
    }

    mutating func recordCaptureTimestamp(ms: Double) {
        guard ms.isFinite else { return }
        CprPoseDiagnosticMath.appendMonotonic(ms, to: &recentCaptureTimesMs)
    }

    mutating func recordProcessingTimestamp(ms: Double) {
        guard ms.isFinite else { return }
        CprPoseDiagnosticMath.appendMonotonic(ms, to: &recentProcessingTimesMs)
    }

    func makeSnapshot(
        mode: CprCameraMode,
        candidateCount: Int,
        selection: RescuerSelection,
        captureTimeMs: Double?,
        processingTimeMs: Double?,
        frameAgeMs: Double?,
        roiActive: Bool,
        captureFps: Double?,
        rejectionReason: CprPosePipelineRejectionReason?
    ) -> CprPosePipelineDiagnostics {
        // A platform capture counter sees every camera sample, including frames
        // replaced in the mailbox; prefer it over the processed-only fallback.
        let effectiveCaptureFps: Double?
        if let captureFps, captureFps.isFinite, captureFps >= 0 {
            effectiveCaptureFps = captureFps
        } else {
            effectiveCaptureFps = CprPoseDiagnosticMath.framesPerSecond(
                recentCaptureTimesMs,
                withinLastMs: 1_000
            )
        }

        return CprPosePipelineDiagnostics(
            mode: mode,
            candidateCount: candidateCount,
            selection: CprPoseTargetState(selection),
            captureTimeMs: captureTimeMs,
            processingTimeMs: processingTimeMs,
            frameAgeMs: frameAgeMs,
            roiActive: roiActive,
            captureFps: effectiveCaptureFps,
            processedFps: processedFps(),
            inferenceP50Ms: CprPoseDiagnosticMath.percentile(recentInferenceLatenciesMs, percent: 0.50),
            inferenceP95Ms: CprPoseDiagnosticMath.percentile(recentInferenceLatenciesMs, percent: 0.95),
            frameAgeP50Ms: CprPoseDiagnosticMath.percentile(recentFrameAgesMs, percent: 0.50),
            frameAgeP95Ms: CprPoseDiagnosticMath.percentile(recentFrameAgesMs, percent: 0.95),
            rejectionReason: rejectionReason
        )
    }
}

private enum CprPoseDiagnosticMath {
    static func append(_ value: Double, to values: inout [Double]) {
        values.append(value)
        let overflow = values.count - CprPosePipelineDiagnostics.maximumRecentMeasurements
        if overflow > 0 {
            values.removeFirst(overflow)
        }
    }

    static func appendMonotonic(_ value: Double, to values: inout [Double]) {
        if let last = values.last, value < last {
            // A source clock reset creates a new observation window instead of
            // yielding a negative FPS or retaining stale timing history.
            values.removeAll(keepingCapacity: true)
        }
        append(value, to: &values)
    }

    static func percentile(_ values: [Double], percent: Double) -> Double? {
        guard !values.isEmpty, percent.isFinite else { return nil }
        let ordered = values.sorted()
        let nearestRank = Int((percent * Double(ordered.count)).rounded(.up)) - 1
        let index = min(max(nearestRank, 0), ordered.count - 1)
        return ordered[index]
    }

    static func framesPerSecond(
        _ timestamps: [Double],
        withinLastMs windowMs: Double? = nil
    ) -> Double? {
        guard let last = timestamps.last else { return nil }
        let firstIndex: Int
        if let windowMs, windowMs.isFinite, windowMs > 0 {
            let minimumTimeMs = last - windowMs
            firstIndex = timestamps.firstIndex { $0 >= minimumTimeMs } ?? timestamps.startIndex
        } else {
            firstIndex = timestamps.startIndex
        }
        let count = timestamps.endIndex - firstIndex
        let first = timestamps[firstIndex]
        guard count >= 2, last > first
        else {
            return nil
        }
        return Double(count - 1) * 1_000 / (last - first)
    }
}

/// The raw, selected pose that a preview may draw over its camera image.
///
/// It deliberately uses image-space coordinates rather than the internally
/// normalized hand-held frame: overlays must align with the preview, while CPR
/// math must be insensitive to camera movement. Only a selector-confirmed target
/// can ever produce this snapshot.
public struct CprPoseOverlaySnapshot: Equatable, Sendable {
    public let frame: PoseFrame

    public init(frame: PoseFrame) {
        self.frame = frame
    }
}

/// A single output of the CPR pose pipeline.
///
/// `shouldPublishDisplay` distinguishes a display update from a retained display
/// state. When it is false, `displayQuality` and `overlay` are nil and callers
/// keep their current UI. When it is true with an unavailable quality or nil
/// overlay, callers must clear technical feedback rather than reusing prior data.
public struct CprPosePipelineUpdate: Equatable, Sendable {
    public let selection: RescuerSelection
    public let shouldPublishDisplay: Bool
    public let displayQuality: CprQuality?
    public let reducerQuality: CprQuality?
    public let overlay: CprPoseOverlaySnapshot?
    public let diagnostics: CprPosePipelineDiagnostics

    public init(
        selection: RescuerSelection,
        shouldPublishDisplay: Bool,
        displayQuality: CprQuality?,
        reducerQuality: CprQuality?,
        overlay: CprPoseOverlaySnapshot?,
        diagnostics: CprPosePipelineDiagnostics
    ) {
        self.selection = selection
        self.shouldPublishDisplay = shouldPublishDisplay
        self.displayQuality = displayQuality
        self.reducerQuality = reducerQuality
        self.overlay = overlay
        self.diagnostics = diagnostics
    }
}

/// Thread-confined CPR pose processing.
///
/// Feed this object from one dedicated camera/Vision queue. It intentionally is
/// not `Sendable`: selector association, wrist frequency, quality cadence, and
/// display cadence are all ordered streams and must observe the same frame order.
public final class CprPosePipeline {
    public struct Configuration: Equatable, Sendable {
        /// A correction for an older image is worse than no correction at all.
        public var maximumFrameAgeMs: Double
        /// SwiftUI needs timely feedback but gains nothing from camera-rate writes.
        public var displayIntervalMs: Double
        /// Below this effective Vision/pipeline cadence, 2 Hz CPR wrist motion is
        /// too vulnerable to aliasing for real-time correction.
        public var minimumProcessedFps: Double
        /// A short rolling window detects thermal/load degradation promptly;
        /// using all 120 diagnostic samples can hide a 30 -> 5 Hz drop for
        /// several seconds.
        public var processedRateWindowMs: Double

        public init(
            maximumFrameAgeMs: Double = 250,
            displayIntervalMs: Double = 200,
            minimumProcessedFps: Double = 12,
            processedRateWindowMs: Double = 500
        ) {
            self.maximumFrameAgeMs = maximumFrameAgeMs
            self.displayIntervalMs = displayIntervalMs
            self.minimumProcessedFps = minimumProcessedFps
            self.processedRateWindowMs = processedRateWindowMs
        }
    }

    public private(set) var mode: CprCameraMode

    private let configuration: Configuration
    private var selector: RescuerTargetSelector
    private let normalizer = RescuerRelativeFrameNormalizer()
    private let handheldStabilityTracker = RescuerRelativePoseStabilityTracker()
    private let tracker = CprMetricsTracker()
    private var qualityGate = CprQualityGate()
    private var lastDisplayAtMs: Double?
    /// Once the UI has cleared a stale display, repeating the same unavailable
    /// state at camera rate has no user-facing effect and must not cross threads.
    private var hasPublishedUnavailableDisplay = false
    /// Thread-confined rolling timing data. Each returned update receives a
    /// snapshot, while this owner keeps the at-most-120-value history.
    private var diagnosticsHistory = CprPoseDiagnosticsHistory()

    public init(mode: CprCameraMode, configuration: Configuration = .init()) {
        self.mode = mode
        self.configuration = configuration
        selector = RescuerTargetSelector(mode: mode)
    }

    /// Processes one already-detected set of human candidates.
    ///
    /// Capture time drives the CPR frequency tracker. Processing time only judges
    /// freshness and user-visible cadence, so expensive Vision work cannot stretch
    /// the inferred compression interval.
    public func process(
        candidates: [PoseCandidate],
        captureTimeMs: Double,
        processingTimeMs: Double,
        inferenceLatencyMs: Double? = nil,
        captureFps: Double? = nil,
        roiWasActive: Bool = false,
        sourceFailure: CprPosePipelineRejectionReason? = nil,
        allowsReducerOutput: Bool = true
    ) -> CprPosePipelineUpdate {
        recordDiagnosticMeasurements(
            captureTimeMs: captureTimeMs,
            processingTimeMs: processingTimeMs,
            inferenceLatencyMs: inferenceLatencyMs
        )

        guard captureTimeMs.isFinite, processingTimeMs.isFinite else {
            selector = RescuerTargetSelector(mode: mode)
            resetMeasurementState()
            hasPublishedUnavailableDisplay = false
            return unavailableUpdate(
                selection: .searching,
                candidateCount: candidates.count,
                captureTimeMs: captureTimeMs.isFinite ? captureTimeMs : nil,
                processingTimeMs: processingTimeMs.isFinite ? processingTimeMs : nil,
                frameAgeMs: nil,
                reason: .invalidTimestamp,
                trackEmptyFrame: false,
                inferenceLatencyMs: inferenceLatencyMs,
                captureFps: captureFps,
                roiWasActive: roiWasActive
            )
        }

        let frameAgeMs = processingTimeMs - captureTimeMs
        guard frameAgeMs >= 0, frameAgeMs <= configuration.maximumFrameAgeMs else {
            let selection = selector.select([], atMs: captureTimeMs)
            resetMeasurementState()
            return unavailableUpdate(
                selection: selection,
                candidateCount: candidates.count,
                captureTimeMs: captureTimeMs,
                processingTimeMs: processingTimeMs,
                frameAgeMs: frameAgeMs,
                reason: .staleFrame,
                trackEmptyFrame: true,
                inferenceLatencyMs: inferenceLatencyMs,
                captureFps: captureFps,
                roiWasActive: roiWasActive
            )
        }

        let selection = selector.select(candidates, atMs: captureTimeMs)
        guard case .tracking(let target) = selection else {
            resetMeasurementState()
            return unavailableUpdate(
                selection: selection,
                candidateCount: candidates.count,
                captureTimeMs: captureTimeMs,
                processingTimeMs: processingTimeMs,
                frameAgeMs: frameAgeMs,
                reason: sourceFailure
                    ?? (selection == .temporarilyLost ? .targetTemporarilyLost : .targetSearching),
                trackEmptyFrame: true,
                inferenceLatencyMs: inferenceLatencyMs,
                captureFps: captureFps,
                roiWasActive: roiWasActive
            )
        }

        if let processedFps = diagnosticsHistory.processedFps(
            withinLastMs: configuration.processedRateWindowMs
        ),
           processedFps < configuration.minimumProcessedFps
        {
            // Continue target selection and ROI tracking at a low rate, but reset
            // every measurement window. When throughput recovers, CPR frequency
            // starts from fresh adequately sampled observations.
            resetMeasurementState()
            return unavailableUpdate(
                selection: selection,
                candidateCount: candidates.count,
                captureTimeMs: captureTimeMs,
                processingTimeMs: processingTimeMs,
                frameAgeMs: frameAgeMs,
                reason: .insufficientProcessedRate,
                trackEmptyFrame: false,
                inferenceLatencyMs: inferenceLatencyMs,
                captureFps: captureFps,
                roiWasActive: roiWasActive
            )
        }

        let measurementFrame: PoseFrame?
        let handheldStability: RescuerRelativePoseStability?
        switch mode {
        case .fixedStand:
            measurementFrame = target.frame
            handheldStability = nil
        case .bystanderHandheld:
            measurementFrame = normalizer.normalize(target.frame)
            handheldStability = measurementFrame.map {
                handheldStabilityTracker.track(frame: $0, atMs: captureTimeMs)
            }
        }

        guard let measurementFrame,
              var quality = tracker.track(frame: measurementFrame, atMs: captureTimeMs)
        else {
            resetMeasurementState()
            return unavailableUpdate(
                selection: selection,
                candidateCount: candidates.count,
                captureTimeMs: captureTimeMs,
                processingTimeMs: processingTimeMs,
                frameAgeMs: frameAgeMs,
                reason: .normalizationFailed,
                trackEmptyFrame: true,
                inferenceLatencyMs: inferenceLatencyMs,
                captureFps: captureFps,
                roiWasActive: roiWasActive
            )
        }

        if let handheldStability {
            quality.frameStability = min(quality.frameStability, handheldStability.score)
            quality.observedWindowMs = min(
                quality.observedWindowMs,
                Int(handheldStability.observedWindowMs.rounded())
            )
            quality.visionReady = quality.visionReady && handheldStability.isReliable
        }

        guard quality.visionReady else {
            // Do not reset here. An initially selected rescuer needs to accumulate
            // a readiness window; clearing on every warm-up frame would make
            // `visionReady` permanently unattainable.
            lastDisplayAtMs = nil
            let publishUnavailable = !hasPublishedUnavailableDisplay
            hasPublishedUnavailableDisplay = true
            return CprPosePipelineUpdate(
                selection: selection,
                shouldPublishDisplay: publishUnavailable,
                displayQuality: publishUnavailable ? quality : nil,
                reducerQuality: nil,
                overlay: nil,
                diagnostics: diagnostics(
                    candidateCount: candidates.count,
                    selection: selection,
                    captureTimeMs: captureTimeMs,
                    processingTimeMs: processingTimeMs,
                    frameAgeMs: frameAgeMs,
                    inferenceLatencyMs: inferenceLatencyMs,
                    captureFps: captureFps,
                    roiWasActive: roiWasActive,
                    rejectionReason: .visionNotReady
                )
            )
        }

        let publishDisplay = isDisplayDue(atMs: processingTimeMs)
        hasPublishedUnavailableDisplay = false
        if publishDisplay {
            lastDisplayAtMs = processingTimeMs
        }

        let reducerQuality: CprQuality?
        if allowsReducerOutput,
           let gateTime = Self.gateTimestamp(processingTimeMs),
           qualityGate.shouldSubmit(quality, nowMs: gateTime)
        {
            reducerQuality = quality
        } else {
            reducerQuality = nil
        }

        return CprPosePipelineUpdate(
            selection: selection,
            shouldPublishDisplay: publishDisplay,
            displayQuality: publishDisplay ? quality : nil,
            reducerQuality: reducerQuality,
            overlay: publishDisplay ? CprPoseOverlaySnapshot(frame: target.frame) : nil,
            diagnostics: diagnostics(
                candidateCount: candidates.count,
                selection: selection,
                captureTimeMs: captureTimeMs,
                processingTimeMs: processingTimeMs,
                frameAgeMs: frameAgeMs,
                inferenceLatencyMs: inferenceLatencyMs,
                captureFps: captureFps,
                roiWasActive: roiWasActive,
                rejectionReason: nil
            )
        )
    }

    /// Clears selection and every measurement/cadence window before a new camera
    /// mode starts. A fixed-camera rate must never carry into hand-held mode, or
    /// vice versa.
    public func reset(mode: CprCameraMode) {
        self.mode = mode
        selector = RescuerTargetSelector(mode: mode)
        resetMeasurementState()
        hasPublishedUnavailableDisplay = false
        diagnosticsHistory = CprPoseDiagnosticsHistory()
    }

    private func unavailableUpdate(
        selection: RescuerSelection,
        candidateCount: Int,
        captureTimeMs: Double?,
        processingTimeMs: Double?,
        frameAgeMs: Double?,
        reason: CprPosePipelineRejectionReason,
        trackEmptyFrame: Bool,
        inferenceLatencyMs: Double?,
        captureFps: Double?,
        roiWasActive: Bool
    ) -> CprPosePipelineUpdate {
        let unavailableQuality: CprQuality?
        if trackEmptyFrame, let captureTimeMs {
            unavailableQuality = tracker.track(
                frame: PoseFrame(landmarks: [:]),
                atMs: captureTimeMs
            )
        } else {
            unavailableQuality = nil
        }

        let publishUnavailable = !hasPublishedUnavailableDisplay
        hasPublishedUnavailableDisplay = true

        return CprPosePipelineUpdate(
            selection: selection,
            shouldPublishDisplay: publishUnavailable,
            displayQuality: publishUnavailable ? unavailableQuality : nil,
            reducerQuality: nil,
            overlay: nil,
            diagnostics: diagnostics(
                candidateCount: candidateCount,
                selection: selection,
                captureTimeMs: captureTimeMs,
                processingTimeMs: processingTimeMs,
                frameAgeMs: frameAgeMs,
                inferenceLatencyMs: inferenceLatencyMs,
                captureFps: captureFps,
                roiWasActive: roiWasActive,
                rejectionReason: reason
            )
        )
    }

    private func resetMeasurementState() {
        tracker.reset()
        handheldStabilityTracker.reset()
        qualityGate.reset()
        lastDisplayAtMs = nil
    }

    private func isDisplayDue(atMs nowMs: Double) -> Bool {
        guard let lastDisplayAtMs else { return true }
        return nowMs < lastDisplayAtMs || nowMs - lastDisplayAtMs >= configuration.displayIntervalMs
    }

    private func diagnostics(
        candidateCount: Int,
        selection: RescuerSelection,
        captureTimeMs: Double?,
        processingTimeMs: Double?,
        frameAgeMs: Double?,
        inferenceLatencyMs: Double?,
        captureFps: Double?,
        roiWasActive: Bool,
        rejectionReason: CprPosePipelineRejectionReason?
    ) -> CprPosePipelineDiagnostics {
        return diagnosticsHistory.makeSnapshot(
            mode: mode,
            candidateCount: candidateCount,
            selection: selection,
            captureTimeMs: captureTimeMs,
            processingTimeMs: processingTimeMs,
            frameAgeMs: frameAgeMs,
            roiActive: roiWasActive,
            captureFps: captureFps,
            rejectionReason: rejectionReason
        )
    }

    /// Records every timing exactly once per source frame, independent of which
    /// safety guard returns the update. Keeping this ahead of selection also lets
    /// the processed-rate guard use the current frame rather than lagging by one.
    private func recordDiagnosticMeasurements(
        captureTimeMs: Double,
        processingTimeMs: Double,
        inferenceLatencyMs: Double?
    ) {
        if let inferenceLatencyMs {
            diagnosticsHistory.recordInferenceLatency(ms: inferenceLatencyMs)
        }
        if captureTimeMs.isFinite {
            diagnosticsHistory.recordCaptureTimestamp(ms: captureTimeMs)
        }
        if processingTimeMs.isFinite {
            diagnosticsHistory.recordProcessingTimestamp(ms: processingTimeMs)
        }
        if captureTimeMs.isFinite, processingTimeMs.isFinite {
            diagnosticsHistory.recordFrameAge(ms: processingTimeMs - captureTimeMs)
        }
    }

    private static func gateTimestamp(_ milliseconds: Double) -> Int64? {
        guard milliseconds >= Double(Int64.min), milliseconds <= Double(Int64.max) else { return nil }
        return Int64(milliseconds.rounded(.towardZero))
    }
}
