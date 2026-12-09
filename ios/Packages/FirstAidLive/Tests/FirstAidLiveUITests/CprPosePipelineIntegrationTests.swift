#if os(iOS)
import AVFoundation
import FirstAidDispatch
import FirstAidDomain
import FirstAidLiveCore
import FirstAidLiveUI
import FirstAidVisionMath
import Foundation
import Testing

@testable import FirstAidLiveUI

/// Covers the UI-side boundary of the camera migration. Vision, selection,
/// normalization, rate tracking and cadence all happen before this boundary; the
/// main actor only consumes an already safe pipeline update.
@Suite("CPR pose pipeline UI integration")
@MainActor
struct CprPosePipelineIntegrationTests {

    @Test("the selected camera mode starts the pipeline and a lost target clears stale feedback")
    func selectedModeAndUnavailableResultAreAppliedSafely() async throws {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)

        await viewModel.enableCamera(configuration: .init(captureMode: .bystanderHandheld, guidanceMode: .planar))

        #expect(viewModel.cameraRunning)
        #expect(viewModel.cameraConfiguration == .init(captureMode: .bystanderHandheld, guidanceMode: .planar))
        #expect(camera.startedConfigurations == [.init(captureMode: .bystanderHandheld, guidanceMode: .planar)])

        let ready = try quality(visionReady: true)
        let overlay = CprPoseOverlaySnapshot(frame: PoseFrame(landmarks: [:]))
        camera.emit(update(displayQuality: ready, reducerQuality: nil, overlay: overlay))
        #expect(viewModel.cprMetrics.metrics?.visionReady == true)
        #expect(viewModel.cprPoseOverlay.snapshot == overlay)

        camera.emit(unavailableUpdate())
        #expect(viewModel.cprMetrics.metrics == nil)
        #expect(viewModel.cprPoseOverlay.snapshot == nil)
    }

    @Test("handheld spatial requests are normalized before the camera starts")
    func invalidCombinationIsNormalizedAtTheBoundary() async {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)

        await viewModel.enableCamera(
            configuration: .init(
                captureMode: .bystanderHandheld,
                guidanceMode: .spatial
            )
        )

        #expect(
            camera.startedConfigurations
                == [.init(captureMode: .bystanderHandheld, guidanceMode: .planar)]
        )
        #expect(viewModel.cameraConfiguration.modeLabel == "手持 · 平面")
    }

    @Test("experimental spatial status is surfaced separately from CPR quality")
    func spatialStatusNeverEntersTheMedicalReducerPath() async {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)
        await viewModel.enableCamera(
            configuration: .init(captureMode: .fixedStand, guidanceMode: .spatial)
        )

        camera.emitSpatial(.init(
            status: .active,
            depthAgeMs: 18,
            usesMeasuredDepth: true,
            timestampMs: 1_000
        ))

        #expect(viewModel.cprPoseOverlay.spatial?.status == .active)
        #expect(viewModel.cprMetrics.metrics == nil)

        viewModel.disableCamera()
        #expect(viewModel.cprPoseOverlay.spatial == nil)
    }

    @Test("a disabled camera ignores a late background pipeline callback")
    func lateCallbackAfterStopCannotRestoreFeedback() async throws {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)
        await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar))
        viewModel.disableCamera()

        camera.emit(update(displayQuality: try quality(visionReady: true), reducerQuality: nil))

        #expect(!viewModel.cameraRunning)
        #expect(viewModel.cprMetrics.metrics == nil)
    }

    @Test("switching camera modes clears the previous target before the new stream begins")
    func switchingModesResetsVisionState() async throws {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)
        await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar))

        let ready = try quality(visionReady: true)
        let overlay = CprPoseOverlaySnapshot(frame: PoseFrame(landmarks: [:]))
        camera.emit(update(displayQuality: ready, reducerQuality: nil, overlay: overlay))
        #expect(viewModel.cprMetrics.metrics?.visionReady == true)
        #expect(viewModel.cprPoseOverlay.snapshot == overlay)

        await viewModel.enableCamera(configuration: .init(captureMode: .bystanderHandheld, guidanceMode: .planar))

        #expect(viewModel.cameraConfiguration == .init(captureMode: .bystanderHandheld, guidanceMode: .planar))
        #expect(viewModel.cprMetrics.metrics == nil)
        #expect(viewModel.cprPoseOverlay.snapshot == nil)
        #expect(camera.startedConfigurations == [
            .init(captureMode: .fixedStand, guidanceMode: .planar),
            .init(captureMode: .bystanderHandheld, guidanceMode: .planar),
        ])
        #expect(camera.stopCount == 1)
    }

    @Test("a callback queued by the old stream cannot enter the replacement mode")
    func staleCallbackAfterModeReplacementIsIgnored() async throws {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)
        await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar))
        await viewModel.enableCamera(configuration: .init(captureMode: .bystanderHandheld, guidanceMode: .planar))

        let ready = try quality(visionReady: true)
        camera.emitFromStartedStream(
            at: 0,
            update(displayQuality: ready, reducerQuality: ready)
        )
        #expect(viewModel.cprMetrics.metrics == nil)

        camera.emitFromStartedStream(
            at: 1,
            update(displayQuality: ready, reducerQuality: nil)
        )
        #expect(viewModel.cprMetrics.metrics?.visionReady == true)
    }

    @Test("camera tracking cannot start before the medical flow reaches CPR")
    func cameraRequiresAnActiveCprStage() async {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )

        await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar))

        #expect(!viewModel.cameraRunning)
        #expect(camera.startedConfigurations.isEmpty)
    }

    @Test("a camera configuration failure never presents a running preview")
    func failedCameraStartRemainsStopped() async {
        let camera = FakePoseCamera()
        camera.startSucceeds = false
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)

        await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar))

        #expect(!viewModel.cameraRunning)
        #expect(viewModel.cameraProblem != nil)
        #expect(camera.startedConfigurations.isEmpty)
    }

    @Test("trusted vision never advances a pre-loop CPR stage")
    func visionDoesNotAutoStartTheCprLoop() async throws {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)
        let stageBeforeVision = viewModel.ui.stage
        await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar))

        let started = try quality(visionReady: true, compressionsStarted: true)
        camera.emit(update(displayQuality: started, reducerQuality: started))

        #expect(viewModel.ui.stage == stageBeforeVision)
    }

    @Test("authorization completion cannot start a camera after CPR has ended")
    func authorizationCannotEscapeCprLifecycle() async throws {
        let camera = FakePoseCamera()
        camera.suspendAuthorization = true
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)

        let enableTask = Task { await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar)) }
        while !camera.authorizationPending {
            await Task.yield()
        }
        viewModel.requestHandover()
        camera.finishAuthorization()
        await enableTask.value

        #expect(!viewModel.ui.stage.isCprStage)
        #expect(!viewModel.cameraRunning)
        #expect(camera.startedConfigurations.isEmpty)
    }

    @Test("the reducer gate is enabled only when the flow enters the CPR loop")
    func reducerEligibilityFollowsCprLoopStage() async throws {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)
        await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar))
        #expect(camera.reducerOutputStates.last == false)

        let started = try quality(visionReady: true, compressionsStarted: true)
        camera.emit(update(displayQuality: started, reducerQuality: started))
        #expect(viewModel.ui.stage == .s6CprReady)
        viewModel.tap(.markCprReady)

        #expect(viewModel.ui.stage == .s7CprLoop)
        #expect(camera.reducerOutputStates.last == true)
    }

    @Test("leaving all CPR stages stops and invalidates the camera stream")
    func leavingCprStopsCamera() async {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)
        await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar))

        viewModel.requestHandover()

        #expect(!viewModel.ui.stage.isCprStage)
        #expect(!viewModel.cameraRunning)
        #expect(camera.stopCount == 1)
    }

    @Test("diagnostic-only updates remain live without restoring cleared feedback")
    func diagnosticOnlyUpdatesRemainObservable() async {
        let camera = FakePoseCamera()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            camera: camera
        )
        moveToCprStage(viewModel)
        await viewModel.enableCamera(configuration: .init(captureMode: .fixedStand, guidanceMode: .planar))

        camera.emit(unavailableUpdate())
        let diagnosticCandidate = candidateForDiagnostics()
        camera.emit(CprPosePipelineUpdate(
            selection: .tracking(candidate: diagnosticCandidate),
            shouldPublishDisplay: false,
            displayQuality: nil,
            reducerQuality: nil,
            overlay: nil,
            diagnostics: CprPosePipelineDiagnostics(
                mode: .fixedStand,
                selection: .tracking,
                processedFps: 8,
                rejectionReason: .insufficientProcessedRate
            )
        ))

        #expect(viewModel.cprPoseDiagnostics?.processedFps == 8)
        #expect(viewModel.cprPoseDiagnostics?.rejectionReason == .insufficientProcessedRate)
        #expect(viewModel.cprMetrics.metrics == nil)
        #expect(viewModel.cprPoseOverlay.snapshot == nil)
    }

    private func update(
        displayQuality: CprQuality?,
        reducerQuality: CprQuality?,
        overlay: CprPoseOverlaySnapshot? = nil
    ) -> CprPosePipelineUpdate {
        CprPosePipelineUpdate(
            selection: .searching,
            shouldPublishDisplay: true,
            displayQuality: displayQuality,
            reducerQuality: reducerQuality,
            overlay: overlay,
            diagnostics: CprPosePipelineDiagnostics(mode: .fixedStand)
        )
    }

    private func unavailableUpdate() -> CprPosePipelineUpdate {
        CprPosePipelineUpdate(
            selection: .temporarilyLost,
            shouldPublishDisplay: true,
            displayQuality: nil,
            reducerQuality: nil,
            overlay: nil,
            diagnostics: CprPosePipelineDiagnostics(
                mode: .bystanderHandheld,
                selection: .temporarilyLost,
                rejectionReason: .targetTemporarilyLost
            )
        )
    }

    private func quality(
        visionReady: Bool,
        compressionsStarted: Bool = false
    ) throws -> CprQuality {
        let json = """
        {
          "compressions_started": \(compressionsStarted), "started": \(compressionsStarted),
          "interruption_seconds": 0, "total_compressions": 0,
          "confidence": 0.9, "vision_ready": \(visionReady),
          "pose_coverage": 1, "frame_stability": 1,
          "observed_window_ms": 1000, "timestamp_ms": 0
        }
        """
        return try JSONDecoder().decode(CprQuality.self, from: Data(json.utf8))
    }

    private func candidateForDiagnostics() -> PoseCandidate {
        let landmarks = [
            BlazePoseLandmarkIndex.leftShoulder: PoseLandmark(x: 0.4, y: 0.3, visibility: 0.9),
            BlazePoseLandmarkIndex.rightShoulder: PoseLandmark(x: 0.6, y: 0.3, visibility: 0.9),
            BlazePoseLandmarkIndex.leftElbow: PoseLandmark(x: 0.4, y: 0.4, visibility: 0.9),
            BlazePoseLandmarkIndex.rightElbow: PoseLandmark(x: 0.6, y: 0.4, visibility: 0.9),
            BlazePoseLandmarkIndex.leftWrist: PoseLandmark(x: 0.5, y: 0.45, visibility: 0.9),
            BlazePoseLandmarkIndex.rightWrist: PoseLandmark(x: 0.5, y: 0.45, visibility: 0.9),
            BlazePoseLandmarkIndex.leftHip: PoseLandmark(x: 0.4, y: 0.7, visibility: 0.9),
            BlazePoseLandmarkIndex.rightHip: PoseLandmark(x: 0.6, y: 0.7, visibility: 0.9),
        ]
        return PoseCandidate(frame: PoseFrame(landmarks: landmarks))!
    }

    private func moveToCprStage(_ viewModel: LiveSessionViewModel) {
        viewModel.start()
        viewModel.tap(.markSceneSafe)
        viewModel.tap(.markUnresponsive)
        viewModel.tap(.markNoNormalBreathing)
        #expect(viewModel.ui.stage.isCprStage)
    }
}

@MainActor
private final class FakePoseCamera: CprPoseCameraControlling {
    let session = AVCaptureSession()
    var onPipelineUpdate: ((CprPosePipelineUpdate) -> Void)?
    var onSpatialUpdate: ((SpatialGuidanceUpdate) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    private(set) var startedConfigurations: [CprCameraConfiguration] = []
    private(set) var stopCount = 0
    private var startedStreamCallbacks: [(CprPosePipelineUpdate) -> Void] = []
    var startSucceeds = true
    var suspendAuthorization = false
    private var authorizationContinuation: CheckedContinuation<CprCameraAvailability, Never>?
    private(set) var reducerOutputStates: [Bool] = []

    var authorizationPending: Bool { authorizationContinuation != nil }

    func authorize() async -> CprCameraAvailability {
        if suspendAuthorization {
            return await withCheckedContinuation { continuation in
                authorizationContinuation = continuation
            }
        }
        return .ready
    }

    func finishAuthorization() {
        authorizationContinuation?.resume(returning: .ready)
        authorizationContinuation = nil
    }

    @discardableResult
    func start(configuration: CprCameraConfiguration) -> Bool {
        guard startSucceeds else { return false }
        startedConfigurations.append(configuration)
        startedStreamCallbacks.append(onPipelineUpdate ?? { _ in })
        return true
    }

    func setReducerOutputEnabled(_ enabled: Bool) {
        reducerOutputStates.append(enabled)
    }

    func stop() {
        stopCount += 1
    }

    func emit(_ update: CprPosePipelineUpdate) {
        onPipelineUpdate?(update)
    }

    func emitSpatial(_ update: SpatialGuidanceUpdate) {
        onSpatialUpdate?(update)
    }

    func emitFromStartedStream(at index: Int, _ update: CprPosePipelineUpdate) {
        startedStreamCallbacks[index](update)
    }
}
#endif
