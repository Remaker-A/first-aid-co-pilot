#if os(iOS)
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import FirstAidLiveCore
import FirstAidVisionMath
import Foundation
// `CGImagePropertyOrientation` lives here, not in Vision.
import ImageIO
import Vision

/// The camera states the session layer needs to handle.
///
/// Kept outside `CprPoseCamera` so the view model can depend on the small camera
/// boundary and its tests can use a deterministic fake rather than a real device.
public enum CprCameraAvailability: Equatable, Sendable {
    case ready
    case denied(String)
    case unavailable(String)
}

/// The deliberately narrow boundary between the main-actor session UI and camera
/// capture/Vision work.
///
/// Implementations must deliver `onPipelineUpdate` only after pose detection,
/// rescuer selection, CPR measurement and cadence decisions have completed off
/// the main actor. This prevents a 30 fps Vision request from blocking coaching
/// controls or rendering.
@MainActor
public protocol CprPoseCameraControlling: AnyObject {
    var session: AVCaptureSession { get }
    var onPipelineUpdate: ((CprPosePipelineUpdate) -> Void)? { get set }
    var onSpatialUpdate: ((SpatialGuidanceUpdate) -> Void)? { get set }
    var onDiagnostic: ((String) -> Void)? { get set }

    func authorize() async -> CprCameraAvailability
    @discardableResult
    func start(configuration: CprCameraConfiguration) -> Bool
    func setReducerOutputEnabled(_ enabled: Bool)
    func stop()
}

/// Runs the camera and provides selected, safe CPR pose pipeline updates.
///
/// The capture delegate does no Vision work. It only replaces one buffered image
/// while a single Vision worker is running. The worker detects *all* visible
/// bodies, asks the stable rescuer selector to choose one, normalizes hand-held
/// geometry when requested, and emits at most the already-gated display/reducer
/// updates to the main actor.
@MainActor
public final class CprPoseCamera: NSObject, CprPoseCameraControlling {

    /// Compatibility spelling for clients that used the original nested type.
    public typealias Availability = CprCameraAvailability

    /// An update has already passed the pure pipeline's freshness and cadence
    /// checks. It is delivered on the main actor solely for UI/session ownership.
    public var onPipelineUpdate: ((CprPosePipelineUpdate) -> Void)?
    public var onSpatialUpdate: ((SpatialGuidanceUpdate) -> Void)?
    public var onDiagnostic: ((String) -> Void)?

    /// Exposed so a preview layer can attach. Do not reconfigure it elsewhere.
    public let session = AVCaptureSession()

    private let output = AVCaptureVideoDataOutput()
    private let depthOutput = AVCaptureDepthDataOutput()
    /// Keeps the AVFoundation delegate itself very short; it must never wait for
    /// Vision or CPR math.
    private let sampleQueue = DispatchQueue(label: "com.firstaidcopilot.pose.samples")
    /// `startRunning()` blocks for a noticeable fraction of a second; doing it on
    /// the main thread stutters the instruction card at exactly the moment the
    /// rescuer is reading it.
    private let sessionQueue = DispatchQueue(label: "com.firstaidcopilot.pose.session")
    private var processor: PoseProcessor?
    private var isConfigured = false

    public override init() {
        super.init()
    }

    public func authorize() async -> CprCameraAvailability {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return .ready
        case .denied, .restricted:
            return .denied("摄像头权限被拒绝，请在设置中开启")
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            return granted ? .ready : .denied("摄像头权限被拒绝")
        @unknown default:
            return .unavailable("摄像头权限状态未知")
        }
    }

    @discardableResult
    public func start(configuration: CprCameraConfiguration) -> Bool {
        do {
            try configureIfNeeded()
        } catch {
            onDiagnostic?("❌ 摄像头启动失败: \(error.localizedDescription)")
            return false
        }

        // Reset happens before capture can offer a new buffer, and a generation
        // check inside PoseProcessor prevents a callback from a previous mode
        // from escaping after a quick stop/start.
        let mode: CprCameraMode = switch configuration.normalized.captureMode {
        case .fixedStand: .fixedStand
        case .bystanderHandheld: .bystanderHandheld
        }
        processor?.start(mode: mode, spatialRequested: configuration.normalized.isSpatialRequested)

        let session = self.session
        sessionQueue.async {
            guard !session.isRunning else { return }
            session.startRunning()
        }
        return true
    }

    public func stop() {
        // Clear the pending image before stopping the session. `stopRunning()` is
        // asynchronous and may leave an in-flight capture callback behind.
        processor?.stop()

        let session = self.session
        sessionQueue.async {
            guard session.isRunning else { return }
            session.stopRunning()
        }
    }

    // MARK: - Configuration

    private func configureIfNeeded() throws {
        guard !isConfigured else { return }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // 720p rather than the highest available: the pose model downsamples
        // anyway, and every extra pixel is heat and battery during a
        // multi-minute resuscitation.
        session.sessionPreset = .hd1280x720

        // Back camera. A rescuer is leaning over the patient with the phone on
        // the ground or propped up; the front camera would be pointed at them.
        let lidarDevice = AVCaptureDevice.default(
            .builtInLiDARDepthCamera, for: .video, position: .back
        )
        guard
            let device = lidarDevice ?? AVCaptureDevice.default(
                .builtInWideAngleCamera, for: .video, position: .back
            ),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input)
        else {
            throw NSError(
                domain: "FirstAidLive.Camera", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "找不到可用的后置摄像头"]
            )
        }
        session.addInput(input)

        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        // This is the first line of stale-frame defense. The mailbox below is the
        // second: it keeps just the newest image while Vision is busy.
        output.alwaysDiscardsLateVideoFrames = true

        let depthMailbox = LatestDepthMailbox()
        var depthConfigured = false
        if lidarDevice != nil {
            if let bestDepthFormat = device.activeFormat.supportedDepthDataFormats.max(by: {
                let lhs = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                let rhs = CMVideoFormatDescriptionGetDimensions($1.formatDescription)
                return Int(lhs.width) * Int(lhs.height) < Int(rhs.width) * Int(rhs.height)
            }) {
                do {
                    try device.lockForConfiguration()
                    device.activeDepthDataFormat = bestDepthFormat
                    device.unlockForConfiguration()
                } catch {
                    onDiagnostic?("⚠️ LiDAR 深度格式配置失败: \(error.localizedDescription)")
                }
            }
            if session.canAddOutput(depthOutput) {
                depthOutput.alwaysDiscardsLateDepthData = true
                depthOutput.isFilteringEnabled = true
                session.addOutput(depthOutput)
                depthOutput.setDelegate(depthMailbox, callbackQueue: sampleQueue)
                depthConfigured = device.activeDepthDataFormat != nil
            }
        }

        let processor = PoseProcessor(
            // Back camera in portrait: the buffer arrives rotated a quarter turn,
            // and `.right` is what tells Vision to read it upright. Get this wrong
            // and the torso axis lands sideways, which makes hand-position math
            // decline to measure rather than complain.
            orientation: .right,
            // Back camera is not mirrored, so left/right in the image already
            // match the patient's own.
            mirrored: false,
            hasLidar: lidarDevice != nil,
            depthConfigured: depthConfigured,
            depthMailbox: depthMailbox
        ) { [weak self] update, generation in
            Task { @MainActor [weak self] in
                guard let self,
                      self.processor?.isGenerationActive(generation) == true
                else { return }
                self.onPipelineUpdate?(update)
            }
        } onSpatialUpdate: { [weak self] update, generation in
            Task { @MainActor [weak self] in
                guard let self,
                      self.processor?.isGenerationActive(generation) == true
                else { return }
                self.onSpatialUpdate?(update)
            }
        }
        self.processor = processor
        output.setSampleBufferDelegate(processor, queue: sampleQueue)

        guard session.canAddOutput(output) else {
            throw NSError(
                domain: "FirstAidLive.Camera", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "无法添加视频输出"]
            )
        }
        session.addOutput(output)

        isConfigured = true
    }

    public func setReducerOutputEnabled(_ enabled: Bool) {
        processor?.setReducerOutputEnabled(enabled)
    }
}

// MARK: - Per-frame pose detection

/// Owns Vision, target selection, coordinate normalization and CPR measurement.
///
/// This object is intentionally not actor-isolated. AVFoundation invokes its
/// delegate on `sampleQueue`; it immediately swaps one image into a mailbox and
/// lets the serial `visionQueue` do the expensive work. `CprPosePipeline` is
/// thread-confined to that queue, which preserves the ordering its rate tracker
/// and selector require.
private final class PoseProcessor: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    /// Vision's joint names, translated once. Both Vision and BlazePose name
    /// sides from the subject's perspective, so this is a rename and not a swap.
    private static let jointMap: [VNHumanBodyPoseObservation.JointName: VisionPoseMapper.Joint] = [
        .leftShoulder: .leftShoulder,
        .rightShoulder: .rightShoulder,
        .leftElbow: .leftElbow,
        .rightElbow: .rightElbow,
        .leftWrist: .leftWrist,
        .rightWrist: .rightWrist,
        .leftHip: .leftHip,
        .rightHip: .rightHip,
    ]

    private static let fullImageRegion = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let regionPaddingFraction = 0.25
    private static let trackingMissesBeforeFullFrame = 2
    private static let sourceTimeoutMs = 250.0
    private static let diagnosticDeliveryIntervalMs = 200.0

    private struct CaptureState {
        let generation: UInt64
        let mode: CprCameraMode
        let spatialRequested: Bool
    }

    private let orientation: CGImagePropertyOrientation
    private let mirrored: Bool
    private let hasLidar: Bool
    private let depthConfigured: Bool
    private let depthMailbox: LatestDepthMailbox
    private let onUpdate: (CprPosePipelineUpdate, UInt64) -> Void
    private let onSpatialUpdate: (SpatialGuidanceUpdate, UInt64) -> Void
    private let visionQueue = DispatchQueue(label: "com.firstaidcopilot.pose.vision")
    private let mailbox = LatestFrameMailbox()
    /// Records every accepted capture callback, including frames that the latest
    /// frame mailbox subsequently replaces. This makes `captureFps` distinct from
    /// the pipeline's effective processed FPS.
    private let captureRateCounter = RecentFrameRateCounter()
    private let stateLock = NSLock()
    private var captureState: CaptureState?
    private var nextGeneration: UInt64 = 0
    private var lastSourceFrameArrivalHostTimeMs: Double?
    private var lastSourceFrameCaptureTimeMs: Double?
    private var timeoutPublishedGeneration: UInt64?
    private var reducerOutputEnabled = false
    private var sourceWatchdog: DispatchSourceTimer?

    // All fields below are accessed only from `visionQueue`.
    private let request = VNDetectHumanBodyPoseRequest()
    private let sequenceHandler = VNSequenceRequestHandler()
    private let spatialRequest = VNDetectHumanBodyPose3DRequest()
    private let spatialGate = SpatialGuidanceGate()
    private var pipeline = CprPosePipeline(mode: .fixedStand)
    private var configuredGeneration: UInt64?
    private var trackingRegionIsActive = false
    private var consecutiveTrackingMisses = 0
    private var lastDiagnosticDeliveryAtMs: Double?
    private var lastDeliveredDiagnosticState: DiagnosticState?
    private var lastSpatialInferenceAtMs: Double?
    private var lastSpatialStatus: SpatialGuidanceStatus?

    private static let spatialInferenceIntervalMs = 200.0

    private struct DiagnosticState: Equatable {
        let mode: CprCameraMode
        let target: CprPoseTargetState
        let rejection: CprPosePipelineRejectionReason?
        let roiActive: Bool

        init(_ diagnostics: CprPosePipelineDiagnostics) {
            mode = diagnostics.mode
            target = diagnostics.selection
            rejection = diagnostics.rejectionReason
            roiActive = diagnostics.roiActive
        }
    }

    init(
        orientation: CGImagePropertyOrientation,
        mirrored: Bool,
        hasLidar: Bool,
        depthConfigured: Bool,
        depthMailbox: LatestDepthMailbox,
        onUpdate: @escaping (CprPosePipelineUpdate, UInt64) -> Void,
        onSpatialUpdate: @escaping (SpatialGuidanceUpdate, UInt64) -> Void
    ) {
        self.orientation = orientation
        self.mirrored = mirrored
        self.hasLidar = hasLidar
        self.depthConfigured = depthConfigured
        self.depthMailbox = depthMailbox
        self.onUpdate = onUpdate
        self.onSpatialUpdate = onSpatialUpdate
        super.init()
    }

    deinit {
        sourceWatchdog?.setEventHandler {}
        sourceWatchdog?.cancel()
    }

    /// Opens a new ordered stream. The new generation means an already-running
    /// Vision operation may finish, but can never update the UI after this start.
    func start(mode: CprCameraMode, spatialRequested: Bool) {
        let startedAtHostTimeMs = Self.hostTimeMilliseconds()
        let state = withStateLock { () -> CaptureState in
            nextGeneration &+= 1
            let state = CaptureState(
                generation: nextGeneration,
                mode: mode,
                spatialRequested: spatialRequested
            )
            captureState = state
            lastSourceFrameArrivalHostTimeMs = startedAtHostTimeMs
            lastSourceFrameCaptureTimeMs = nil
            timeoutPublishedGeneration = nil
            reducerOutputEnabled = false
            return state
        }
        ensureSourceWatchdog()
        mailbox.discardPendingFrame()
        captureRateCounter.reset()

        // Queue the reset early, before `AVCaptureSession.startRunning()` begins
        // delivering frames. `drainMailbox()` repeats the generation guard in
        // case a start/stop races this block.
        visionQueue.async { [weak self] in
            self?.configurePipeline(for: state)
        }
    }

    /// Stops accepting source frames and drops the only buffer that has not begun
    /// Vision. The in-flight buffer is released by the worker and fails its
    /// generation check before it can call `onUpdate`.
    func stop() {
        let stoppedMode = withStateLock { () -> CprCameraMode in
            let mode = captureState?.mode ?? .fixedStand
            captureState = nil
            nextGeneration &+= 1
            lastSourceFrameArrivalHostTimeMs = nil
            lastSourceFrameCaptureTimeMs = nil
            timeoutPublishedGeneration = nil
            reducerOutputEnabled = false
            return mode
        }
        mailbox.discardPendingFrame()

        // The reset is ordered behind any in-flight Vision request. It releases
        // the selector's retained PoseCandidate geometry and every metric/motion
        // window even when the camera stays closed forever.
        visionQueue.async { [weak self] in
            guard let self else { return }
            self.pipeline.reset(mode: stoppedMode)
            self.configuredGeneration = nil
            self.request.regionOfInterest = Self.fullImageRegion
            self.trackingRegionIsActive = false
            self.consecutiveTrackingMisses = 0
            self.lastDiagnosticDeliveryAtMs = nil
            self.lastDeliveredDiagnosticState = nil
            self.lastSpatialInferenceAtMs = nil
            self.lastSpatialStatus = nil
            self.spatialGate.reset()
            self.depthMailbox.clear()
        }
    }

    func setReducerOutputEnabled(_ enabled: Bool) {
        withStateLock {
            reducerOutputEnabled = captureState == nil ? false : enabled
        }
    }

    /// Rechecks the generation at the final main-actor delivery boundary. The
    /// background worker's earlier check cannot cover time spent queued behind
    /// UI work during a rapid stop/start.
    func isGenerationActive(_ generation: UInt64) -> Bool {
        currentCaptureState()?.generation == generation
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let state = currentCaptureState(),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let captureTimeMs = Self.milliseconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        else {
            return
        }

        let frameArrivedAtHostTimeMs = Self.hostTimeMilliseconds()
        let frameStillBelongsToActiveStream = withStateLock { () -> Bool in
            guard captureState?.generation == state.generation else { return false }
            lastSourceFrameArrivalHostTimeMs = frameArrivedAtHostTimeMs
            lastSourceFrameCaptureTimeMs = captureTimeMs
            timeoutPublishedGeneration = nil
            return true
        }
        guard frameStillBelongsToActiveStream else { return }

        captureRateCounter.record(captureTimeMs)

        let frame = LatestFrameMailbox.Frame(
            pixelBuffer: pixelBuffer,
            captureTimeMs: captureTimeMs,
            generation: state.generation
        )
        if mailbox.offer(frame) {
            visionQueue.async { [weak self] in
                self?.drainMailbox()
            }
        }
    }

    private func drainMailbox() {
        while let frame = mailbox.takeNextFrame() {
            guard let state = currentCaptureState(), state.generation == frame.generation else {
                continue
            }
            configurePipeline(for: state)
            process(frame, state: state)
        }
    }

    private func configurePipeline(for state: CaptureState) {
        guard configuredGeneration != state.generation else { return }
        pipeline.reset(mode: state.mode)
        configuredGeneration = state.generation
        request.regionOfInterest = Self.fullImageRegion
        trackingRegionIsActive = false
        consecutiveTrackingMisses = 0
        lastDiagnosticDeliveryAtMs = nil
        lastDeliveredDiagnosticState = nil
        lastSpatialInferenceAtMs = nil
        lastSpatialStatus = nil
        spatialGate.reset()
        if state.spatialRequested {
            let status: SpatialGuidanceStatus = hasLidar
                ? (depthConfigured ? .checkingHardware : .unavailable(.depthConfigurationFailed))
                : .unavailable(.lidarNotSupported)
            publishSpatial(status, depthAgeMs: nil, measured: false, timestampMs: 0, state: state)
        }
    }

    private func process(_ frame: LatestFrameMailbox.Frame, state: CaptureState) {
        let roiWasActive = trackingRegionIsActive
        // Vision normalizes recognized joints inside this rectangle. Preserve the
        // exact ROI used for this request so mapping can restore full-image
        // coordinates even if the next frame changes the request ROI.
        let requestRegion = request.regionOfInterest
        let inferenceStartedAtMs = Self.hostTimeMilliseconds()
        let observations: [VNHumanBodyPoseObservation]
        let sourceFailure: CprPosePipelineRejectionReason?
        do {
            try sequenceHandler.perform([request], on: frame.pixelBuffer, orientation: orientation)
            observations = request.results ?? []
            sourceFailure = nil
        } catch {
            // Never reuse `request.results` after a failed perform: Vision may
            // still expose the previous request's observations. An explicit empty
            // frame clears live-looking UI while the next camera frame retries.
            observations = []
            sourceFailure = .visionRequestFailed
        }
        let inferenceFinishedAtMs = Self.hostTimeMilliseconds()

        // `results` is intentionally the complete collection. Using `.first`
        // silently flips between a rescuer, patient and bystander as Vision's
        // order changes, which is exactly the multi-person regression we are
        // removing.
        let dimensions = Self.dimensions(of: frame.pixelBuffer, orientation: orientation)
        let candidates = observations.compactMap { observation in
            Self.candidate(
                from: observation,
                dimensions: dimensions,
                mirrored: mirrored,
                regionOfInterest: requestRegion
            )
        }
        let processingTimeMs = Self.hostTimeMilliseconds()
        let update = pipeline.process(
            candidates: candidates,
            captureTimeMs: frame.captureTimeMs,
            processingTimeMs: processingTimeMs,
            inferenceLatencyMs: inferenceFinishedAtMs - inferenceStartedAtMs,
            captureFps: captureRateCounter.framesPerSecond,
            roiWasActive: roiWasActive,
            sourceFailure: sourceFailure,
            allowsReducerOutput: reducerOutputIsEnabled(for: state.generation)
        )

        updateRegionOfInterest(for: update.selection, mode: state.mode)
        processSpatialIfNeeded(
            frame: frame,
            selection: update.selection,
            processingTimeMs: processingTimeMs,
            state: state
        )

        // `stop()` or a new mode may have happened while Vision was running.
        // Checking again is required because pipeline output itself is a valid
        // value but no longer belongs to the active session.
        deliver(update, generation: state.generation, atMs: processingTimeMs)
    }

    private func processSpatialIfNeeded(
        frame: LatestFrameMailbox.Frame,
        selection: RescuerSelection,
        processingTimeMs: Double,
        state: CaptureState
    ) {
        guard state.spatialRequested else { return }
        guard hasLidar else {
            publishSpatial(
                .unavailable(.lidarNotSupported), depthAgeMs: nil, measured: false,
                timestampMs: frame.captureTimeMs, state: state
            )
            return
        }

        if let lastSpatialInferenceAtMs,
           processingTimeMs >= lastSpatialInferenceAtMs,
           processingTimeMs - lastSpatialInferenceAtMs < Self.spatialInferenceIntervalMs {
            return
        }
        lastSpatialInferenceAtMs = processingTimeMs

        let lockedCandidate: PoseCandidate?
        if case .tracking(let candidate) = selection { lockedCandidate = candidate }
        else { lockedCandidate = nil }

        let depth = depthMailbox.latest()
        let depthAgeMs = depth.map { abs(frame.captureTimeMs - $0.timestampMs) }
        let observations: [VNHumanBodyPose3DObservation]
        do {
            let handler: VNImageRequestHandler
            if let depthData = depth?.data {
                handler = VNImageRequestHandler(
                    cvPixelBuffer: frame.pixelBuffer,
                    depthData: depthData,
                    orientation: orientation,
                    options: [:]
                )
            } else {
                handler = VNImageRequestHandler(
                    cvPixelBuffer: frame.pixelBuffer,
                    orientation: orientation,
                    options: [:]
                )
            }
            try handler.perform([spatialRequest])
            observations = spatialRequest.results ?? []
        } catch {
            observations = []
        }

        let lockedPoints = lockedCandidate.map(Self.spatialPoints(from:)) ?? [:]
        let matchingObservation = observations.first { observation in
            SpatialIdentityMatcher.matches(
                lockedTopLeft: lockedPoints,
                projectedBottomLeft: Self.spatialPoints(from: observation)
            )
        }
        let measured = matchingObservation?.heightEstimation == .measured
        let evidence = SpatialEvidence(
            hasLidar: hasLidar,
            depthConfigured: depthConfigured,
            hasVision3D: !observations.isEmpty,
            targetLocked: lockedCandidate != nil,
            identityMatched: matchingObservation != nil,
            // Vision marks height as measured only when LiDAR actually
            // contributed; this is stricter than merely receiving a depth map.
            depthCoverageSufficient: measured,
            deviceStable: state.mode == .fixedStand,
            depthAgeMs: depthAgeMs,
            timestampMs: frame.captureTimeMs
        )
        publishSpatial(
            spatialGate.evaluate(evidence), depthAgeMs: depthAgeMs,
            measured: measured, timestampMs: frame.captureTimeMs, state: state
        )
    }

    private func publishSpatial(
        _ status: SpatialGuidanceStatus,
        depthAgeMs: Double?,
        measured: Bool,
        timestampMs: Double,
        state: CaptureState
    ) {
        guard state.spatialRequested, isGenerationActive(state.generation) else { return }
        // Active/calibrating depth age changes on every sample, but the visible
        // branch only needs state transitions. Avoid driving SwiftUI at 5 Hz.
        guard status != lastSpatialStatus else { return }
        lastSpatialStatus = status
        onSpatialUpdate(
            SpatialGuidanceUpdate(
                status: status,
                depthAgeMs: depthAgeMs,
                usesMeasuredDepth: measured,
                timestampMs: timestampMs
            ),
            state.generation
        )
    }

    private static func spatialPoints(
        from candidate: PoseCandidate
    ) -> [SpatialJoint: SpatialProjectedPoint] {
        let indexes: [(SpatialJoint, Int)] = [
            (.leftShoulder, BlazePoseLandmarkIndex.leftShoulder),
            (.rightShoulder, BlazePoseLandmarkIndex.rightShoulder),
            (.leftWrist, BlazePoseLandmarkIndex.leftWrist),
            (.rightWrist, BlazePoseLandmarkIndex.rightWrist),
        ]
        return Dictionary(uniqueKeysWithValues: indexes.compactMap { joint, index in
            guard let point = candidate.frame.landmarks[index], point.visibility > 0 else { return nil }
            return (joint, SpatialProjectedPoint(x: point.x, y: point.y))
        })
    }

    private static func spatialPoints(
        from observation: VNHumanBodyPose3DObservation
    ) -> [SpatialJoint: SpatialProjectedPoint] {
        let names: [(SpatialJoint, VNHumanBodyPose3DObservation.JointName)] = [
            (.leftShoulder, .leftShoulder),
            (.rightShoulder, .rightShoulder),
            (.leftWrist, .leftWrist),
            (.rightWrist, .rightWrist),
        ]
        return Dictionary(uniqueKeysWithValues: names.compactMap { joint, name in
            guard let point = try? observation.pointInImage(name) else { return nil }
            return (joint, SpatialProjectedPoint(x: Double(point.x), y: Double(point.y)))
        })
    }

    /// Starts one low-frequency liveness check for the lifetime of this processor.
    /// It stores no frames and is idle whenever there is no active generation.
    private func ensureSourceWatchdog() {
        guard sourceWatchdog == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: visionQueue)
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            self?.publishSourceTimeoutIfNeeded()
        }
        sourceWatchdog = timer
        timer.resume()
    }

    private func publishSourceTimeoutIfNeeded() {
        let nowHostTimeMs = Self.hostTimeMilliseconds()
        let timeout: (state: CaptureState, timestampMs: Double)? = withStateLock {
            guard let state = captureState,
                  let lastArrival = lastSourceFrameArrivalHostTimeMs,
                  nowHostTimeMs - lastArrival > Self.sourceTimeoutMs,
                  timeoutPublishedGeneration != state.generation
            else {
                return nil
            }

            timeoutPublishedGeneration = state.generation
            let elapsed = max(0, nowHostTimeMs - lastArrival)
            let timestamp = lastSourceFrameCaptureTimeMs.map { $0 + elapsed } ?? nowHostTimeMs
            return (state, timestamp)
        }
        guard let timeout else { return }

        configurePipeline(for: timeout.state)
        let update = pipeline.process(
            candidates: [],
            captureTimeMs: timeout.timestampMs,
            processingTimeMs: timeout.timestampMs,
            captureFps: captureRateCounter.framesPerSecond,
            roiWasActive: trackingRegionIsActive,
            sourceFailure: .sourceTimedOut,
            allowsReducerOutput: reducerOutputIsEnabled(for: timeout.state.generation)
        )
        updateRegionOfInterest(for: update.selection, mode: timeout.state.mode)
        deliver(update, generation: timeout.state.generation, atMs: timeout.timestampMs)
    }

    /// UI clearing remains coalesced by the pipeline, while numeric diagnostics
    /// continue at 5 Hz and state transitions are delivered immediately. This
    /// keeps device-acceptance telemetry live without scheduling MainActor work
    /// for every unavailable camera frame.
    private func deliver(
        _ update: CprPosePipelineUpdate,
        generation: UInt64,
        atMs: Double
    ) {
        let diagnosticState = DiagnosticState(update.diagnostics)
        let stateChanged = diagnosticState != lastDeliveredDiagnosticState
        let diagnosticDue: Bool
        if let lastDiagnosticDeliveryAtMs {
            diagnosticDue = atMs < lastDiagnosticDeliveryAtMs
                || atMs - lastDiagnosticDeliveryAtMs >= Self.diagnosticDeliveryIntervalMs
        } else {
            diagnosticDue = true
        }
        guard update.shouldPublishDisplay
                || update.reducerQuality != nil
                || stateChanged
                || diagnosticDue,
              isGenerationActive(generation)
        else { return }

        lastDiagnosticDeliveryAtMs = atMs
        lastDeliveredDiagnosticState = diagnosticState
        onUpdate(update, generation)
    }

    private func reducerOutputIsEnabled(for generation: UInt64) -> Bool {
        withStateLock {
            captureState?.generation == generation && reducerOutputEnabled
        }
    }

    private func updateRegionOfInterest(for selection: RescuerSelection, mode: CprCameraMode) {
        // A hand-held frame can contain the patient, rescuer and bystanders. If
        // the initial lock lands on the wrong still body, narrowing Vision to
        // that body makes the true moving rescuer invisible and defeats safe
        // takeover. Keep this mode full-frame; the latest-frame mailbox and the
        // 12 Hz reliability floor bound its performance cost.
        guard mode == .fixedStand else {
            if trackingRegionIsActive || request.regionOfInterest != Self.fullImageRegion {
                request.regionOfInterest = Self.fullImageRegion
            }
            trackingRegionIsActive = false
            consecutiveTrackingMisses = 0
            return
        }

        guard case .tracking(let candidate) = selection,
              let region = Self.regionOfInterest(for: candidate.frame)
        else {
            guard trackingRegionIsActive else { return }
            consecutiveTrackingMisses += 1
            if consecutiveTrackingMisses >= Self.trackingMissesBeforeFullFrame {
                request.regionOfInterest = Self.fullImageRegion
                trackingRegionIsActive = false
                consecutiveTrackingMisses = 0
            }
            return
        }

        request.regionOfInterest = region
        trackingRegionIsActive = true
        consecutiveTrackingMisses = 0
    }

    private func currentCaptureState() -> CaptureState? {
        withStateLock { captureState }
    }

    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private static func candidate(
        from observation: VNHumanBodyPoseObservation,
        dimensions: (width: Int, height: Int),
        mirrored: Bool,
        regionOfInterest: CGRect
    ) -> PoseCandidate? {
        guard let recognized = try? observation.recognizedPoints(.all) else { return nil }

        var points: [VisionPoseMapper.Point] = []
        points.reserveCapacity(jointMap.count)
        for (visionName, joint) in jointMap {
            guard let point = recognized[visionName] else { continue }
            points.append(
                VisionPoseMapper.Point(
                    joint: joint,
                    x: Double(point.location.x),
                    y: Double(point.location.y),
                    confidence: Double(point.confidence)
                )
            )
        }

        let pose = VisionPoseMapper.poseFrame(
            from: points,
            width: dimensions.width,
            height: dimensions.height,
            mirrored: mirrored,
            regionOfInterest: VisionPoseMapper.RegionOfInterest(
                x: Double(regionOfInterest.origin.x),
                y: Double(regionOfInterest.origin.y),
                width: Double(regionOfInterest.width),
                height: Double(regionOfInterest.height)
            )
        )
        return PoseCandidate(frame: pose)
    }

    /// Creates a padded image-space ROI around the selector-confirmed rescuer.
    /// `PoseFrame` is top-left-origin while Vision ROI is bottom-left-origin, so
    /// the vertical bounds must be inverted once here and nowhere else.
    private static func regionOfInterest(for frame: PoseFrame) -> CGRect? {
        let points = frame.landmarks.values.filter {
            $0.x.isFinite && $0.y.isFinite && $0.visibility.isFinite && $0.visibility > 0
        }
        guard points.count >= 4 else { return nil }

        guard let minimumX = points.map(\.x).min(),
              let maximumX = points.map(\.x).max(),
              let minimumY = points.map(\.y).min(),
              let maximumY = points.map(\.y).max()
        else {
            return nil
        }

        let sourceWidth = maximumX - minimumX
        let sourceHeight = maximumY - minimumY
        guard sourceWidth.isFinite, sourceHeight.isFinite,
              sourceWidth > 0.000_1, sourceHeight > 0.000_1
        else {
            return nil
        }

        let horizontalPadding = max(0.04, sourceWidth * regionPaddingFraction)
        let verticalPadding = max(0.04, sourceHeight * regionPaddingFraction)
        let minimumPaddedX = max(0, minimumX - horizontalPadding)
        let maximumPaddedX = min(1, maximumX + horizontalPadding)
        // Convert the top-left PoseFrame interval to Vision's bottom-left space.
        let minimumPaddedVisionY = max(0, 1 - maximumY - verticalPadding)
        let maximumPaddedVisionY = min(1, 1 - minimumY + verticalPadding)
        let width = maximumPaddedX - minimumPaddedX
        let height = maximumPaddedVisionY - minimumPaddedVisionY
        guard width > 0.01, height > 0.01 else { return nil }

        return CGRect(
            x: minimumPaddedX,
            y: minimumPaddedVisionY,
            width: width,
            height: height
        )
    }

    /// Frame size as Vision sees it after the orientation rotation. CPR math uses
    /// normalized coordinates, but a selected raw pose carries dimensions for the
    /// preview overlay.
    private static func dimensions(
        of pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation
    ) -> (width: Int, height: Int) {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        switch orientation {
        case .right, .rightMirrored, .left, .leftMirrored:
            return (height, width)
        default:
            return (width, height)
        }
    }

    private static func milliseconds(_ time: CMTime) -> Double? {
        guard time.isValid else { return nil }
        let milliseconds = CMTimeGetSeconds(time) * 1_000
        return milliseconds.isFinite ? milliseconds : nil
    }

    private static func hostTimeMilliseconds() -> Double {
        CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) * 1_000
    }
}

/// A single-producer/single-worker latest-frame mailbox.
///
/// The `Frame` value owns a Swift strong reference to its `CVPixelBuffer`, so an
/// `AVCaptureVideoDataOutput` sample buffer may be released as soon as its
/// delegate returns. At most two camera buffers exist outside AVFoundation at any
/// time: one Vision operation and this one replacement slot.
private final class LatestFrameMailbox {
    struct Frame {
        let pixelBuffer: CVPixelBuffer
        let captureTimeMs: Double
        let generation: UInt64
    }

    private let lock = NSLock()
    private var pendingFrame: Frame?
    private var workerScheduled = false

    deinit {
        discardPendingFrame()
    }

    /// Replaces a pending image, returning true only when a worker needs to be
    /// scheduled. An already-running worker will pick up this newest image before
    /// it marks itself idle.
    func offer(_ frame: Frame) -> Bool {
        lock.lock()
        let superseded = pendingFrame
        pendingFrame = frame
        let shouldScheduleWorker = !workerScheduled
        if shouldScheduleWorker {
            workerScheduled = true
        }
        lock.unlock()
        // Releasing `superseded` after the lock is enough: CVPixelBuffer is ARC
        // managed in Swift, and `Frame` owns the reference while it is pending.
        _ = superseded
        return shouldScheduleWorker
    }

    /// Transfers the mailbox's strong frame reference to the worker.
    func takeNextFrame() -> Frame? {
        lock.lock()
        defer { lock.unlock() }

        guard let frame = pendingFrame else {
            workerScheduled = false
            return nil
        }
        pendingFrame = nil
        return frame
    }

    func discardPendingFrame() {
        lock.lock()
        let discarded = pendingFrame
        pendingFrame = nil
        lock.unlock()
        _ = discarded
    }
}

/// Thread-safe capture-delegate cadence recorder.
///
/// Unlike the pipeline diagnostics history, this receives every camera callback
/// before the mailbox replaces older frames. It retains at most 120 timestamps
/// and contains no image or body data.
private final class RecentFrameRateCounter {
    private let lock = NSLock()
    private var timestampsMs: [Double] = []

    func record(_ timestampMs: Double) {
        guard timestampMs.isFinite else { return }
        lock.lock()
        defer { lock.unlock() }

        if let last = timestampsMs.last, timestampMs < last {
            timestampsMs.removeAll(keepingCapacity: true)
        }
        timestampsMs.append(timestampMs)
        let overflow = timestampsMs.count - CprPosePipelineDiagnostics.maximumRecentMeasurements
        if overflow > 0 {
            timestampsMs.removeFirst(overflow)
        }
    }

    func reset() {
        lock.lock()
        timestampsMs.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    var framesPerSecond: Double? {
        lock.lock()
        defer { lock.unlock() }

        guard let first = timestampsMs.first, let last = timestampsMs.last,
              timestampsMs.count >= 2, last > first
        else {
            return nil
        }
        return Double(timestampsMs.count - 1) * 1_000 / (last - first)
    }
}

/// Retains at most one depth sample and lets the video worker select it by
/// timestamp. AVFoundation may deliver video and depth on slightly different
/// cadences; the spatial trust gate rejects any pair farther apart than 250 ms.
private final class LatestDepthMailbox: NSObject, AVCaptureDepthDataOutputDelegate {
    struct Sample {
        let data: AVDepthData
        let timestampMs: Double
    }

    private let lock = NSLock()
    private var sample: Sample?

    func depthDataOutput(
        _ output: AVCaptureDepthDataOutput,
        didOutput depthData: AVDepthData,
        timestamp: CMTime,
        connection: AVCaptureConnection
    ) {
        let milliseconds = CMTimeGetSeconds(timestamp) * 1_000
        guard milliseconds.isFinite else { return }
        lock.lock()
        sample = Sample(data: depthData, timestampMs: milliseconds)
        lock.unlock()
    }

    func latest() -> Sample? {
        lock.lock()
        defer { lock.unlock() }
        return sample
    }

    func clear() {
        lock.lock()
        sample = nil
        lock.unlock()
    }
}
#endif
