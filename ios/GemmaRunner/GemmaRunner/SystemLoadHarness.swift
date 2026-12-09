import Foundation
import AVFoundation
import Metal
import GemmaRunnerCore

// MARK: - SystemLoadHarness

/// Concrete `LoadHarnessing`: sustains a faithful proxy of the production
/// camera+pose+audio thermal/GPU envelope using only system frameworks (no
/// MediaPipe/sherpa needed for Phase 0.5).
///
/// - **Camera**: `AVCaptureSession` at 30fps with a no-op
///   `AVCaptureVideoDataOutputSampleBufferDelegate`. This is the same sustained
///   sensor + ISP + GPU surface load the MediaPipe pose pipeline will impose,
///   without the pose model itself. `alwaysDiscardsLateVideoFrames = true`
///   mirrors `STRATEGY_KEEP_ONLY_LATEST`.
/// - **Audio**: `AVAudioEngine` input tap pulling frames — the sherpa capture
///   + VPIO thermal proxy. The tap body is a no-op; the load is the act of the
///   audio system sustaining capture.
/// - **GPU burn**: a Metal compute shader dispatched in a tight loop on a
///   background queue. Proxies MediaPipe pose GPU inference + the Gemma-GPU
///   contention that is the core of the plan's risk-2 (空载评测不能预测稳态).
///
/// Each component is independently start/stop-able so the harness can compose
/// `LoadKind`. The harness holds no reference to the Gemma engine — it is a
/// pure load generator.
final class SystemLoadHarness: LoadHarnessing, @unchecked Sendable {

    private let cameraQueue = DispatchQueue(label: "gemmarunner.load.camera", qos: .userInitiated)
    private let burnQueue = DispatchQueue(label: "gemmarunner.load.gpuburn", qos: .userInitiated)

    private var captureSession: AVCaptureSession?
    private var audioEngine: AVAudioEngine?
    private var burnToken = BurnToken()
    private var burnDevice: MTLDevice?
    private var burnCommandQueue: MTLCommandQueue?
    private var burnPipeline: MTLComputePipelineState?
    private var burnBuffer: MTLBuffer?

    private(set) var isRunning = false
    private var currentKind: LoadKind = .none

    func start(_ kind: LoadKind) async {
        guard !isRunning else { return }
        currentKind = kind
        if kind == .none { isRunning = true; return }

        LoadProgress.mark("start kind=\(kind.rawValue) camera=\(kind.appliesCamera) audio=\(kind.appliesAudio) gpuBurn=\(kind.appliesGpuBurn)")
        if kind.appliesCamera {
            LoadProgress.mark("startCamera:begin")
            startCamera()
            LoadProgress.mark("startCamera:end")
        }
        if kind.appliesAudio {
            LoadProgress.mark("startAudio:begin")
            startAudio()
            LoadProgress.mark("startAudio:end")
        }
        if kind.appliesGpuBurn {
            LoadProgress.mark("startGpuBurn:begin")
            startGpuBurn()
            LoadProgress.mark("startGpuBurn:end")
        }
        isRunning = true
        LoadProgress.mark("start kind=\(kind.rawValue) done isRunning=true")
    }

    func stop() async {
        LoadProgress.mark("stop kind=\(currentKind.rawValue) begin")
        if currentKind.appliesGpuBurn { stopGpuBurn() }
        if currentKind.appliesAudio { stopAudio() }
        if currentKind.appliesCamera { stopCamera() }
        currentKind = .none
        isRunning = false
        LoadProgress.mark("stop done")
    }

    // MARK: Camera

    private func startCamera() {
        let session = AVCaptureSession()
        session.sessionPreset = .vga640x480 // 4:3, mirrors CameraX RATIO_4_3 640x480
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device) else {
            return
        }
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true // STRATEGY_KEEP_ONLY_LATEST
        output.setSampleBufferDelegate(NoOpCameraDelegate(), queue: cameraQueue)
        if session.canAddOutput(output) { session.addOutput(output) }
        // 30fps: mirrors minFrameIntervalMs = 33. On iOS the per-connection
        // `videoMinFrameDuration` is unavailable; set it on the capture device
        // inside begin/commitConfiguration as the SDK documents.
        session.beginConfiguration()
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
        session.commitConfiguration()
        LoadProgress.mark("startCamera: calling startRunning on cameraQueue")
        cameraQueue.async { session.startRunning() }
        captureSession = session
    }

    private func stopCamera() {
        guard let session = captureSession else { return }
        cameraQueue.async {
            session.stopRunning()
        }
        captureSession = nil
    }

    // MARK: Audio

    private func startAudio() {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // No-op tap: the load is the audio system sustaining capture, mirroring
        // the sherpa capture + VPIO thermal envelope.
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { _, _ in }
        do {
            try engine.start()
            audioEngine = engine
        } catch {
            // Audio load is best-effort; if it can't start (simulator, no mic
            // permission), the harness still sustains camera + GPU burn.
            LoadProgress.mark("startAudio: failed \(error.localizedDescription)")
            audioEngine = nil
        }
    }

    private func stopAudio() {
        guard let engine = audioEngine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        audioEngine = nil
    }

    // MARK: GPU burn

    private func startGpuBurn() {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let commandQueue = device.makeCommandQueue()
        // A trivial compute kernel that writes a buffer — the point is
        // sustained GPU dispatch, not the work itself.
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        kernel void burn(device float* out [[buffer(0)]], uint id [[thread_position_in_grid]]) {
            out[id] = sin(float(id) * 0.001) + cos(float(id) * 0.0007);
        }
        """
        guard let library = try? device.makeLibrary(source: source, options: nil),
              let function = library.makeFunction(name: "burn"),
              let pipeline = try? device.makeComputePipelineState(function: function),
              let buffer = device.makeBuffer(length: 4096 * MemoryLayout<Float>.size, options: .storageModeShared) else {
            return
        }
        burnDevice = device
        burnCommandQueue = commandQueue
        burnPipeline = pipeline
        burnBuffer = buffer
        let token = burnToken
        token.active = true
        LoadProgress.mark("startGpuBurn: dispatching burn loop to burnQueue")
        burnQueue.async { [weak self] in
            LoadProgress.mark("startGpuBurn: burn loop entered")
            var iter = 0
            while token.active, let self {
                guard let cmd = commandQueue?.makeCommandBuffer(),
                      let encoder = cmd.makeComputeCommandEncoder() else { break }
                encoder.setComputePipelineState(pipeline)
                encoder.setBuffer(buffer, offset: 0, index: 0)
                let w = pipeline.threadExecutionWidth
                encoder.dispatchThreadgroups(
                    MTLSize(width: (4096 + w - 1) / w, height: 1, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: w, height: 1, depth: 1)
                )
                encoder.endEncoding()
                cmd.commit()
                cmd.waitUntilCompleted()
                iter += 1
                if iter % 500 == 0 {
                    LoadProgress.mark("startGpuBurn: burn loop alive iter=\(iter)")
                }
            }
            LoadProgress.mark("startGpuBurn: burn loop exited iter=\(iter) active=\(token.active)")
        }
    }

    private func stopGpuBurn() {
        burnToken.active = false
        burnDevice = nil
        burnCommandQueue = nil
        burnPipeline = nil
        burnBuffer = nil
    }

    private final class BurnToken {
        var active = false
    }
}

private final class NoOpCameraDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // No-op: the load is the camera system sustaining 30fps capture, not
        // any per-frame work. Mirrors the plan's "no-op delegate" load proxy.
    }
}

// MARK: - LoadProgress

/// A side-channel progress journal for the `SystemLoadHarness`, append-only to
/// Documents/phase05-loadprogress.txt. Independent of the coordinator's
/// `ProgressJournal` so load-start/stop is observable even if the stall is in
/// load startup itself (e.g. `startGpuBurn` blocking the calling actor).
/// Same rationale as `ProgressJournal`: OSLog `.fault` milestones are dropped
/// by idevicesyslog under `--load=all` memory pressure, so a file on disk is
/// the only reliable evidence channel under heavy load.
final class LoadProgress: @unchecked Sendable {
    private static let url: URL = {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documents.appendingPathComponent("phase05-loadprogress.txt")
    }()

    /// Append a timestamped marker. Thread-safe via a serial queue. The file is
    /// small (a few lines per start/stop), so a full read-modify-write per mark
    /// is cheap and guarantees no half-written lines on device.
    static func mark(_ tag: String) {
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        let line = "\(ts),\(tag)\n"
        LoadProgressQueue.shared.async {
            if let existing = try? Data(contentsOf: url) {
                try? (existing + (line.data(using: .utf8) ?? Data())).write(to: url, options: .atomic)
            } else {
                try? "t_ms,event\n".data(using: .utf8)?.write(to: url, options: .atomic)
                if let d = line.data(using: .utf8) {
                    try? d.write(to: url, options: .atomic)
                }
            }
        }
    }

    /// Reset the journal at app launch so a stale file from a prior run cannot
    /// masquerade as this run's progress.
    static func reset() {
        LoadProgressQueue.shared.async {
            try? "t_ms,event\n".data(using: .utf8)?.write(to: url, options: .atomic)
        }
    }
}

private final class LoadProgressQueue {
    static let shared = DispatchQueue(label: "gemmarunner.loadprogress.journal")
    private init() {}
}
