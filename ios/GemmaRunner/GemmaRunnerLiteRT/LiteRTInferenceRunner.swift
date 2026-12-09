#if os(iOS)
import Foundation
import LiteRTLM
import GemmaRunnerCore

// MARK: - LiteRTInferenceRunner

/// The concrete `InferenceRunner`: the only type in the NLU stack that imports
/// LiteRT-LM.
///
/// This is the "Phase 3.6" conformer `InferenceRunner`'s doc comment promised.
/// It is a slim port of `FeasibilityEngine`'s engine lifecycle
/// (`GemmaRunner/FeasibilityEngine.swift:88-206`) with the harness parts —
/// `ObservableObject`, `@Published` status strings, `FeasibilitySample`,
/// time-to-first-token — stripped out, and the result shape swapped to
/// `EdgeInferenceResult`.
///
/// ## Why an `actor` rather than reusing `FeasibilityEngine`
///
/// `docs/iOS_Gemma_NLU_Design.md` §8.3 proposed "方案 A": have the NLU engine
/// `await` into the `@MainActor` `FeasibilityEngine`. That is not what the code
/// ended up doing — the `InferenceRunner` protocol *is* 方案 B, the split of
/// engine ownership out of the main actor, and it was merged without its
/// conformer. This type completes it. Generation therefore never hops to the
/// main actor, which matters because the NLU pass runs concurrently with speech
/// recognition, TTS and camera work that all need the main thread.
///
/// `FeasibilityEngine` is also structurally unusable here: it lives in the
/// GemmaRunner *app* target, so no other app can link it.
///
/// ## Lifecycle (mirrors Android `OnDeviceGemmaDriver`)
///
/// - **Engine created once** via `prewarm`, reused across calls. `run` never
///   lazy-loads: a 30 s model load on the first rescue turn would be worse than
///   declining, and the caller already treats a decline as "no correction".
/// - **A fresh `Conversation` per call** under the deterministic sampler, so KV
///   cache state cannot bleed between generations. Android closes the
///   conversation in a `finally`; LiteRT-LM exposes no public `close()`, so a
///   new conversation per call is the isolation mechanism (design doc R5).
/// - **Hard timeout** → `Conversation.cancel()` → bounded drain
///   (`EngineBudget.nativeCancelGraceMs`), because the native generation call is
///   not interruptible by Swift task cancellation alone.
public actor LiteRTInferenceRunner: InferenceRunner {

    // MARK: Backend

    /// Which LiteRT-LM backend to load. Mirrors the harness app's
    /// `GemmaInferenceService.BackendChoice`, redeclared here so this target does
    /// not depend on the app target.
    public enum BackendChoice: String, Sendable, CaseIterable {
        case gpu
        case cpu

        var liteRTBackend: Backend {
            switch self {
            case .gpu: .gpu
            case .cpu: .cpu()
            }
        }
    }

    /// Engine readiness, exposed so the caller can log *why* a generation was
    /// declined rather than only that it was.
    public enum Readiness: Sendable, Equatable {
        case notLoaded
        case ready(backend: String, initMs: Int)
        case failed(String)
    }

    // MARK: State

    private let modelStore: ModelStore
    private let cacheDirectory: URL
    private let backend: BackendChoice
    private let clockMs: @Sendable () -> Int

    private var engine: Engine?
    private var readiness: Readiness = .notLoaded

    // MARK: Init

    public init(
        modelStore: ModelStore,
        cacheDirectory: URL,
        backend: BackendChoice = .gpu,
        clockMs: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.modelStore = modelStore
        self.cacheDirectory = cacheDirectory
        self.backend = backend
        self.clockMs = clockMs
    }

    /// The shipping-app convenience init.
    ///
    /// Resolution order is `ModelStore`'s, unchanged: app bundle → `Application
    /// Support/Models` → `Application Support` → reassemble `.part-*` chunks.
    /// FirstAidCopilotApp does not bundle the 2.4 GB model, so `Bundle.main`
    /// misses and the sideloaded copy under Application Support wins. Nothing
    /// here needs to change if a future build does bundle it.
    public init(
        fileManager: FileManager = .default,
        backend: BackendChoice = .gpu
    ) {
        let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let caches = fileManager.urls(
            for: .cachesDirectory, in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.init(
            modelStore: ModelStore(
                applicationSupportDirectory: applicationSupport,
                bundledModelURL: Bundle.main.url(
                    forResource: "gemma-4-E2B-it", withExtension: "litertlm"
                )
            ),
            cacheDirectory: caches,
            backend: backend
        )
    }

    // MARK: Observability

    public var currentReadiness: Readiness { readiness }
    public var isReady: Bool { engine != nil }

    // MARK: InferenceRunner — prewarm

    /// Create and initialize the engine once. Idempotent; never throws.
    ///
    /// Called from `GemmaNLUEngine.prewarm` when the microphone is enabled, so
    /// the one-time model load + KV-cache allocation is paid before the first
    /// rescue turn rather than during it.
    public func prewarm(timeoutMs: Int = EngineBudget.prewarmTimeoutMs) async {
        guard engine == nil else { return }
        do {
            let modelURL = try await locateModel()
            try FileManager.default.createDirectory(
                at: cacheDirectory, withIntermediateDirectories: true
            )
            let config = try EngineConfig(
                modelPath: modelURL.path,
                backend: backend.liteRTBackend,
                maxNumTokens: EngineBudget.liveMaxNumTokens,
                cacheDir: cacheDirectory.path
            )
            let candidate = Engine(engineConfig: config)
            let started = clockMs()
            // Native init has no cancel hook, so a timeout here can only report
            // not-ready and abandon the candidate — the same best-effort shape
            // as `FeasibilityEngine.prewarm`.
            let signal = OneShotSignal()
            let initBox = ThrowBox()
            let initTask = Task.detached(priority: .userInitiated) {
                do { try await candidate.initialize() } catch { initBox.store(error) }
                signal.signal()
            }
            let timedOut = await signal.wait(timeoutMs: timeoutMs)
            if timedOut {
                initTask.cancel()
                readiness = .failed("prewarm_timeout_\(timeoutMs)ms")
                return
            }
            if let error = initBox.take() {
                readiness = .failed(Self.describe(error))
                return
            }
            engine = candidate
            readiness = .ready(backend: backend.rawValue, initMs: clockMs() - started)
        } catch {
            readiness = .failed(Self.describe(error))
        }
    }

    /// Drop the engine so the next `prewarm` rebuilds it. Mirrors Android
    /// `discardEngine()`; call after a native fault or a "session already
    /// exists" error.
    public func discardEngine() {
        engine = nil
        readiness = .notLoaded
    }

    // MARK: InferenceRunner — run

    /// One generation, bounded by `timeoutMs`.
    ///
    /// Never throws: every ordinary failure comes back as `ok: false` with a
    /// machine-readable `error`, which is what `PriorityScheduler` and
    /// `GemmaNLUEngine` expect (the protocol's `throws` is only a safety net).
    ///
    /// The prompt is **not** length-checked here. `GemmaNLUEngine` applies
    /// `PromptTokenGuard` before enqueueing (design doc gap #1); duplicating it
    /// would double-charge the estimate for the open-question seams that
    /// legitimately run longer prompts.
    public func run(prompt: String, seam: SeamKind, timeoutMs: Int) async -> EdgeInferenceResult {
        guard let engine else {
            return EdgeInferenceResult(ok: false, error: "engine_not_ready")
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
            return EdgeInferenceResult(ok: false, error: "invalid_sampler: \(Self.describe(error))")
        }

        let conversation: Conversation
        do {
            // Fresh conversation per call — the KV-cache isolation boundary.
            conversation = try await engine.createConversation(
                with: ConversationConfig(samplerConfig: sampler)
            )
        } catch {
            return EdgeInferenceResult(ok: false, error: "conversation_failed: \(Self.describe(error))")
        }

        let started = clockMs()
        let accumulator = StreamAccumulator()
        let done = OneShotSignal()

        // Android's production path passes no per-call output cap; `SeamConfig`
        // keeps the knob at nil for every seam so iOS stays a faithful peer in
        // the go/no-go numbers. Read it rather than hard-coding nil, so flipping
        // the catalog is the only edit a future cap needs.
        let cap = SeamCatalog.config(for: seam).maxOutputTokens
        let stream = conversation.sendMessageStream(Message(prompt), maxOutputTokens: cap)

        // Detached and deliberately never awaited on the timeout path. The
        // native call cannot be unwound by Swift cancellation, so abandoning
        // this task and issuing `conversation.cancel()` is the only way to stop
        // burning CPU — exactly Android's `cancelActiveConversation()`.
        let consumer = Task.detached(priority: .userInitiated) {
            do {
                for try await chunk in stream {
                    let text = chunk.contents.compactMap { content -> String? in
                        if case let .text(value) = content { return value }
                        return nil
                    }.joined()
                    if !text.isEmpty { accumulator.append(text) }
                }
            } catch {
                accumulator.fail(Self.describe(error))
            }
            done.signal()
        }

        let timedOut = await done.wait(timeoutMs: timeoutMs)

        if timedOut {
            try? conversation.cancel()
            // Bounded drain: give the cancelled native call a moment to unwind
            // so the engine stays usable, then give up on it either way.
            _ = await done.wait(timeoutMs: EngineBudget.nativeCancelGraceMs)
            consumer.cancel()
            return EdgeInferenceResult(
                ok: false, latencyMs: clockMs() - started, error: "timeout_\(timeoutMs)ms"
            )
        }

        if let failure = accumulator.failure {
            return EdgeInferenceResult(
                ok: false, latencyMs: clockMs() - started, error: failure
            )
        }
        return EdgeInferenceResult(
            ok: true, text: accumulator.text, latencyMs: clockMs() - started
        )
    }

    // MARK: Helpers

    /// Locate the model on a detached task, not on this actor.
    ///
    /// `importedModelURL` is synchronous file work that can escalate to
    /// reassembling 2.4 GB of `.part-*` chunks. Running it inline would block a
    /// cooperative-pool thread for the whole copy, and would hold the actor
    /// against any `run` that arrives meanwhile. `FeasibilityEngine.locateModel`
    /// detaches for the same reason.
    private func locateModel() async throws -> URL {
        let store = modelStore
        return try await Task.detached(priority: .userInitiated) {
            try store.importedModelURL(minimumSize: Self.minimumModelBytes)
        }.value
    }

    /// The full Gemma 4 E2B model is ~2.59 GB; anything materially smaller is a
    /// truncated copy or a stray file, and loading it would fail deep inside the
    /// native library instead of here. Same threshold the harness uses.
    static let minimumModelBytes = 2_000_000_000

    private static func describe(_ error: Error) -> String {
        let text = error.localizedDescription
        return text.isEmpty ? "\(error)" : text
    }
}

// MARK: - StreamAccumulator

/// Collects streamed chunks from the detached consumer.
///
/// `@unchecked Sendable` with an `NSLock` rather than an actor: the consumer
/// task is abandoned on timeout, and an actor's mailbox would keep the runner
/// entangled with a task it has already given up on. Same guarantee, no
/// isolation hop — the idiom `PriorityScheduler`'s `RequestDeferred` already
/// uses in this package.
private final class StreamAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    private var error: String?

    func append(_ text: String) {
        lock.lock()
        buffer += text
        lock.unlock()
    }

    func fail(_ reason: String) {
        lock.lock()
        if error == nil { error = reason }
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }

    var failure: String? {
        lock.lock()
        defer { lock.unlock() }
        return error
    }
}

// MARK: - ThrowBox

/// One-slot error carrier for a detached task that cannot `throw` outward.
private final class ThrowBox: @unchecked Sendable {
    private let lock = NSLock()
    private var error: Error?

    func store(_ value: Error) {
        lock.lock()
        if error == nil { error = value }
        lock.unlock()
    }

    func take() -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return error
    }
}

// MARK: - OneShotSignal

/// A latch that can be awaited with a deadline.
///
/// `wait(timeoutMs:)` returns `true` when the deadline fired first and `false`
/// when the latch was signalled. Once signalled it stays signalled, so the
/// second `wait` on the drain path returns immediately if the consumer already
/// finished.
///
/// The subtlety this exists to handle: `withTaskGroup` awaits every child before
/// returning, so a child parked on a continuation would hang the group even
/// after `cancelAll()`. The waiter is therefore wrapped in
/// `withTaskCancellationHandler`, which resumes parked continuations on
/// cancellation — that is what makes the losing branch of the race exit
/// promptly instead of pinning the timeout to the generation's real duration.
private final class OneShotSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        lock.lock()
        signalled = true
        let parked = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in parked { continuation.resume() }
    }

    /// - Returns: `true` if the timeout won, `false` if the signal won.
    func wait(timeoutMs: Int) async -> Bool {
        lock.lock()
        let already = signalled
        lock.unlock()
        if already { return false }

        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { [self] in
                await parkUntilSignalled()
                return false
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeoutMs)) * 1_000_000)
                return true
            }
            let first = await group.next() ?? true
            group.cancelAll()
            return first
        }
    }

    private func parkUntilSignalled() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                if signalled {
                    lock.unlock()
                    continuation.resume()
                    return
                }
                waiters.append(continuation)
                lock.unlock()
            }
        } onCancel: {
            // Release parked waiters so the losing race branch can finish and
            // the enclosing task group can exit.
            lock.lock()
            let parked = waiters
            waiters.removeAll()
            lock.unlock()
            for continuation in parked { continuation.resume() }
        }
    }
}
#endif
