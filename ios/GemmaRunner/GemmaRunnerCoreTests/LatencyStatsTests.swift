import Foundation
import Testing
@testable import GemmaRunnerCore

/// Verifies the p50/p95 percentile math is a byte-for-byte match with the
/// Android `percentileSorted` / `LatencyStats.of` in `GemmaLatencyBenchmark.kt`,
/// so the go/no-go gating decision is computed identically on both platforms.
@Suite("Latency stats")
struct LatencyStatsTests {

    // MARK: percentileSorted — nearest-rank, mirrors Kotlin

    @Test("An empty input has no percentile")
    func percentileEmptyReturnsNil() {
        #expect(percentileSorted([], 50.0) == nil)
    }

    @Test("p0 is the minimum and p100 is the maximum")
    func percentileZeroAndHundred() {
        #expect(percentileSorted([10, 20, 30, 40], 0) == 10)
        #expect(percentileSorted([10, 20, 30, 40], 100) == 40)
    }

    @Test("Out-of-range percentiles clamp")
    func percentileClampsOutOfRange() {
        #expect(percentileSorted([10, 20, 30, 40], -5) == 10)
        #expect(percentileSorted([10, 20, 30, 40], 150) == 40)
    }

    @Test("A single element is its own percentile")
    func p50OfSingleElement() {
        #expect(percentileSorted([42], 50) == 42)
    }

    /// The exact nearest-rank behaviour of the Kotlin implementation:
    /// rank = ceil(p/100 * count), clamped to [1, count]; return sorted[rank-1].
    /// Driven by `arguments:` so each divergence names its own case.
    @Test(
        "Nearest-rank matches Kotlin for every pinned (count, percentile)",
        arguments: [
            // count=10, p=50 -> rank = ceil(5.0) = 5 -> sorted[4]
            (Array(10...19), 50.0, 14),
            // count=10, p=95 -> rank = ceil(9.5) = 10 -> sorted[9]
            (Array(10...19), 95.0, 19),
            // count=20, p=95 -> rank = ceil(19.0) = 19 -> sorted[18]
            (Array(100...119), 95.0, 118),
            // count=20, p=50 -> rank = ceil(10.0) = 10 -> sorted[9]
            (Array(100...119), 50.0, 109),
        ]
    )
    func nearestRankMatchesKotlin(sorted: [Int], percentile: Double, expected: Int) {
        #expect(percentileSorted(sorted, percentile) == expected)
    }

    // MARK: LatencyStats.of — aggregates an unsorted list

    @Test("An empty input yields empty stats")
    func emptyInputYieldsEmptyStats() {
        let s = LatencyStats.of([])
        #expect(s == .empty)
        #expect(s.avgMs == nil)
        #expect(s.p50Ms == nil)
        #expect(s.p95Ms == nil)
    }

    @Test("Unsorted latencies are summarised correctly")
    func ofSummarizesUnsortedLatencies() {
        let unsorted = [300, 100, 500, 200, 400]
        let s = LatencyStats.of(unsorted)
        #expect(s.count == 5)
        #expect(s.minMs == 100)
        #expect(s.maxMs == 500)
        #expect(abs((s.avgMs ?? 0) - 300.0) < 0.001)
        // count=5, p50 -> ceil(2.5)=3 -> sorted[2] = 300
        #expect(s.p50Ms == 300)
        // count=5, p95 -> ceil(4.75)=5 -> sorted[4] = 500
        #expect(s.p95Ms == 500)
    }

    // MARK: SeamStats — gate vs budget semantics

    @Test("A fast seam meets both the gate and the budget")
    func seamStatsMeetsGateWhenP95UnderGateAndAllOk() {
        let config = SeamCatalog.config(for: .answerOpenQuestion) // budget 1800, gate 1200
        let results = (0..<10).map { i in
            SeamRunResult(seam: .answerOpenQuestion, ok: true, latencyMs: 900 + (i % 3) * 50, output: "x")
        }
        let stats = SeamStats(seam: .answerOpenQuestion, config: config, results: results)
        #expect(stats.allRunsOk)
        #expect(stats.withinBudget)
        #expect(stats.meetsGate)
    }

    @Test("A p95 between gate and budget fails the gate but holds the budget")
    func seamStatsFailsGateButWithinBudgetWhenP95BetweenGateAndBudget() {
        // open-question: gate 1200, budget 1800. p95 = 1400 passes budget, fails gate.
        let config = SeamCatalog.config(for: .answerOpenQuestion)
        let results = (0..<10).map { _ in
            SeamRunResult(seam: .answerOpenQuestion, ok: true, latencyMs: 1400, output: "x")
        }
        let stats = SeamStats(seam: .answerOpenQuestion, config: config, results: results)
        #expect(stats.withinBudget)
        #expect(!stats.meetsGate)
    }

    @Test("A p95 over budget fails both")
    func seamStatsFailsBudgetWhenP95ExceedsBudget() {
        let config = SeamCatalog.config(for: .resolveIntent) // budget 1500
        let results = (0..<10).map { _ in
            SeamRunResult(seam: .resolveIntent, ok: true, latencyMs: 1600, output: "x")
        }
        let stats = SeamStats(seam: .resolveIntent, config: config, results: results)
        #expect(!stats.withinBudget)
        #expect(!stats.meetsGate)
    }

    @Test("One failed run fails the seam")
    func seamStatsFailsWhenAnyRunFailed() {
        let config = SeamCatalog.config(for: .polish)
        var results = (0..<9).map { _ in
            SeamRunResult(seam: .polish, ok: true, latencyMs: 800, output: "x")
        }
        results.append(SeamRunResult(seam: .polish, ok: false, latencyMs: 0, output: "", error: "timeout"))
        let stats = SeamStats(seam: .polish, config: config, results: results)
        #expect(!stats.allRunsOk)
        #expect(!stats.meetsGate)
    }

    // MARK: DeterminismResult

    @Test("Byte-identical runs pass determinism")
    func determinismByteIdenticalPasses() {
        let d = DeterminismResult(seam: .resolveIntent, runs: ["继续按压", "继续按压", "继续按压", "继续按压", "继续按压"])
        #expect(d.isByteIdentical)
    }

    @Test("A single divergent run fails determinism")
    func determinismDivergenceFails() {
        let d = DeterminismResult(seam: .resolveIntent, runs: ["继续按压", "继续按压。", "继续按压", "继续按压", "继续按压"])
        #expect(!d.isByteIdentical)
    }

    @Test("All-empty runs fail determinism")
    func determinismEmptyFails() {
        let d = DeterminismResult(seam: .resolveIntent, runs: ["", "", "", "", ""])
        #expect(!d.isByteIdentical)
    }

    // MARK: Go/no-go report assembly

    /// The four verdict shapes share this memory input; only the seam latencies
    /// and determinism differ between them.
    private func safeMemory(
        peak: Int = 1_800_000_000,
        thermal: ThermalState = .fair,
        withinCeiling: Bool = true,
        notes: [String] = []
    ) -> GoNoGoReport.MemoryVerdict {
        GoNoGoReport.MemoryVerdict(
            peakPhysFootprintBytes: peak,
            jetsamLimitBytes: 2_800_000_000,
            peakThermalState: thermal,
            withinCeiling: withinCeiling,
            thermalHeld: true,
            notes: notes
        )
    }

    private func stats(latency: Int, for kind: SeamKind) -> SeamStats {
        let config = SeamCatalog.config(for: kind)
        let results = (0..<10).map { _ in
            SeamRunResult(seam: kind, ok: true, latencyMs: latency, output: "x")
        }
        return SeamStats(seam: kind, config: config, results: results)
    }

    @Test("All seams passing with safe memory is a GO")
    func reportIsGoWhenAllSeamsPassAndMemorySafe() {
        let seamStats = SeamCatalog.all.map { stats(latency: 500, for: $0.kind) }
        let det = SeamCatalog.all.map {
            DeterminismResult(seam: $0.kind, runs: ["继续按压", "继续按压", "继续按压", "继续按压", "继续按压"])
        }
        let report = buildGoNoGoReport(
            seamStats: seamStats, determinism: det, memory: safeMemory(), determinismSoftFail: false
        )
        #expect(report.recommendation == .go)
        #expect(report.allSeamsPass)
    }

    @Test("A failed gate inside budget is GO WITH CAVEATS")
    func reportIsGoWithCaveatsWhenGateFailsButBudgetHeld() {
        // open-question p95 1400: within budget(1800) but fails gate(1200).
        let seamStats = SeamCatalog.all.map {
            stats(latency: $0.kind == .answerOpenQuestion ? 1400 : 500, for: $0.kind)
        }
        let report = buildGoNoGoReport(
            seamStats: seamStats, determinism: [], memory: safeMemory(), determinismSoftFail: false
        )
        #expect(report.recommendation == .goWithCaveats)
    }

    @Test("A budget overrun is NO GO")
    func reportIsNoGoWhenBudgetExceeded() {
        let seamStats = [stats(latency: 1600, for: .resolveIntent)] // budget 1500
        let report = buildGoNoGoReport(
            seamStats: seamStats, determinism: [],
            memory: safeMemory(thermal: .nominal), determinismSoftFail: false
        )
        #expect(report.recommendation == .noGo)
    }

    @Test("Unsafe memory is NO GO even when every seam passes")
    func reportIsNoGoWhenMemoryUnsafe() {
        let seamStats = SeamCatalog.all.map { stats(latency: 500, for: $0.kind) }
        let memory = safeMemory(
            peak: 3_200_000_000,
            thermal: .serious,
            withinCeiling: false,
            notes: ["peak phys_footprint exceeds jetsam ceiling"]
        )
        let report = buildGoNoGoReport(
            seamStats: seamStats, determinism: [], memory: memory, determinismSoftFail: false
        )
        #expect(report.recommendation == .noGo)
    }

    @Test("Soft-failed determinism degrades to caveats, not NO GO")
    func reportDeterminismSoftFailKeepsGoWithCaveatsNotNoGo() {
        // GPU run: not bit-reproducible, but latency all good. With soft-fail,
        // this should NOT be a hard no-go.
        let seamStats = SeamCatalog.all.map { stats(latency: 500, for: $0.kind) }
        let det = SeamCatalog.all.map {
            DeterminismResult(seam: $0.kind, runs: ["a", "b", "c", "d", "e"])
        }
        let report = buildGoNoGoReport(
            seamStats: seamStats, determinism: det, memory: safeMemory(), determinismSoftFail: true
        )
        // All latency passes gate, memory safe, determinism soft-fails -> go with caveats.
        #expect(report.recommendation == .goWithCaveats)
    }
}
