import Foundation
import GemmaRunnerCore

// MARK: - LoadKind

/// Which background load the `LoadHarness` applies while seams run. The load is
/// a *faithful proxy* for the production camera+pose+audio thermal/GPU envelope
/// without integrating MediaPipe/sherpa (those land in later phases). Each
/// component stresses the resource it stands in for:
///
/// - `.camera`: 30fps `AVCaptureSession` with a no-op delegate. Proxies the
///   thermal + GPU + sensor-ISP load of the MediaPipe pose pipeline.
/// - `.audio`: `AVAudioEngine` input tap pulling frames. Proxies the sherpa
///   capture + VPIO thermal load.
/// - `.gpuBurn`: a Metal compute shader burn loop. Proxies the MediaPipe pose
///   GPU inference + Gemma-GPU contention without needing the pose model.
/// - `.all`: all three together — the realistic steady-state the go/no-go must
///   hold under (the plan's risk-2 "空载评测不能预测稳态").
public enum LoadKind: String, CaseIterable, Identifiable, Sendable {
    case none
    case camera
    case audio
    case gpuBurn
    case all

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "No load (baseline)"
        case .camera: return "Camera 30fps"
        case .audio: return "Audio capture"
        case .gpuBurn: return "Metal GPU burn"
        case .all: return "Camera + audio + GPU burn"
        }
    }

    var appliesCamera: Bool { self == .camera || self == .all }
    var appliesAudio: Bool { self == .audio || self == .all }
    var appliesGpuBurn: Bool { self == .gpuBurn || self == .all }
}

// MARK: - LoadHarnessProtocol

/// The load harness interface. The concrete `AVCaptureSession`/`AVAudioEngine`/
/// Metal implementation lives in the app target; this protocol lets the runner
/// orchestrate it and lets tests inject a no-op.
public protocol LoadHarnessing: AnyObject, Sendable {
    /// Begin applying the load. Returns when the load is sustaining (e.g. camera
    /// session running, audio engine started, burn loop dispatched).
    func start(_ kind: LoadKind) async
    /// Stop the load and release its resources.
    func stop() async
    /// Whether the load is currently sustaining.
    var isRunning: Bool { get }
}

// MARK: - No-op load harness (tests / no-load baseline)

public final class NoOpLoadHarness: LoadHarnessing, @unchecked Sendable {
    public private(set) var isRunning = false
    public init() {}
    public func start(_ kind: LoadKind) async { isRunning = (kind != .none) }
    public func stop() async { isRunning = false }
}
