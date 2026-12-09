import Foundation

// MARK: - LatencyStats

/// Aggregate latency distribution over a set of measured runs (milliseconds).
///
/// A faithful Swift port of `LatencyStats` + `percentileSorted` in
/// `GemmaLatencyBenchmark.kt`, so the p50/p95 math is identical to the Android
/// edge implementation and exercisable by plain `swift test` on macOS.
public struct LatencyStats: Sendable, Equatable {
    public let count: Int
    public let avgMs: Double?
    public let minMs: Int?
    public let maxMs: Int?
    public let p50Ms: Int?
    public let p95Ms: Int?

    public static let empty = LatencyStats(
        count: 0, avgMs: nil, minMs: nil, maxMs: nil, p50Ms: nil, p95Ms: nil
    )

    /// Summarize an unsorted list of latencies; empty input yields `.empty`.
    public static func of(_ latenciesMs: [Int]) -> LatencyStats {
        guard !latenciesMs.isEmpty else { return empty }
        let sorted = latenciesMs.sorted()
        let sum = sorted.reduce(0, +)
        return LatencyStats(
            count: sorted.count,
            avgMs: Double(sum) / Double(sorted.count),
            minMs: sorted.first,
            maxMs: sorted.last,
            p50Ms: percentileSorted(sorted, 50.0),
            p95Ms: percentileSorted(sorted, 95.0)
        )
    }
}

/// Nearest-rank percentile over an ascending-sorted list of latencies.
///
/// Mirrors the Kotlin `percentileSorted`:
/// - `p <= 0` returns the min, `p >= 100` returns the max.
/// - rank = `ceil(p / 100 * count)`, clamped to `[1, count]`.
/// - empty input returns nil.
public func percentileSorted(_ sortedAsc: [Int], _ percentile: Double) -> Int? {
    guard !sortedAsc.isEmpty else { return nil }
    let p = min(max(percentile, 0.0), 100.0)
    let rank = Int((p / 100.0 * Double(sortedAsc.count)).rounded(.up))
    let clamped = min(max(rank, 1), sortedAsc.count)
    return sortedAsc[clamped - 1]
}

// MARK: - SeamRunResult

/// One measured generation attempt against a seam.
public struct SeamRunResult: Sendable, Equatable {
    public let seam: SeamKind
    public let ok: Bool
    /// Wall-clock latency of the successful generation, ms. Zero on failure.
    public let latencyMs: Int
    public let output: String
    public let error: String?

    public init(seam: SeamKind, ok: Bool, latencyMs: Int, output: String, error: String? = nil) {
        self.seam = seam
        self.ok = ok
        self.latencyMs = latencyMs
        self.output = output
        self.error = error
    }
}

// MARK: - SeamStats

/// Per-seam aggregate: the latency distribution plus ok/total counts.
public struct SeamStats: Sendable, Equatable {
    public let seam: SeamKind
    public let config: SeamConfig
    public let totalRuns: Int
    public let okRuns: Int
    public let withinBudgetRuns: Int
    public let stats: LatencyStats
    /// The individual measured runs, kept so the CSV exporter can emit per-run
    /// rows without the caller having to thread them separately.
    public let results: [SeamRunResult]

    public init(seam: SeamKind, config: SeamConfig, results: [SeamRunResult]) {
        self.seam = seam
        self.config = config
        self.results = results
        self.totalRuns = results.count
        let okResults = results.filter { $0.ok }
        self.okRuns = okResults.count
        self.withinBudgetRuns = okResults.filter { $0.latencyMs <= config.budgetMs }.count
        self.stats = LatencyStats.of(okResults.map { $0.latencyMs })
    }

    /// Every measured run produced an answer.
    public var allRunsOk: Bool { totalRuns > 0 && okRuns == totalRuns }

    /// p95 of successful runs is at or under the seam's p95 gate AND every run
    /// succeeded. For the open-question seam the gate is the 1200ms
    /// near-realtime gate; for the others it's their per-call budget.
    public var meetsGate: Bool {
        allRunsOk && (stats.p95Ms.map { $0 <= config.p95GateMs } ?? false)
    }

    /// p95 of successful runs is at or under the per-call budget (the hard
    /// timeout). A seam can pass the budget but fail the near-realtime gate.
    public var withinBudget: Bool {
        allRunsOk && (stats.p95Ms.map { $0 <= config.budgetMs } ?? false)
    }
}

// MARK: - DeterminismResult

/// Outcome of the 5× determinism check for one seam.
public struct DeterminismResult: Sendable, Equatable {
    public let seam: SeamKind
    public let runs: [String]
    /// True iff all `runs` are byte-identical (and non-empty).
    public let isByteIdentical: Bool

    public init(seam: SeamKind, runs: [String]) {
        self.seam = seam
        self.runs = runs
        let nonEmpty = runs.allSatisfy { !$0.isEmpty }
        let identical = Set(runs).count == 1
        self.isByteIdentical = nonEmpty && identical
    }
}

// MARK: - GoNoGoReport

/// The Phase 0.5 feasibility decision. All fields are derived from the
/// measured `SeamStats` + `DeterminismResult` + memory/thermal observations so
/// the report is fully reproducible from its inputs.
public struct GoNoGoReport: Sendable, Equatable {
    public struct SeamVerdict: Sendable, Equatable {
        public let seam: SeamKind
        public let stats: SeamStats
        public let determinism: DeterminismResult?
        /// Pass = meets the p95 gate AND (determinism holds OR determinism not
        /// measured for this seam). A GPU run that is not bit-reproducible is a
        /// *finding*, not an automatic fail — recorded but not blocking.
        public let pass: Bool
        /// A non-blocking caveat (e.g. GPU determinism not bit-reproducible under
        /// soft-fail). A seam can `pass` while carrying a caveat, which downgrades
        /// an otherwise-clean `go` to `goWithCaveats`.
        public let hasCaveat: Bool
        public let notes: [String]
    }

    public struct MemoryVerdict: Sendable, Equatable {
        public let peakPhysFootprintBytes: Int?
        public let jetsamLimitBytes: Int?
        public let peakThermalState: ThermalState
        public let withinCeiling: Bool
        public let thermalHeld: Bool
        public let notes: [String]

        public init(
            peakPhysFootprintBytes: Int?,
            jetsamLimitBytes: Int?,
            peakThermalState: ThermalState,
            withinCeiling: Bool,
            thermalHeld: Bool,
            notes: [String]
        ) {
            self.peakPhysFootprintBytes = peakPhysFootprintBytes
            self.jetsamLimitBytes = jetsamLimitBytes
            self.peakThermalState = peakThermalState
            self.withinCeiling = withinCeiling
            self.thermalHeld = thermalHeld
            self.notes = notes
        }
    }

    public let seamVerdicts: [SeamVerdict]
    public let memory: MemoryVerdict
    public let recommendation: Recommendation

    public enum Recommendation: String, Sendable {
        case go
        case goWithCaveats
        case noGo
    }

    public var allSeamsPass: Bool { seamVerdicts.allSatisfy { $0.pass } }
    /// Any seam carried a non-blocking caveat (downgrades `go` to `goWithCaveats`).
    public var hasCaveat: Bool { seamVerdicts.contains { $0.hasCaveat } }
}

/// Build the report from measured seam stats + determinism + memory/thermal.
public func buildGoNoGoReport(
    seamStats: [SeamStats],
    determinism: [DeterminismResult],
    memory: GoNoGoReport.MemoryVerdict,
    /// When true, a non-bit-reproducible determinism result is treated as a
    /// caveat rather than a fail (appropriate for the GPU backend, where FP
    /// ordering is not guaranteed). CPU runs should pass `false`.
    determinismSoftFail: Bool
) -> GoNoGoReport {
    let detBySeam = Dictionary(uniqueKeysWithValues: determinism.map { ($0.seam, $0) })

    let verdicts: [GoNoGoReport.SeamVerdict] = seamStats.map { stat in
        var notes: [String] = []
        var pass = stat.meetsGate
        var hasCaveat = false

        if let det = detBySeam[stat.seam] {
            if det.isByteIdentical {
                notes.append("determinism: byte-identical across \(det.runs.count) runs")
            } else {
                notes.append("determinism: NOT byte-identical across \(det.runs.count) runs")
                if determinismSoftFail {
                    // Non-blocking: the run passes latency, but the determinism
                    // contract is not met, so a clean go becomes go-with-caveats.
                    hasCaveat = true
                } else {
                    pass = false
                }
            }
        }
        if !stat.allRunsOk {
            notes.append("\(stat.okRuns)/\(stat.totalRuns) runs succeeded")
        }
        if stat.allRunsOk, !stat.withinBudget {
            notes.append("p95 \(stat.stats.p95Ms.map(describe) ?? "n/a")ms exceeds budget \(stat.config.budgetMs)ms")
        }
        if stat.allRunsOk, stat.withinBudget, !stat.meetsGate {
            notes.append("within budget but p95 exceeds near-realtime gate \(stat.config.p95GateMs)ms")
        }
        return GoNoGoReport.SeamVerdict(
            seam: stat.seam, stats: stat, determinism: detBySeam[stat.seam],
            pass: pass, hasCaveat: hasCaveat, notes: notes
        )
    }

    let allPass = verdicts.allSatisfy { $0.pass }
    let memOk = memory.withinCeiling && memory.thermalHeld
    let hasCaveat = verdicts.contains { $0.hasCaveat }

    let recommendation: GoNoGoReport.Recommendation
    if allPass && memOk && !hasCaveat {
        recommendation = .go
    } else if allPass && memOk && hasCaveat {
        // Everything passes, but a non-blocking caveat (e.g. GPU determinism)
        // means the determinism contract is not fully met — go with caveats.
        recommendation = .goWithCaveats
    } else if memOk && verdicts.allSatisfy({ $0.stats.withinBudget }) {
        // Memory safe and within hard budget, but a near-realtime gate or
        // hard determinism requirement failed — go with caveats.
        recommendation = .goWithCaveats
    } else {
        recommendation = .noGo
    }

    return GoNoGoReport(
        seamVerdicts: verdicts, memory: memory, recommendation: recommendation
    )
}

private func describe(_ ms: Int) -> String { "\(ms)" }
