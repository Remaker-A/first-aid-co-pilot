import Foundation

// MARK: - PriorityScheduler

/// Single-worker, priority-ordered scheduler over one on-device inference runner.
///
/// A faithful Swift port of the Android `EdgeGemmaAgent` priority scheduler
/// (`EdgeGemmaAgent.kt:356-470`). The on-device Gemma driver is a single
/// shared resource that cannot run two generations at once, so every seam
/// (NLU, open-question, proactive) funnels through here. Priorities mirror
/// Android's min-heap:
///
/// - NLU (`0`) — highest. A breathing-observation correction is on the
///   critical path of the CPR decision.
/// - openQuestion / openQuestionSupplement (`1`) — interactive but not
///   arrest-gating.
/// - proactive (`2`) — lowest. A rephrased nudge is purely cosmetic.
///
/// Within a priority, FIFO by enqueue sequence (the `seq` tiebreak).
///
/// ## Design vs. Android
///
/// Android uses `PriorityBlockingQueue<QueuedRequest>` + a conflated
/// `Channel<Unit>` wakeup + `CompletableDeferred` per request, driven by one
/// coroutine. Swift 5.9 has no `AsyncChannel`, so this port is
/// **continuation-based**:
///
/// - `ConflatedSignal` (below) is the conflated wakeup — `signal()` coalesces
///   exactly like `Channel<Unit>(CONFLATED)`.
/// - `RequestDeferred` (below) is the `CompletableDeferred<EdgeInferenceResult>`
///   — a one-shot, idempotent, cancellation-aware box.
/// - A single `Task` runs `runWorkLoop`, which awaits a wakeup then drains.
///
/// The actor's isolation replaces Android's `synchronized` blocks. Every
/// mutation of `pending`/`seq`/`closed` happens on the actor.
///
/// ## Lifecycle
///
/// The worker is started lazily on first `enqueue` and runs until `close()`.
/// **Call `close()` before dropping the scheduler** — it finishes the wakeup
/// signal and fails any pending requests with `closedResult`, so the worker
/// `Task` exits instead of suspending forever on a signal owned by a
/// deallocated scheduler. Mirrors Android's `EdgeGemmaAgent.close()`.
public actor PriorityScheduler {

    // MARK: Priorities (EdgeGemmaAgent.kt:442-444)

    /// NLU — highest scheduling priority (lower weight = higher priority).
    public static let priorityNlu = 0
    /// Open-question answering and its supplement.
    public static let priorityOpenQuestion = 1
    /// Handover narration is slower than interactive Q&A but precedes cosmetics.
    public static let priorityHandover = 2
    /// Proactive nudge polishing — lowest priority.
    public static let priorityProactive = 3

    // MARK: Companion result constants (EdgeGemmaAgent.kt:451-452)

    /// Result handed to every still-pending request on `close()`.
    public static let closedResult = EdgeInferenceResult(ok: false, error: "edge_agent_closed")
    /// Result handed to a request whose caller was cancelled while awaiting.
    public static let cancelledResult = EdgeInferenceResult(ok: false, error: "edge_agent_cancelled")

    private let runner: InferenceRunner
    private let maxQueueDepth: Int

    /// Pending requests, kept min-first by `(priority, seq)`. A sorted array is
    /// used instead of a heap because `maxQueueDepth` is tiny (4): the
    /// `O(n)` insert is negligible and `removeFirst()` is the min in `O(1)`.
    private var pending: [QueuedRequest] = []
    private var seq: Int = 0
    private var closed = false

    /// Conflated wakeup for the worker. `signal()` is the moral equivalent of
    /// `wakeup.trySend(Unit)`; `finish()` is `wakeup.close()`.
    private let wakeup = ConflatedSignal()
    private var worker: Task<Void, Never>?

    public init(
        runner: InferenceRunner,
        maxQueueDepth: Int = EdgeGemmaFeatureFlags.defaultMaxQueueDepth
    ) {
        self.runner = runner
        self.maxQueueDepth = maxQueueDepth
    }

    // MARK: Enqueue (EdgeGemmaAgent.kt:363-381)

    /// Enqueue one generation and suspend until the single worker runs it.
    ///
    /// Returns `nil` when the scheduler is closed or the queue is over
    /// `maxQueueDepth` — the caller treats `nil` as a skip (NLU: no
    /// correction this turn), so a burst of low-value requests can never pile
    /// up on the driver. Mirrors Android's depth + closed guards.
    ///
    /// The priority is derived from `seam.androidPriority` (NLU=0 <
    /// openQuestion=1 < proactive=2), so callers pass the seam, not a raw int.
    /// Cancellation: if the awaiting `Task` is cancelled, the request is
    /// resolved with `cancelledResult` and the worker skips it if it has not
    /// started yet (mirrors Android's `if (!request.deferred.isActive) continue`
    /// + the `CancellationException` catch).
    public func enqueue(
        seam: SeamKind,
        prompt: String,
        timeoutMs: Int
    ) async -> EdgeInferenceResult? {
        if closed { return nil }
        // Reserve the final pending slot for NLU. Interactive/cosmetic seams
        // may use spare capacity but can never fill the queue so completely
        // that a priority-0 clinical observation is refused behind them.
        if seam.androidPriority > Self.priorityNlu,
           pending.count >= max(0, maxQueueDepth - 1) {
            return nil
        }
        guard pending.count < maxQueueDepth else { return nil }

        let deferred = RequestDeferred()
        seq &+= 1
        let request = QueuedRequest(
            priority: seam.androidPriority,
            seq: seq,
            seam: seam,
            prompt: prompt,
            timeoutMs: timeoutMs,
            deferred: deferred
        )
        insertSorted(request)
        startWorkerIfNeeded()
        wakeup.signal()

        // Suspend until the worker resolves this request, or the caller's Task
        // is cancelled. The `onCancel` handler runs synchronously on
        // cancellation and resolves the deferred with `cancelledResult` — it
        // touches only the Sendable `deferred` (lock-protected), never actor
        // state, so it is safe off-actor.
        return await withTaskCancellationHandler {
            await deferred.await()
        } onCancel: {
            deferred.cancel()
        }
    }

    /// Whether the worker has been started and not yet closed.
    public var isRunning: Bool { worker != nil && !closed }

    // MARK: Close (EdgeGemmaAgent.kt:417-423)

    /// Shut the scheduler down. Fails every still-pending request with
    /// `closedResult`, finishes the wakeup so the worker exits, and cancels
    /// the worker `Task`. A running generation is not hard-interrupted
    /// (cooperative cancellation only); it completes bounded by its timeout,
    /// after which the worker exits. Idempotent.
    public func close() {
        guard !closed else { return }
        closed = true
        wakeup.finish()
        worker?.cancel()
        failPending(Self.closedResult)
    }

    // MARK: Worker (EdgeGemmaAgent.kt:383-408)

    /// Start the single worker if it has not been started. Mirrors Android's
    /// `scope.launch { runWorkLoop() }` in the agent constructor. Lazy so a
    /// scheduler that is never enqueued against spawns no `Task`.
    private func startWorkerIfNeeded() {
        if worker == nil {
            // `weak self` avoids retaining the scheduler from its own worker
            // (the scheduler already retains `worker`); if the scheduler is
            // dropped without `close()`, the worker's `self?` becomes nil and
            // the task no-ops — but callers MUST `close()` to avoid a leaked
            // suspension on the wakeup signal.
            worker = Task { [weak self] in
                await self?.runWorkLoop()
            }
        }
    }

    /// `for (ignored in wakeup) { drainQueue() }`, with a `finally` that
    /// fails anything still pending when the wakeup is finished (close).
    private func runWorkLoop() async {
        while !closed {
            await wakeup.wait()
            if closed { break }
            await drainQueue()
        }
        failPending(Self.closedResult)
    }

    /// Process every pending request in priority order until the queue is
    /// empty. Newly-arrived requests (enqueued while a generation was running)
    /// are picked up on the next loop iteration of `pending` — mirrors
    /// Android's `while (true) { poll() ?: return; ... }`.
    private func drainQueue() async {
        while let request = pending.first {
            pending.removeFirst()
            // Caller gave up while queued — skip the generation, mirroring
            // `if (!request.deferred.isActive) continue`.
            if request.deferred.isCancelled { continue }
            // `driver.generate(prompt, timeoutMs)` — the runner owns timeout +
            // native-cancel + bounded drain. A thrown error is a bug; map it
            // to a failed result so one bad generation cannot kill the worker
            // (mirrors Android's `catch (Throwable)`).
            let result: EdgeInferenceResult
            do {
                result = try await runner.run(
                    prompt: request.prompt, seam: request.seam, timeoutMs: request.timeoutMs
                )
            } catch {
                result = EdgeInferenceResult(
                    ok: false, error: error.localizedDescription.isEmpty
                        ? "edge_generate_failed"
                        : error.localizedDescription
                )
            }
            request.deferred.resume(result)
        }
    }

    /// Resume every still-pending request with `result`. Used by `close()` and
    /// the worker's loop-exit. Idempotent: a request already resolved (e.g. by
    /// caller cancellation) is a no-op.
    private func failPending(_ result: EdgeInferenceResult) {
        while let request = pending.first {
            pending.removeFirst()
            request.deferred.resume(result)
        }
    }

    /// Insert `request` keeping `pending` min-first by `(priority, seq)`.
    private func insertSorted(_ request: QueuedRequest) {
        if let idx = pending.firstIndex(where: { request < $0 }) {
            pending.insert(request, at: idx)
        } else {
            pending.append(request)
        }
    }

    /// The current queue depth (observable for tests/observability).
    public var pendingDepth: Int { pending.count }

    // MARK: Prewarm

    /// Forward a prewarm to the runner. The scheduler does not own engine
    /// lifecycle, but it is the one object the engine holds, so it is the
    /// natural place to route the call. No-op for a runner whose `prewarm`
    /// default-implements to nothing (macOS mocks). Called from
    /// `GemmaNLUEngine.prewarm` under `--nlu`.
    public func prewarm(timeoutMs: Int = EngineBudget.prewarmTimeoutMs) async {
        await runner.prewarm(timeoutMs: timeoutMs)
    }
}

// MARK: - QueuedRequest (EdgeGemmaAgent.kt:425-436)

/// One queued generation. `Comparable` mirrors the Kotlin `compareTo`:
/// priority first, then enqueue sequence (FIFO within a priority).
private struct QueuedRequest {
    let priority: Int
    let seq: Int
    let seam: SeamKind
    let prompt: String
    let timeoutMs: Int
    let deferred: RequestDeferred

    static func < (lhs: QueuedRequest, rhs: QueuedRequest) -> Bool {
        if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
        return lhs.seq < rhs.seq
    }
}

// MARK: - RequestDeferred (CompletableDeferred<EdgeInferenceResult>)

/// A one-shot, idempotent, cancellation-aware completion box — the Swift
/// analogue of Kotlin's `CompletableDeferred<EdgeInferenceResult>`.
///
/// Why a class with a lock instead of `withCheckedContinuation` inline in
/// `enqueue`? Three Android behaviors need it:
/// 1. **Resume-before-await.** `onCancel` (and `failPending` on close) can fire
///    before the enqueuing caller has registered its continuation. The box
///    buffers the result (`preResumed`) and hands it to the late awaiter.
/// 2. **Idempotent resume.** The worker, `close()`, and caller-cancellation
///    can all race to resolve the same request. Only the first wins.
/// 3. **`isActive` check.** The worker skips a request whose caller gave up
///    (`isCancelled`), mirroring `if (!request.deferred.isActive) continue`.
///
/// It is `@unchecked Sendable` because all mutable state is guarded by `lock`
/// — the same guarantee an actor gives, but without hopping isolation, so the
/// `onCancel` handler (which runs off-actor) can resolve a request safely.
private final class RequestDeferred: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<EdgeInferenceResult, Never>?
    private var preResumed: EdgeInferenceResult?
    private var resolved = false
    private var cancelled = false

    /// Suspend until the box is resolved, or return immediately if it was
    /// resolved before anyone awaited (cancel-before-await / close-before-await).
    func await() async -> EdgeInferenceResult {
        return await withCheckedContinuation { (cont: CheckedContinuation<EdgeInferenceResult, Never>) in
            lock.lock()
            if resolved {
                // Already resolved (cancelled or resumed) before this awaiter
                // registered. Hand them the buffered result.
                let buffered = preResumed ?? PriorityScheduler.closedResult
                preResumed = nil
                lock.unlock()
                cont.resume(returning: buffered)
                return
            }
            continuation = cont
            lock.unlock()
        }
    }

    /// Resolve the box with `result`. Idempotent: a second call is a no-op.
    func resume(_ result: EdgeInferenceResult) {
        lock.lock()
        if resolved { lock.unlock(); return }
        resolved = true
        let cont = continuation
        continuation = nil
        if cont == nil { preResumed = result }
        lock.unlock()
        cont?.resume(returning: result)
    }

    /// Resolve the box as cancelled. Idempotent. Sets `isCancelled` so the
    /// worker can skip a not-yet-started request.
    func cancel() {
        lock.lock()
        if resolved { lock.unlock(); return }
        resolved = true
        cancelled = true
        let cont = continuation
        continuation = nil
        if cont == nil { preResumed = PriorityScheduler.cancelledResult }
        lock.unlock()
        cont?.resume(returning: PriorityScheduler.cancelledResult)
    }

    /// True once `cancel()` has resolved this box. The worker reads this to
    /// skip a request whose caller abandoned it before it started running.
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
}

// MARK: - ConflatedSignal (Channel<Unit>(CONFLATED))

/// A coalescing single-unit wakeup signal — the Swift analogue of Kotlin's
/// `Channel<Unit>(CONFLATED)`.
///
/// - `signal()` when a waiter is suspended resumes it immediately; otherwise
///   buffers exactly one pending signal. A second `signal()` while one is
///   already buffered is a no-op (conflation) — exactly `trySend(Unit)` on a
///   conflated channel, which never fails and never buffers more than one.
/// - `wait()` suspends until a signal arrives, or returns immediately if one
///   is already buffered (so the worker does not re-block after work was
///   enqueued while it was draining).
/// - `finish()` is `wakeup.close()`: permanently releases any waiter and
///   makes future `signal()`/`wait()` no-ops, so the worker's `for-await`
///   loop terminates.
///
/// Implemented with continuations + a lock rather than `AsyncStream` so the
/// conflation policy is exact and does not depend on which `AsyncStream`
/// initializers the macOS 13 SDK ships.
private final class ConflatedSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var pending = false
    private var finished = false

    func signal() {
        lock.lock()
        if finished { lock.unlock(); return }
        if let cont = continuation {
            continuation = nil
            lock.unlock()
            cont.resume()
            return
        }
        pending = true
        lock.unlock()
    }

    func wait() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if finished {
                lock.unlock()
                cont.resume()
                return
            }
            if pending {
                pending = false
                lock.unlock()
                cont.resume()
                return
            }
            continuation = cont
            lock.unlock()
        }
    }

    func finish() {
        lock.lock()
        finished = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume()
    }
}
