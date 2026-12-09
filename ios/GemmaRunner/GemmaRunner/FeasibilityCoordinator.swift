import Foundation
import GemmaRunnerCore

// MARK: - FeasibilityRunConfig

/// Knobs for a single feasibility run sweep.
struct FeasibilityRunConfig: Equatable {
    var loadKind: LoadKind = .all
    /// Runs per seam for the latency sweep.
    var runsPerSeam: Int = 20
    /// Repetitions for the 5x determinism check.
    var determinismRepeats: Int = 5
    /// How long to sustain the load (and poll memory) after prewarm, in ms.
    var sustainedLoadMs: Int = 60_000
    /// Memory poll interval, ms.
    var memoryPollMs: Int = 1_000
    /// Hard per-run budget override (nil = use the seam's own budget).
    var seamBudgetOverrideMs: Int? = nil
}

// MARK: - FeasibilityRunResult

/// Everything a Phase 0.5 run produced, ready to render + export.
struct FeasibilityRunResult: Equatable {
    let loadKind: LoadKind
    let backendName: String
    let prewarmLatencyMs: Int?
    let seamStats: [SeamStats]
    let determinism: [DeterminismResult]
    let memorySamples: [MemorySample]
    let report: GoNoGoReport
}

// MARK: - FeasibilityCoordinator

/// Orchestrates a Phase 0.5 run: prewarm → start load + memory polling →
/// latency sweep per seam → determinism check → stop load → assemble the
/// go/no-go report. `@MainActor` because it drives the `FeasibilityEngine`
/// (which is `@MainActor`) and updates published status.
@MainActor
final class FeasibilityCoordinator: ObservableObject {

    @Published private(set) var status = "Idle."
    @Published private(set) var isRunning = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var result: FeasibilityRunResult?

    private let engine: FeasibilityEngine
    private let loadHarness: LoadHarnessing
    private let memoryProbe: MemoryProbing
    private let clockMs: () -> Int
    private let journal = ProgressJournal()

    init(
        engine: FeasibilityEngine,
        loadHarness: LoadHarnessing,
        memoryProbe: MemoryProbing,
        clockMs: @escaping () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.engine = engine
        self.loadHarness = loadHarness
        self.memoryProbe = memoryProbe
        self.clockMs = clockMs
    }

    // MARK: Run

    func run(config: FeasibilityRunConfig) async {
        guard !isRunning else { return }
        isRunning = true
        progress = 0
        status = "Prewarming engine…"
        defer { isRunning = false }

        // 1. Prewarm (if not already).
        journal.event("1_prewarm_start")
        if !engine.isReady {
            await engine.prewarm(backend: .gpu)
        }
        guard engine.isReady else {
            journal.event("1_prewarm_failed status=\(status)")
            status = "Engine not ready — cannot run feasibility sweep."
            return
        }
        let backendName = engine.backendName ?? "?"
        let prewarmLatencyMs = engine.prewarmLatencyMs
        journal.event("1_prewarm_ok latency=\(prewarmLatencyMs ?? -1)ms backend=\(backendName)")

        // 2. Start load + memory polling.
        status = "Starting load: \(config.loadKind.displayName)…"
        journal.event("2_load_start kind=\(config.loadKind.rawValue)")
        await loadHarness.start(config.loadKind)
        journal.event("2_load_started isRunning=\(loadHarness.isRunning)")

        let runStart = clockMs()
        let memorySamples = MemorySampleAccumulator(probe: memoryProbe, intervalMs: config.memoryPollMs)
        await memorySamples.start()
        journal.event("2_mempoll_started")

        // 3. Latency sweep: each seam N times, recording p50/p95.
        var seamStats: [SeamStats] = []
        let totalSeams = SeamKind.allCases.count
        for (i, kind) in SeamKind.allCases.enumerated() {
            let cfg = SeamCatalog.config(for: kind)
            let prompt = SeamFixtures.representativePrompt(for: kind)
            journal.event("3_sweep_seam_start seam=\(kind.rawValue) index=\(i)/\(totalSeams) runs=\(config.runsPerSeam) budget=\(config.seamBudgetOverrideMs ?? cfg.budgetMs)ms")
            var results: [SeamRunResult] = []
            for runIndex in 0..<config.runsPerSeam {
                status = "Sweep \(kind.rawValue) run \(runIndex + 1)/\(config.runsPerSeam) under \(config.loadKind.rawValue)"
                let runStarted = clockMs()
                let sample = await engine.runSeam(
                    kind,
                    prompt: prompt,
                    maxOutputTokens: cfg.maxOutputTokens,
                    timeoutMs: config.seamBudgetOverrideMs ?? cfg.budgetMs
                )
                let runLatency = clockMs() - runStarted
                journal.event("3_sweep_run seam=\(kind.rawValue) run=\(runIndex + 1)/\(config.runsPerSeam) ok=\(sample.ok) latency=\(sample.latencyMs)ms callElapsed=\(runLatency)ms" + (sample.error.map { " err=\($0)" } ?? ""))
                results.append(sample.asRunResult)
                progress = (Double(i) + Double(runIndex + 1) / Double(config.runsPerSeam)) / Double(totalSeams)
                // Safety fuse: if memory trips, stop early.
                if let last = memorySamples.lastSample, last.tripsFuse {
                    journal.event("3_sweep_fuse_tripped seam=\(kind.rawValue) run=\(runIndex + 1) thermal=\(last.thermalState.displayName) phys=\(last.physFootprintBytes)")
                    status = "Safety fuse tripped (\(last.thermalState.displayName)) — stopping sweep."
                    seamStats.append(SeamStats(seam: kind, config: cfg, results: results))
                    await finishEarly(memorySamples: memorySamples, seamStats: seamStats, loadKind: config.loadKind, backendName: backendName, prewarmLatencyMs: prewarmLatencyMs, determinism: [], config: config)
                    return
                }
            }
            seamStats.append(SeamStats(seam: kind, config: cfg, results: results))
            journal.event("3_sweep_seam_done seam=\(kind.rawValue) ok=\(results.filter { $0.ok }.count)/\(results.count)")
        }
        journal.event("3_sweep_all_done seams=\(seamStats.count)")

        // 4. Determinism check: each seam prompt × 5, byte-identical?
        status = "Determinism check (5x per seam)…"
        journal.event("4_determinism_start")
        var determinism: [DeterminismResult] = []
        for kind in SeamKind.allCases {
            let prompt = SeamFixtures.representativePrompt(for: kind)
            // The determinism pass must never time out *before* the seam's own
            // budget, or a seam that is simply slow (the supplement seam's budget
            // is 16s, well past `benchTimeoutMs` 10s) gets its output truncated
            // and is spuriously reported as non-byte-identical — downgrading a
            // clean `go` to `goWithCaveats` for a reason that is a harness
            // artifact, not a property of the model.
            let determinismTimeoutMs = max(SeamCatalog.config(for: kind).budgetMs, SeamCatalog.benchTimeoutMs)
            journal.event("4_determinism_seam_start seam=\(kind.rawValue) repeats=\(config.determinismRepeats) timeout=\(determinismTimeoutMs)ms")
            var runs: [String] = []
            for rep in 0..<config.determinismRepeats {
                let repStarted = clockMs()
                let sample = await engine.runSeam(kind, prompt: prompt, timeoutMs: determinismTimeoutMs)
                let repLatency = clockMs() - repStarted
                journal.event("4_determinism_rep seam=\(kind.rawValue) rep=\(rep + 1)/\(config.determinismRepeats) ok=\(sample.ok) latency=\(sample.latencyMs)ms callElapsed=\(repLatency)ms" + (sample.error.map { " err=\($0)" } ?? ""))
                runs.append(sample.output)
            }
            determinism.append(DeterminismResult(seam: kind, runs: runs))
            journal.event("4_determinism_seam_done seam=\(kind.rawValue)")
        }
        journal.event("4_determinism_all_done")

        // 5. Sustain load for the configured duration so memory/thermal reach
        // steady state, then stop.
        if clockMs() - runStart < config.sustainedLoadMs {
            let remaining = config.sustainedLoadMs - (clockMs() - runStart)
            journal.event("5_sustain_start remaining=\(remaining)ms")
            status = "Sustaining load for \(remaining)ms to reach steady state…"
            try? await Task.sleep(nanoseconds: UInt64(remaining) * 1_000_000)
            journal.event("5_sustain_done")
        } else {
            journal.event("5_sustain_skipped alreadyPastSustainedLoad")
        }
        await memorySamples.stop()
        await loadHarness.stop()
        journal.event("5_stop_done")

        // 6. Assemble the go/no-go report.
        let samples = memorySamples.samples
        let memoryVerdict = Self.buildMemoryVerdict(samples: samples)
        let report = buildGoNoGoReport(
            seamStats: seamStats,
            determinism: determinism,
            memory: memoryVerdict,
            determinismSoftFail: engine.determinismSoftFail
        )
        let result = FeasibilityRunResult(
            loadKind: config.loadKind,
            backendName: backendName,
            prewarmLatencyMs: prewarmLatencyMs,
            seamStats: seamStats,
            determinism: determinism,
            memorySamples: samples,
            report: report
        )
        self.result = result
        progress = 1.0
        status = "Done: \(report.recommendation.rawValue)"
        journal.event("6_done recommendation=\(report.recommendation.rawValue)")
    }

    // MARK: Early-exit path (safety fuse tripped)

    private func finishEarly(
        memorySamples: MemorySampleAccumulator,
        seamStats: [SeamStats],
        loadKind: LoadKind,
        backendName: String,
        prewarmLatencyMs: Int?,
        determinism: [DeterminismResult],
        config: FeasibilityRunConfig
    ) async {
        await memorySamples.stop()
        await loadHarness.stop()
        let samples = memorySamples.samples
        let memoryVerdict = Self.buildMemoryVerdict(samples: samples)
        let report = buildGoNoGoReport(
            seamStats: seamStats,
            determinism: determinism,
            memory: memoryVerdict,
            determinismSoftFail: engine.determinismSoftFail
        )
        self.result = FeasibilityRunResult(
            loadKind: loadKind,
            backendName: backendName,
            prewarmLatencyMs: prewarmLatencyMs,
            seamStats: seamStats,
            determinism: determinism,
            memorySamples: samples,
            report: report
        )
        progress = 1.0
        status = "Stopped early (safety fuse): \(report.recommendation.rawValue)"
        journal.event("6_done_early recommendation=\(report.recommendation.rawValue)")
    }

    // MARK: Memory verdict assembly

    static func buildMemoryVerdict(samples: [MemorySample]) -> GoNoGoReport.MemoryVerdict {
        let peakPhys = samples.map { $0.physFootprintBytes }.max()
        let limit = samples.compactMap { $0.limitBytesRemaining }.max()
        let peakThermal = samples.map { $0.thermalState }.max() ?? .nominal
        let thermalHeld = peakThermal < .critical
        // "Within ceiling" = peak phys_footprint stayed under the jetsam limit
        // (when known) by at least the proximity threshold.
        //
        // The fallback ceiling MUST match the entitlement state of the build that
        // is actually running. `increased-memory-limit` cannot be provisioned by a
        // free personal team, so this build ships WITHOUT it and the real jetsam
        // line is ~1.4GB, not the ~2.8GB post-entitlement figure. Gating an
        // un-entitled run against 2.8GB would call a 2.0GB peak "within ceiling"
        // and emit a GO for a configuration that is in fact over the line — the
        // worst possible failure mode for this report.
        let withinCeiling: Bool
        if let peakPhys, let limit {
            withinCeiling = peakPhys < limit - MemorySafetyThreshold.jetsamProximityBytes
        } else if let peakPhys {
            withinCeiling = peakPhys < MemorySafetyThreshold.assumedCeilingBytes
        } else {
            withinCeiling = false
        }
        var notes: [String] = []
        if let peakPhys {
            notes.append("peak phys_footprint: \(ByteCountFormatter.string(fromByteCount: Int64(peakPhys), countStyle: .memory))")
        }
        if limit == nil {
            notes.append("jetsam limit not reported by kernel — gated against assumed \(ByteCountFormatter.string(fromByteCount: Int64(MemorySafetyThreshold.assumedCeilingBytes), countStyle: .memory)) ceiling for a build WITHOUT increased-memory-limit")
        }
        if peakThermal >= .serious {
            notes.append("thermal reached .\(peakThermal.displayName) — GPU throttling likely, latency figures are not steady-state-clean")
        }
        if !thermalHeld {
            notes.append("thermal reached .critical — GPU throttling")
        }
        return GoNoGoReport.MemoryVerdict(
            peakPhysFootprintBytes: peakPhys,
            jetsamLimitBytes: limit,
            peakThermalState: peakThermal,
            withinCeiling: withinCeiling,
            thermalHeld: thermalHeld,
            notes: notes
        )
    }
}

// MARK: - MemorySampleAccumulator

/// Polls a `MemoryProbing` on a timer, accumulating samples. Also reads the
/// current `ProcessInfo.thermalState` on each tick. `@MainActor`-safe because
/// it uses a `Task` + `AsyncStream` rather than a background timer touching
/// shared state.
@MainActor
final class MemorySampleAccumulator {
    private let probe: MemoryProbing
    private let intervalMs: Int
    private let clockMs: () -> Int
    private(set) var samples: [MemorySample] = []
    /// The most recent sample; read by the coordinator for the safety-fuse check.
    private(set) var lastSample: MemorySample?
    private var task: Task<Void, Never>?

    init(probe: MemoryProbing, intervalMs: Int, clockMs: @escaping () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }) {
        self.probe = probe
        self.intervalMs = intervalMs
        self.clockMs = clockMs
    }

    func start() {
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let thermal = ProcessInfo.processInfo.thermalStateInt
                let sample = self.probe.sample(nowMs: self.clockMs(), thermalState: ThermalState(thermal))
                self.samples.append(sample)
                self.lastSample = sample
                if sample.tripsFuse { break }
                try? await Task.sleep(nanoseconds: UInt64(self.intervalMs) * 1_000_000)
            }
        }
    }

    func stop() async {
        task?.cancel()
        _ = await task?.value
        task = nil
    }
}

// MARK: - ProcessInfo.thermalState bridge

private extension ProcessInfo {
    /// `thermalState` is `ProcessInfo.ThermalState`; map to our `ThermalState`.
    var thermalStateInt: Int {
        switch thermalState {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 2
        case .critical: return 3
        @unknown default: return 3
        }
    }
}

// MARK: - ProgressJournal

/// Append-only progress journal written to the app's Documents directory.
///
/// `idevicesyslog` drops ALL `.fault`-level OSLog milestones under the memory
/// pressure of `--load=all` (proven during Phase 0.5), so OSLog is NOT a
/// reliable evidence channel under heavy load. This journal is the substitute:
/// it appends one line per run/phase transition and `fsync`s to Documents, so a
/// fetch from the Mac (`devicectl device copy from`) reveals exactly how far a
/// run progressed even if the app later hangs or is jetsam-killed before
/// writing the final CSV. Each line is a wall-clock ms timestamp + the event
/// tag, so the gap between consecutive lines localizes the stall.
@MainActor
final class ProgressJournal {
    private let url: URL
    private let clockMs: () -> Int

    init(clockMs: @escaping () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.url = documents.appendingPathComponent("phase05-progress.txt")
        self.clockMs = clockMs
        // Start each run with a clean journal so a stale file from a prior run
        // cannot masquerade as this run's progress.
        try? "t_ms,event\n".data(using: .utf8)?.write(to: url, options: .atomic)
    }

    func event(_ tag: String) {
        let line = "\(clockMs()),\(tag)\n"
        guard let data = line.data(using: .utf8) else { return }
        // .atomic rewrites the whole file each time, which is wasteful but
        // guarantees the on-device file is never half-written (a partial line
        // would look like a truncated tag and mislead the diagnosis). The file
        // is small (a few dozen lines per run) so the cost is negligible.
        if let existing = try? Data(contentsOf: url) {
            try? (existing + data).write(to: url, options: .atomic)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}
