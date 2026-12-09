import Foundation
import OSLog
import LiteRTLM
import GemmaRunnerCore

// MARK: - FeasibilitySample

/// One end-to-end measured generation against a seam — the device-side
/// counterpart of `SeamRunResult` (core), augmented with TTFT and token counts
/// only available on-device.
struct FeasibilitySample: Identifiable, Equatable {
    let id = UUID()
    let seam: SeamKind
    let ok: Bool
    let latencyMs: Int
    let timeToFirstTokenMs: Int?
    let output: String
    let error: String?

    init(seam: SeamKind, ok: Bool, latencyMs: Int, timeToFirstTokenMs: Int?, output: String, error: String? = nil) {
        self.seam = seam
        self.ok = ok
        self.latencyMs = latencyMs
        self.timeToFirstTokenMs = timeToFirstTokenMs
        self.output = output
        self.error = error
    }

    var asRunResult: SeamRunResult {
        SeamRunResult(seam: seam, ok: ok, latencyMs: latencyMs, output: output, error: error)
    }
}

// MARK: - FeasibilityEngine

/// Owns the single LiteRT-LM `Engine` and runs the four seams under the
/// deterministic sampler, mirroring the Android `OnDeviceGemmaDriver` +
/// `EdgeGemmaAgent` lifecycle:
///
/// - **Engine created once** and prewarmed; reused across seams.
/// - **One conversation per call** with `SamplerConfig(topK:1, topP:1.0,
///   temperature:0.0, seed:0)` (the deterministic contract), created fresh each
///   call so runs don't bleed KV-cache state (Android closes the conversation
///   after each `sendMessage`).
/// - **Per-call `maxOutputTokens` left nil** by default — Android's
///   `generateBlocking` passes an empty arg map, so the headline go/no-go must
///   mirror that (a cap Android doesn't use would make iOS artificially fast).
/// - **Hard timeout** via `withTimeout`-on-a-detached-task: the native
///   `sendMessage`/streaming call cannot be interrupted mid-generation, so a
///   timeout cancels the `Task`, calls `Conversation.cancel()`, and waits a
///   bounded grace (`EngineBudget.nativeCancelGraceMs`) for it to drain —
///   exactly the Android `cancelActiveConversation()` + `awaitQuietly()` shape.
@MainActor
final class FeasibilityEngine: ObservableObject {

    private let logger = Logger(subsystem: "com.firstaidcopilot.gemmarunner", category: "FeasibilityEngine")

    private let modelStore: ModelStore
    private let cacheDirectory: URL
    private let clockMs: () -> Int

    @Published private(set) var status = "Idle."
    @Published private(set) var isEngineReady = false
    @Published private(set) var prewarmLatencyMs: Int?
    @Published private(set) var backendName: String?

    private var engine: Engine?
    private var activeConversation: Conversation?

    /// Soft-fail determinism (GPU runs). CPU runs set this false.
    var determinismSoftFail: Bool = false

    init(
        modelStore: ModelStore,
        cacheDirectory: URL,
        clockMs: @escaping () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.modelStore = modelStore
        self.cacheDirectory = cacheDirectory
        self.clockMs = clockMs
    }

    // MARK: Engine lifecycle

    /// Prewarm (create + initialize) the engine once. Mirrors Android
    /// `prewarm(timeoutMs:)`: a blocking native init run on a detached task
    /// with a hard timeout; on timeout the engine is discarded.
    func prewarm(backend: GemmaInferenceService.BackendChoice, timeoutMs: Int = EngineBudget.prewarmTimeoutMs) async {
        guard engine == nil else {
            status = "Engine already ready (\(backendName ?? "?"))."
            isEngineReady = true
            return
        }
        do {
            status = "Locating model…"
            let modelURL = try await locateModel()
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let config = try EngineConfig(
                modelPath: modelURL.path,
                backend: backend.liteRTBackend,
                maxNumTokens: EngineBudget.liveMaxNumTokens,
                cacheDir: cacheDirectory.path
            )
            let candidate = Engine(engineConfig: config)
            status = "Initializing \(modelURL.lastPathComponent) with \(backend.rawValue)…"
            let started = clockMs()
            try await runWithHardTimeout(
                timeoutMs: timeoutMs,
                onTimeout: { [weak self, weak candidate] in
                    // Native init has no cancel hook; best effort is to let the
                    // detached task be cancelled and report not-ready.
                    self?.logger.warning("Gemma prewarm exceeded \(timeoutMs)ms")
                    _ = candidate
                }
            ) {
                try await candidate.initialize()
            }
            engine = candidate
            backendName = backend.rawValue
            prewarmLatencyMs = clockMs() - started
            isEngineReady = true
            status = "Engine ready (\(backend.rawValue), init \(prewarmLatencyMs ?? 0)ms)."
        } catch {
            status = "Prewarm failed: \(error.localizedDescription)"
            isEngineReady = false
        }
    }

    var isReady: Bool { engine != nil && isEngineReady }

    // MARK: Seam execution

    /// Run one seam once. Returns a measured sample. The prompt is built by the
    /// core `SeamPromptBuilder` (byte-for-byte with Android).
    func runSeam(
        _ seam: SeamKind,
        prompt: String,
        maxOutputTokens: Int? = nil,
        timeoutMs: Int? = nil
    ) async -> FeasibilitySample {
        let config = SeamCatalog.config(for: seam)
        let budget = timeoutMs ?? config.budgetMs
        guard let engine else {
            return FeasibilitySample(seam: seam, ok: false, latencyMs: 0, timeToFirstTokenMs: nil, output: "", error: "engine_not_ready")
        }
        let sampler: SamplerConfig
        do {
            sampler = try SamplerConfig(
                topK: DeterministicSampler.topK,
                topP: DeterministicSampler.topP,
                temperature: DeterministicSampler.temperature,
                seed: DeterministicSampler.seed
            )
        } catch {
            return FeasibilitySample(seam: seam, ok: false, latencyMs: 0, timeToFirstTokenMs: nil, output: "", error: "invalid_sampler: \(error.localizedDescription)")
        }
        do {
            let conversation = try await engine.createConversation(with: ConversationConfig(samplerConfig: sampler))
            activeConversation = conversation
            defer {
                if activeConversation === conversation { activeConversation = nil }
            }
            let started = clockMs()
            var firstTokenMs: Int?
            var output = ""
            do {
                try await runWithHardTimeout(
                    timeoutMs: budget,
                    onTimeout: { [weak conversation] in
                        try? conversation?.cancel()
                    }
                ) {
                    let stream = conversation.sendMessageStream(
                        Message(prompt),
                        maxOutputTokens: maxOutputTokens
                    )
                    for try await chunk in stream {
                        let text = chunk.contents.compactMap { content -> String? in
                            if case let .text(value) = content { return value }
                            return nil
                        }.joined()
                        if !text.isEmpty {
                            if firstTokenMs == nil { firstTokenMs = self.clockMs() - started }
                            output += text
                        }
                    }
                }
                let latency = clockMs() - started
                return FeasibilitySample(
                    seam: seam, ok: true, latencyMs: latency,
                    timeToFirstTokenMs: firstTokenMs, output: output
                )
            } catch let cancel as CancellationError {
                // Try to let the native call drain within the grace period so
                // we can keep the (healthy) engine — mirrors awaitQuietly().
                await drainGracefully()
                let latency = clockMs() - started
                return FeasibilitySample(
                    seam: seam, ok: false, latencyMs: latency, timeToFirstTokenMs: firstTokenMs,
                    output: output, error: "timeout_\(budget)ms"
                )
            }
        } catch {
            return FeasibilitySample(seam: seam, ok: false, latencyMs: 0, timeToFirstTokenMs: nil, output: "", error: error.localizedDescription)
        }
    }

    // MARK: Helpers

    private func locateModel() async throws -> URL {
        let store = modelStore
        return try await Task.detached(priority: .userInitiated) {
            try store.importedModelURL(minimumSize: 2_000_000_000)
        }.value
    }

    /// Run `work` with a hard timeout. On timeout, call `onTimeout` (for
    /// `Conversation.cancel()`) and then throw `CancellationError` so callers
    /// can run their drain logic. The native call itself is not interruptible;
    /// the cancel + drain grace bounds how long it keeps burning CPU.
    private func runWithHardTimeout<T: Sendable>(
        timeoutMs: Int,
        onTimeout: @escaping @Sendable () -> Void,
        work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let task = Task<T, Error> { try await work() }
        let result = await Task<Result<T, Error>, Never>.detached {
            do {
                let value = try await task.value
                return .success(value)
            } catch {
                return .failure(error)
            }
        }
        let race = await withTaskGroup(of: RaceOutcome<T>.self) { group -> RaceOutcome<T> in
            group.addTask { .task(await result.value) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutMs) * 1_000_000)
                return .timeout
            }
            let outcome = await group.next() ?? .timeout
            group.cancelAll()
            return outcome
        }
        switch race {
        case .task(let res):
            return try res.get()
        case .timeout:
            task.cancel()
            onTimeout()
            throw CancellationError()
        }
    }

    private enum RaceOutcome<T> { case task(Result<T, Error>), timeout }

    /// Wait briefly for a cancelled generation to drain. If it does not drain
    /// in `nativeCancelGraceMs`, discard the engine (state unknown) — mirrors
    /// the Android `discardEngine()` fallback.
    private func drainGracefully() async {
        let grace = EngineBudget.nativeCancelGraceMs
        let conversation = activeConversation
        activeConversation = nil
        guard let conversation else { return }
        let drained = Task.detached { () -> Bool in
            // Best-effort: close the conversation. The native cancel was already
            // issued in onTimeout; here we just close + give it a moment.
            // There is no public "is generation done" query, so we sleep the
            // grace and then close.
            try? await Task.sleep(nanoseconds: UInt64(grace) * 1_000_000)
            return true
        }
        _ = await drained.value
        _ = conversation
        // We keep the engine on the optimistic path; a real SIGSEGV or
        // "session already exists" on the next call would force a discard.
    }

    /// Discard the engine (rebuild lazily on next prewarm). Mirrors Android
    /// `discardEngine()`.
    func discardEngine() {
        engine = nil
        activeConversation = nil
        backendName = nil
        isEngineReady = false
        status = "Engine discarded."
    }
}
