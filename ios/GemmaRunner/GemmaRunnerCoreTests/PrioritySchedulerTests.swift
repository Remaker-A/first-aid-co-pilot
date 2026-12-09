import Foundation
import Testing
@testable import GemmaRunnerCore

/// `PriorityScheduler` — the single-worker priority min-heap ported from
/// `EdgeGemmaAgent.kt:356-470`. Every test pins one Android behavior; the
/// depth-drop and priority-ordering cases are mutation-first.
///
/// Uses a `ControllableRunner` (below) whose `run` suspends until the test
/// releases it, so the worker's serialization and queueing is observable
/// without real model latency.
///
/// ## Why the time limit
///
/// Every test here parks the single worker inside a held generation on purpose.
/// If a test then awaits something the worker must produce, it deadlocks — and a
/// deadlocked async test has no natural timeout, so the whole package run hangs
/// forever with no output. That is not hypothetical: `enqueueReturnsNilWhenOverMaxDepth`
/// did exactly this before the `pendingDepth` poll below was added. The limit
/// turns "the suite hangs" into "one test failed", which is the difference
/// between a debuggable CI run and an undebuggable one.
@Suite("Priority scheduler", .timeLimit(.minutes(1)))
struct PrioritySchedulerTests {

    // MARK: Depth drop (mutation-first)

    /// `maxQueueDepth = 4`. With one generation in flight and four more queued,
    /// a sixth `enqueue` returns nil — the caller treats that as a skip. If the
    /// depth guard were removed, the sixth would be queued instead of dropped.
    @Test("An enqueue over maxQueueDepth is dropped")
    func enqueueReturnsNilWhenOverMaxDepth() async {
        let runner = ControllableRunner()
        let scheduler = PriorityScheduler(runner: runner, maxQueueDepth: 4)

        // Hold the worker on the first generation so subsequent enqueues pile up.
        await runner.holdNext()

        // First call is running; four more fill the queue to the cap.
        let first = Task { await scheduler.enqueue(seam: .resolveIntent, prompt: "p0", timeoutMs: 1) }
        await runner.waitForRunStarted(count: 1)

        var queued: [Task<EdgeInferenceResult?, Never>] = []
        for i in 1...4 {
            let t = Task { await scheduler.enqueue(seam: .resolveIntent, prompt: "p\(i)", timeoutMs: 1) }
            queued.append(t)
        }

        // Wait for all four to be genuinely queued before probing the cap.
        //
        // This poll is load-bearing, not defensive tidiness. `Task { … }` bodies
        // are not guaranteed to have run by the time construction returns, so
        // without it `pendingDepth` can still be < 4 here — the "over-depth"
        // enqueue below is then accepted rather than dropped, and it awaits a
        // deferred that only the worker can resolve. The worker is parked inside
        // p0's held run, and `releaseAll()` is two lines further down, so the
        // test deadlocks and takes the whole package run with it. Same race the
        // `closeFailsPendingRequestsWithClosedResult` poll guards against.
        while await scheduler.pendingDepth < 4 {
            await Task.yield()
        }

        // Queue is now full (4 pending). A sixth must be dropped.
        let over = await scheduler.enqueue(seam: .resolveIntent, prompt: "p5", timeoutMs: 1)
        #expect(over == nil, "enqueue over maxQueueDepth must return nil")

        // Release everything so the worker drains and the Tasks complete.
        await runner.releaseAll()
        _ = await first.value
        for t in queued { _ = await t.value }
        await scheduler.close()
    }

    /// Feature C may consume spare capacity, but it must not occupy the final
    /// pending slot that a critical-path NLU observation may need.
    @Test("queue pressure drops open question while preserving NLU capacity")
    func openQuestionCannotConsumeReservedNluCapacity() async {
        let runner = ControllableRunner()
        let scheduler = PriorityScheduler(runner: runner, maxQueueDepth: 2)

        await runner.holdNext()
        let filler = Task {
            await scheduler.enqueue(seam: .resolveIntent, prompt: "filler", timeoutMs: 1)
        }
        await runner.waitForRunStarted(count: 1)

        let firstOpen = Task {
            await scheduler.enqueue(seam: .answerOpenQuestion, prompt: "open-1", timeoutMs: 1)
        }
        while await scheduler.pendingDepth < 1 { await Task.yield() }

        let droppedOpen = await scheduler.enqueue(
            seam: .answerOpenQuestion,
            prompt: "open-2",
            timeoutMs: 1
        )
        #expect(droppedOpen == nil)

        let nlu = Task {
            await scheduler.enqueue(seam: .resolveIntent, prompt: "nlu", timeoutMs: 1)
        }
        while await scheduler.pendingDepth < 2 { await Task.yield() }

        await runner.releaseNext()
        await runner.waitForRunStarted(count: 3)
        _ = await filler.value
        #expect(await nlu.value?.text == "nlu")
        #expect(await firstOpen.value?.text == "open-1")
        #expect(await runner.runOrder == ["filler", "nlu", "open-1"])
        await scheduler.close()
    }

    // MARK: Closed

    @Test("An enqueue after close returns nil")
    func enqueueReturnsNilWhenClosed() async {
        let runner = ControllableRunner()
        let scheduler = PriorityScheduler(runner: runner)

        await scheduler.close()
        let result = await scheduler.enqueue(seam: .resolveIntent, prompt: "p", timeoutMs: 1)
        #expect(result == nil, "enqueue after close must return nil")
    }

    /// `close()` resumes every request still sitting in the `pending` queue with
    /// `closedResult` (the `failPending` path). A request that is *in-flight* —
    /// already dequeued and suspended inside `runner.run` — is NOT in `pending`
    /// and is not resumed by `failPending`; in production the runner's own
    /// timeout/cancellation bounds it. So to test the `closedResult` path we must
    /// keep a request genuinely *queued*: hold the worker on a first generation
    /// (#1, in-flight) so a second (#2) piles up in `pending`, then `close()`
    /// and assert #2 — not #1 — gets `closedResult`.
    ///
    /// **Mutation:** if `failPending` were removed from `close()`, #2 would stay
    /// suspended and `pendingTask.value` would never return — the suite's time
    /// limit turns that into a failure rather than a hang.
    @Test("close() fails queued requests with closedResult")
    func closeFailsPendingRequestsWithClosedResult() async {
        let runner = ControllableRunner()
        let scheduler = PriorityScheduler(runner: runner, maxQueueDepth: 8)

        // Hold the worker on #1 so #2 stays queued in `pending`.
        await runner.holdNext()
        let inFlightTask = Task { await scheduler.enqueue(seam: .resolveIntent, prompt: "in-flight", timeoutMs: 1) }
        await runner.waitForRunStarted(count: 1)

        // #2 lands in `pending` while the worker is busy with #1. The worker is
        // single-threaded and suspended inside #1's `runner.run`, so #2 cannot
        // be dequeued — it stays in `pending` until `close()` fails it. We must
        // confirm #2 has actually been enqueued (the `Task` body is async and
        // not guaranteed to have run before `close()`'s actor hop) by polling
        // `pendingDepth` — otherwise `close()` can race ahead of #2's enqueue
        // and hit the `if closed { return nil }` guard instead of `failPending`,
        // returning `nil` rather than `closedResult`. `Task.yield()` between
        // polls gives the enqueuing Task actor time (a bare `while await ...{}`
        // loop starves a same-actor task via priority inversion).
        let pendingTask = Task { await scheduler.enqueue(seam: .resolveIntent, prompt: "pending", timeoutMs: 1) }
        while await scheduler.pendingDepth < 1 {
            await Task.yield()
        }

        await scheduler.close()

        // `failPending` resumed #2 with closedResult.
        let pendingResult = await pendingTask.value
        #expect(pendingResult == PriorityScheduler.closedResult)

        // Release #1 so its held continuation completes and the worker can exit.
        // (`close()` cancelled the worker, but a non-throwing `withCheckedContinuation`
        // is cancellation-unaware, so the held run must be released explicitly to
        // avoid a leaked-continuation warning — this models the production contract
        // that a real runner bounds its own generation by timeout.)
        await runner.releaseAll()
        _ = await inFlightTask.value
    }

    // MARK: Priority ordering (mutation-first)

    /// NLU(0) runs before proactive(2) even when proactive was enqueued first,
    /// because the worker drains min-first by (priority, seq). If the priority
    /// ordering were removed (FIFO only), proactive would run first.
    ///
    /// To observe drain order, BOTH contenders must sit in `pending` at once.
    /// `ControllableRunner.holdNext` holds a generation *inside* `run` — i.e.
    /// after the worker has already dequeued it — so the first enqueue is held
    /// in-flight, not queued. Holding a contender directly therefore leaves only
    /// ONE item in `pending`, and a second `releaseNext`/`waitForRunStarted(3)`
    /// would suspend forever (no third generation is ever enqueued). We instead
    /// hold a throwaway *filler* generation in-flight and enqueue the two
    /// contenders behind it; releasing the filler lets the worker drain
    /// `pending` in priority order.
    @Test("NLU drains before proactive regardless of enqueue order")
    func priorityOrdersNluBeforeProactiveRegardlessOfEnqueueOrder() async {
        let runner = ControllableRunner()
        let scheduler = PriorityScheduler(runner: runner, maxQueueDepth: 8)

        // Hold a filler generation in-flight so both real enqueues land in
        // `pending` (the worker is single-threaded and suspended inside the
        // filler's `run`), letting the priority min-heap decide drain order —
        // not enqueue order.
        await runner.holdNext()
        let filler = Task {
            await scheduler.enqueue(seam: .resolveIntent, prompt: "filler", timeoutMs: 1)
        }
        await runner.waitForRunStarted(count: 1)

        // Enqueue proactive (priority 2) BEFORE nlu (priority 0). Both pile up
        // in `pending` because the worker is busy with the filler.
        let proactiveTask = Task {
            await scheduler.enqueue(seam: .polish, prompt: "proactive-first", timeoutMs: 1)
        }
        let nluTask = Task {
            await scheduler.enqueue(seam: .resolveIntent, prompt: "nlu-second", timeoutMs: 1)
        }
        // Confirm both contenders are queued before releasing the filler,
        // otherwise the worker could drain one before the other is enqueued.
        while await scheduler.pendingDepth < 2 { await Task.yield() }

        // Release the filler. The worker drains `pending` min-first by
        // (priority, seq): nlu-second (0) ahead of proactive-first (2), despite
        // the later enqueue. Neither contender is held, so both run to
        // completion in drain order.
        await runner.releaseNext()
        await runner.waitForRunStarted(count: 3)  // filler + nlu + proactive

        _ = await filler.value
        let nluResult = await nluTask.value
        let proactiveResult = await proactiveTask.value

        #expect(nluResult?.text == "nlu-second", "NLU must run first despite later enqueue")
        #expect(proactiveResult?.text == "proactive-first")
        let observedOrder = await runner.runOrder
        #expect(
            observedOrder == ["filler", "nlu-second", "proactive-first"],
            "run order must be: filler, then NLU (priority 0), then proactive (2)"
        )
        await scheduler.close()
    }

    // MARK: FIFO within a priority

    @Test("Requests of equal priority drain FIFO by sequence")
    func fifoWithinSamePriority() async {
        let runner = ControllableRunner()
        let scheduler = PriorityScheduler(runner: runner, maxQueueDepth: 8)

        await runner.holdNext()
        let t1 = Task { await scheduler.enqueue(seam: .resolveIntent, prompt: "first", timeoutMs: 1) }
        await runner.waitForRunStarted(count: 1)

        // Enqueued after the hold is established, so both sit in `pending`
        // behind "first" and their relative order is decided by seq alone.
        let t2 = Task { await scheduler.enqueue(seam: .resolveIntent, prompt: "second", timeoutMs: 1) }
        while await scheduler.pendingDepth < 1 { await Task.yield() }
        let t3 = Task { await scheduler.enqueue(seam: .resolveIntent, prompt: "third", timeoutMs: 1) }
        while await scheduler.pendingDepth < 2 { await Task.yield() }

        // Only "first" is held; releasing it lets the worker drain the other two
        // back-to-back without further gating.
        await runner.releaseNext()
        await runner.waitForRunStarted(count: 3)

        _ = await t1.value; _ = await t2.value; _ = await t3.value
        // The held-first run is "first"; then second, then third — FIFO by seq.
        let observedOrder = await runner.runOrder
        #expect(observedOrder == ["first", "second", "third"])
        await scheduler.close()
    }

    // MARK: Failure does not kill the worker

    @Test("A throwing runner does not kill the worker")
    func workerSurvivesARunnerError() async {
        // A throwing runner must not kill the worker; the scheduler catches and
        // maps to ok=false, so a subsequent request still runs. Mirrors
        // Android's `catch (Throwable)`. The second request is the point of the
        // test: it can only succeed if the worker loop survived the first throw.
        let runner = ThrowingRunner()
        let scheduler = PriorityScheduler(runner: runner, maxQueueDepth: 8)

        let r1 = await scheduler.enqueue(seam: .resolveIntent, prompt: "p1", timeoutMs: 1)
        let r2 = await scheduler.enqueue(seam: .resolveIntent, prompt: "p2", timeoutMs: 1)

        #expect(r1?.ok == false, "a thrown error maps to ok=false")
        #expect(r1?.error == "boom", "the thrown error's message is carried through")
        #expect(r2?.ok == false)
        #expect(r2?.error == "boom")
        await scheduler.close()
    }

    /// The other half of the `catch` branch: a thrown error with no usable
    /// description falls back to the `edge_generate_failed` sentinel rather than
    /// surfacing an empty `error` string, which a caller could not act on.
    @Test("A message-less error falls back to the edge_generate_failed sentinel")
    func workerMapsDescriptionlessErrorToSentinel() async {
        let scheduler = PriorityScheduler(runner: DescriptionlessThrowingRunner(), maxQueueDepth: 8)

        let result = await scheduler.enqueue(seam: .resolveIntent, prompt: "p", timeoutMs: 1)

        #expect(result?.ok == false)
        #expect(result?.error == "edge_generate_failed")
        await scheduler.close()
    }

    // MARK: Companion constants

    @Test("Priority constants include the controlled S9 seam")
    func priorityConstantsIncludeHandover() {
        #expect(PriorityScheduler.priorityNlu == 0)
        #expect(PriorityScheduler.priorityOpenQuestion == 1)
        #expect(PriorityScheduler.priorityHandover == 2)
        #expect(PriorityScheduler.priorityProactive == 3)
    }

    @Test("Sentinel results carry the Android error strings")
    func companionResultsCarryAndroidErrorStrings() {
        #expect(PriorityScheduler.closedResult.ok == false)
        #expect(PriorityScheduler.closedResult.error == "edge_agent_closed")
        #expect(PriorityScheduler.cancelledResult.ok == false)
        #expect(PriorityScheduler.cancelledResult.error == "edge_agent_cancelled")
    }
}

// MARK: - ControllableRunner

/// A mock `InferenceRunner` whose `run` suspends until the test releases it,
/// and which echoes the prompt as the result text so the caller can tell which
/// request ran. `holdNext`/`releaseNext`/`releaseAll` gate the worker so the
/// test can observe queueing and ordering deterministically.
actor ControllableRunner: InferenceRunner {
    /// A held generation: the prompt it is running for, plus the continuation
    /// the worker is suspended on. Stored together so `releaseNext` can record
    /// the prompt as "ran" in completion order.
    ///
    /// Holds the `CheckedContinuation` itself rather than a reference to its
    /// `resume(returning:)` method: that method's parameter is `sending`, and
    /// erasing it to a plain `(EdgeInferenceResult) -> Void` drops the transfer
    /// annotation — a warning today, an error under the Swift 6 language mode.
    private struct Held {
        let prompt: String
        let continuation: CheckedContinuation<EdgeInferenceResult, Never>
    }

    private(set) var runOrder: [String] = []
    private var nextHolds = 0
    private var held: [Held] = []
    private var runStartedCount = 0
    private var runStartedWaiters: [CheckedContinuation<Void, Never>] = []

    func holdNext() async {
        nextHolds += 1
    }

    func run(prompt: String, seam: SeamKind, timeoutMs: Int) async throws -> EdgeInferenceResult {
        let shouldHold = nextHolds > 0
        if shouldHold { nextHolds -= 1 }

        // Signal "a run started" to unblock waitForRunStarted, BEFORE suspending
        // (a held run has still "started" — the worker picked it up).
        runStartedCount += 1
        let waiters = runStartedWaiters
        runStartedWaiters = []
        for w in waiters { w.resume() }

        if shouldHold {
            return await withCheckedContinuation { (cont: CheckedContinuation<EdgeInferenceResult, Never>) in
                held.append(Held(prompt: prompt, continuation: cont))
            }
        }
        runOrder.append(prompt)
        return EdgeInferenceResult(ok: true, text: prompt)
    }

    func releaseNext() async {
        guard let h = held.first else { return }
        held.removeFirst()
        runOrder.append(h.prompt)
        h.continuation.resume(returning: EdgeInferenceResult(ok: true, text: h.prompt))
    }

    func releaseAll() async {
        for h in held {
            runOrder.append(h.prompt)
            h.continuation.resume(returning: EdgeInferenceResult(ok: true, text: h.prompt))
        }
        held.removeAll()
    }

    func waitForRunStarted(count: Int) async {
        while runStartedCount < count {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                runStartedWaiters.append(cont)
            }
        }
    }
}

// MARK: - ThrowingRunner

/// A runner that always throws — proves the scheduler's `catch (Throwable)`
/// equivalent keeps the worker alive.
private actor ThrowingRunner: InferenceRunner {
    /// `LocalizedError`, not a bare `Error`, because the scheduler maps a thrown
    /// error with `error.localizedDescription` (its stand-in for Kotlin's
    /// `Throwable.message`). A bare `struct Boom: Error {}` has no message, so
    /// Foundation synthesises "The operation couldn't be completed. (…Boom error
    /// 1.)" — which embeds a mangled type name and a per-run memory address, and
    /// is therefore both meaningless and unpinnable. Conforming to
    /// `LocalizedError` is the faithful analogue of a Kotlin exception carrying
    /// `message = "boom"`, and makes the propagation assertion stable.
    struct Boom: LocalizedError {
        var errorDescription: String? { "boom" }
    }
    func run(prompt: String, seam: SeamKind, timeoutMs: Int) async throws -> EdgeInferenceResult {
        throw Boom()
    }
}

// MARK: - DescriptionlessThrowingRunner

/// Throws an error whose `localizedDescription` is empty, exercising the
/// scheduler's `edge_generate_failed` fallback.
private actor DescriptionlessThrowingRunner: InferenceRunner {
    struct Silent: LocalizedError {
        var errorDescription: String? { "" }
    }
    func run(prompt: String, seam: SeamKind, timeoutMs: Int) async throws -> EdgeInferenceResult {
        throw Silent()
    }
}
