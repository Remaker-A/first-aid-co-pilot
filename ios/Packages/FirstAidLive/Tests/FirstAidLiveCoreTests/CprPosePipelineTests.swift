import FirstAidVisionMath
import Foundation
import Testing
@testable import FirstAidLiveCore

@Suite("CPR pose pipeline")
struct CprPosePipelineTests {

    @Test("diagnostics report p50 and p95 from a bounded recent latency window")
    func reportsLatencyPercentiles() {
        var diagnostics = CprPosePipelineDiagnostics(mode: .fixedStand)
        [10.0, 20.0, 30.0, 40.0, 50.0].forEach {
            diagnostics.recordInferenceLatency(ms: $0)
        }

        #expect(diagnostics.inferenceP50Ms == 30)
        #expect(diagnostics.inferenceP95Ms == 50)
    }

    @Test("diagnostics retain only the newest bounded timing window")
    func diagnosticsDiscardOldLatencySamples() {
        var diagnostics = CprPosePipelineDiagnostics(mode: .fixedStand)
        for value in 1...125 {
            diagnostics.recordInferenceLatency(ms: Double(value))
        }

        // The retained values are 6...125 (120 samples); nearest-rank p50 is
        // its 60th value and p95 is its 114th.
        #expect(diagnostics.inferenceP50Ms == 65)
        #expect(diagnostics.inferenceP95Ms == 119)
    }

    @Test("pipeline exposes Vision latency, full capture cadence, and ROI state")
    func pipelineIncludesPlatformTimingContextInDiagnostics() {
        let pipeline = CprPosePipeline(mode: .fixedStand)
        let update = pipeline.process(
            candidates: [candidate()],
            captureTimeMs: 1_000,
            processingTimeMs: 1_012,
            inferenceLatencyMs: 9,
            captureFps: 30,
            roiWasActive: true
        )

        #expect(update.diagnostics.inferenceP50Ms == 9)
        #expect(update.diagnostics.inferenceP95Ms == 9)
        #expect(update.diagnostics.frameAgeP50Ms == 12)
        #expect(update.diagnostics.frameAgeP95Ms == 12)
        #expect(update.diagnostics.captureFps == 30)
        #expect(update.diagnostics.roiActive)
    }

    @Test("a sustained processed rate below twelve Hz stays unavailable")
    func rejectsUndersampledPoseStream() {
        let pipeline = CprPosePipeline(mode: .fixedStand)
        let rescuer = candidate()
        var latest: CprPosePipelineUpdate?

        for captureTimeMs in stride(from: 0.0, through: 2_000.0, by: 100.0) {
            latest = pipeline.process(
                candidates: [rescuer],
                captureTimeMs: captureTimeMs,
                processingTimeMs: captureTimeMs + 8
            )
            #expect(latest?.reducerQuality == nil)
            #expect(latest?.overlay == nil)
        }

        #expect(latest?.diagnostics.processedFps == 10)
        #expect(latest?.diagnostics.rejectionReason == .insufficientProcessedRate)
        #expect(latest?.displayQuality?.visionReady != true)
    }

    @Test("a formerly fast stream becomes unavailable promptly after a sustained rate drop")
    func rejectsRuntimeProcessedRateDrop() {
        let pipeline = CprPosePipeline(mode: .fixedStand)
        let rescuer = candidate()

        for captureTimeMs in stride(from: 0.0, through: 3_900.0, by: 30.0) {
            _ = process(pipeline, rescuer, at: captureTimeMs)
        }

        var latest: CprPosePipelineUpdate?
        for captureTimeMs in stride(from: 4_100.0, through: 5_100.0, by: 200.0) {
            latest = process(pipeline, rescuer, at: captureTimeMs)
        }

        #expect(latest?.diagnostics.rejectionReason == .insufficientProcessedRate)
        #expect(latest?.reducerQuality == nil)
        #expect(latest?.overlay == nil)
    }

    /// An upright, complete rescuer transformed as one rigid body. Changing
    /// `center` or `scale` represents a camera move; changing `wristY` represents
    /// the only signal that should contribute to compression-rate inference.
    private func candidate(
        centerX: Double = 0.50,
        centerY: Double = 0.50,
        scale: Double = 1,
        wristY: Double = 0.45,
        confidence: Double = 0.90
    ) -> PoseCandidate {
        func point(_ x: Double, _ y: Double) -> PoseLandmark {
            PoseLandmark(
                x: centerX + (x - 0.50) * scale,
                y: centerY + (y - 0.50) * scale,
                visibility: confidence
            )
        }

        guard let candidate = PoseCandidate(frame: PoseFrame(
            landmarks: [
                BlazePoseLandmarkIndex.leftShoulder: point(0.40, 0.30),
                BlazePoseLandmarkIndex.rightShoulder: point(0.60, 0.30),
                BlazePoseLandmarkIndex.leftElbow: point(0.40, 0.40),
                BlazePoseLandmarkIndex.rightElbow: point(0.60, 0.40),
                BlazePoseLandmarkIndex.leftWrist: point(0.50, wristY),
                BlazePoseLandmarkIndex.rightWrist: point(0.50, wristY),
                BlazePoseLandmarkIndex.leftHip: point(0.40, 0.70),
                BlazePoseLandmarkIndex.rightHip: point(0.60, 0.70),
            ],
            width: 720,
            height: 1280
        )) else {
            preconditionFailure("The complete test fixture must form a pose candidate")
        }
        return candidate
    }

    private func process(
        _ pipeline: CprPosePipeline,
        _ candidate: PoseCandidate?,
        at captureTimeMs: Double,
        processingOffsetMs: Double = 8,
        allowsReducerOutput: Bool = true
    ) -> CprPosePipelineUpdate {
        pipeline.process(
            candidates: candidate.map { [$0] } ?? [],
            captureTimeMs: captureTimeMs,
            processingTimeMs: captureTimeMs + processingOffsetMs,
            allowsReducerOutput: allowsReducerOutput
        )
    }

    private func lockFixedPipeline() -> CprPosePipeline {
        let pipeline = CprPosePipeline(mode: .fixedStand)
        let rescuer = candidate()
        _ = process(pipeline, rescuer, at: 0)
        _ = process(pipeline, rescuer, at: 150)
        _ = process(pipeline, rescuer, at: 310)
        return pipeline
    }

    /// Would fail if a one-frame, not-yet-locked hand-held candidate was passed to
    /// the CPR tracker or reducer as though it were the rescuer.
    @Test("unlocked handheld candidates publish unavailable vision and no reducer quality")
    func rejectsUnselectedCandidates() {
        let pipeline = CprPosePipeline(mode: .bystanderHandheld)
        let update = process(pipeline, candidate(), at: 0)

        #expect(update.selection == .searching)
        #expect(update.displayQuality?.visionReady == false)
        #expect(update.reducerQuality == nil)
        #expect(update.shouldPublishDisplay)
        #expect(update.overlay == nil)
    }

    /// Would fail if a persistent missing/uncertain pose scheduled main-actor UI
    /// work at camera rate after the first state-clearing update had already run.
    @Test("repeated unavailable frames do not publish display work at camera rate")
    func suppressesRepeatedUnavailableDisplayUpdates() {
        let pipeline = CprPosePipeline(mode: .bystanderHandheld)
        let initial = process(pipeline, candidate(), at: 0)
        let repeated = process(pipeline, candidate(), at: 50)

        #expect(initial.shouldPublishDisplay)
        #expect(repeated.shouldPublishDisplay == false)
        #expect(repeated.displayQuality == nil)
    }

    /// Would fail if a delayed inference result could generate fresh-looking CPR
    /// corrections after the rescuer has already changed position.
    @Test("a stale frame is explicitly unavailable and never feeds the reducer")
    func rejectsStaleFrames() {
        let pipeline = CprPosePipeline(mode: .fixedStand)
        let rescuer = candidate()
        let update = pipeline.process(
            candidates: [rescuer],
            captureTimeMs: 0,
            processingTimeMs: 251
        )

        #expect(update.diagnostics.rejectionReason == .staleFrame)
        #expect(update.displayQuality?.visionReady == false)
        #expect(update.reducerQuality == nil)
        #expect(update.overlay == nil)
    }

    @Test("Vision failures and camera timeouts explicitly clear live-looking output")
    func rejectsFailedAndMissingSourceFrames() {
        for failure in [
            CprPosePipelineRejectionReason.visionRequestFailed,
            .sourceTimedOut,
        ] {
            let pipeline = lockFixedPipeline()
            for timeMs in stride(from: 330.0, through: 1_500.0, by: 30.0) {
                _ = process(pipeline, candidate(), at: timeMs)
            }
            let update = pipeline.process(
                candidates: [],
                captureTimeMs: 1_550,
                processingTimeMs: 1_550,
                sourceFailure: failure
            )

            #expect(update.shouldPublishDisplay)
            #expect(update.reducerQuality == nil)
            #expect(update.overlay == nil)
            #expect(update.diagnostics.rejectionReason == failure)
        }
    }

    /// Would fail if the pipeline left hand-held input in image coordinates, in
    /// which case this 110 BPM camera pan/zoom would look like CPR wrist motion.
    @Test("handheld pipeline removes camera movement before compression tracking")
    func normalizesHandheldInputBeforeTracking() throws {
        let pipeline = CprPosePipeline(mode: .bystanderHandheld)
        let initial = candidate()
        _ = process(pipeline, initial, at: 0)
        _ = process(pipeline, initial, at: 150)
        _ = process(pipeline, initial, at: 310)

        var lastDisplayedQuality: CprQuality?
        for sample in 16...306 {
            let timeMs = Double(sample) * 20
            let phase = 2 * Double.pi * 110 / 60 * Double(sample) / 50
            let movingCamera = candidate(
                centerX: 0.50 + 0.12 * sin(phase),
                centerY: 0.50 + 0.08 * cos(phase),
                scale: 1 + 0.15 * sin(phase)
            )
            let update = process(pipeline, movingCamera, at: timeMs)
            if let displayQuality = update.displayQuality {
                lastDisplayedQuality = displayQuality
            }
        }

        let quality = try #require(lastDisplayedQuality)
        #expect(quality.compressionsStarted == false)
        #expect(quality.compressionRate == nil)
        #expect(quality.visionReady == true)
    }

    @Test("handheld pipeline rejects high-confidence relative joint jitter")
    func rejectsHandheldRelativeJointJitter() {
        let pipeline = CprPosePipeline(mode: .bystanderHandheld)
        let initial = candidate()
        _ = process(pipeline, initial, at: 0)
        _ = process(pipeline, initial, at: 150)
        _ = process(pipeline, initial, at: 310)

        var latest: CprPosePipelineUpdate?
        for (index, timeMs) in stride(from: 330.0, through: 1_650.0, by: 30.0).enumerated() {
            var jitteryFrame = candidate().frame
            jitteryFrame.landmarks[BlazePoseLandmarkIndex.leftElbow] = PoseLandmark(
                x: index.isMultiple(of: 2) ? 0.18 : 0.48,
                y: 0.40,
                visibility: 0.95
            )
            let jittery = PoseCandidate(frame: jitteryFrame)
            latest = process(pipeline, jittery, at: timeMs)

            #expect(latest?.reducerQuality == nil)
            #expect(latest?.overlay == nil)
        }

        #expect(latest?.diagnostics.rejectionReason == .visionNotReady)
        #expect(latest?.displayQuality?.visionReady != true)
    }

    /// Would fail if a pipeline either published every reliable frame to SwiftUI,
    /// or treated the 5 Hz UI cadence as a reason to stop tracking input frames.
    @Test("reliable display updates are capped at five Hz")
    func capsReliableDisplayCadence() throws {
        let pipeline = lockFixedPipeline()
        let rescuer = candidate()
        var firstReadyTime: Double?

        for timeMs in stride(from: 330.0, through: 1_500.0, by: 30.0) {
            let update = process(pipeline, rescuer, at: timeMs)
            if update.shouldPublishDisplay && update.displayQuality?.visionReady == true {
                firstReadyTime = timeMs
                break
            }
        }

        let readyTime = try #require(firstReadyTime)
        let suppressed = process(pipeline, rescuer, at: readyTime + 50)
        #expect(suppressed.shouldPublishDisplay == false)
        #expect(suppressed.displayQuality == nil)
    }

    /// Would fail if the pipeline's display cadence accidentally throttled the
    /// quality gate and delayed the clinically important false-to-true CPR edge.
    @Test("compression start bypasses the normal 500 ms reducer cadence")
    func preservesCompressionStartEdge() throws {
        let pipeline = lockFixedPipeline()
        let rescuer = candidate()
        var firstReducerTime: Double?

        for timeMs in stride(from: 330.0, through: 1_500.0, by: 30.0) {
            let update = process(pipeline, rescuer, at: timeMs)
            if update.reducerQuality != nil {
                firstReducerTime = timeMs
                break
            }
        }

        let idleReducerTime = try #require(firstReducerTime)
        _ = process(pipeline, candidate(wristY: 0.40), at: idleReducerTime + 20)
        let started = process(pipeline, candidate(wristY: 0.50), at: idleReducerTime + 40)

        #expect(started.reducerQuality?.compressionsStarted == true)
        #expect(idleReducerTime + 40 < idleReducerTime + 500)
    }

    @Test("pre-loop tracking does not consume the reducer gate's first eligible reading")
    func reducerGateStartsOnlyWhenStageEligible() throws {
        let pipeline = CprPosePipeline(mode: .fixedStand)
        let rescuer = candidate()

        for timeMs in stride(from: 0.0, through: 1_500.0, by: 30.0) {
            let preLoop = process(
                pipeline,
                rescuer,
                at: timeMs,
                allowsReducerOutput: false
            )
            #expect(preLoop.reducerQuality == nil)
        }

        let firstLoopFrame = process(
            pipeline,
            rescuer,
            at: 1_530,
            allowsReducerOutput: true
        )
        let quality = try #require(firstLoopFrame.reducerQuality)
        #expect(quality.visionReady)
    }

    @Test("reset erases the previous target and measurement history")
    func resetErasesTrackingState() {
        let pipeline = lockFixedPipeline()
        let rescuer = candidate()

        for timeMs in stride(from: 330.0, through: 1_500.0, by: 30.0) {
            _ = process(pipeline, rescuer, at: timeMs)
        }

        pipeline.reset(mode: .bystanderHandheld)
        let firstNewSessionFrame = process(pipeline, rescuer, at: 0)

        #expect(firstNewSessionFrame.selection == .searching)
        #expect(firstNewSessionFrame.reducerQuality == nil)
        #expect(firstNewSessionFrame.overlay == nil)
        #expect(firstNewSessionFrame.diagnostics.mode == .bystanderHandheld)
    }
}
