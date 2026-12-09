import Foundation
import GemmaRunnerCore

// MARK: - GoNoGoCsvExporter

/// Renders a complete `FeasibilityRunResult` to CSV for the technical-report
/// appendix. Two sections: per-seam latency, and the memory timeline.
///
/// The latency CSV columns match the Android `GemmaLatencyBenchmark` shape so
/// the two platforms' raw data are directly comparable.
enum GoNoGoCsvExporter {

    // MARK: Latency CSV

    static let latencyHeader = "seam,run,ok,latency_ms,ttft_ms,budget_ms,p95_gate_ms,within_budget"

    static func latencyRow(_ result: SeamRunResult, config: SeamConfig, runIndex: Int) -> String {
        let budget = config.budgetMs
        let gate = config.p95GateMs
        let within = (result.ok && result.latencyMs <= budget) ? 1 : 0
        // SeamRunResult does not carry TTFT (that lives on the device-side
        // FeasibilitySample); leave the column blank in the core-derived export.
        let ttft = ""
        return [
            result.seam.rawValue,
            "\(runIndex)",
            result.ok ? "1" : "0",
            "\(result.latencyMs)",
            ttft,
            "\(budget)",
            "\(gate)",
            "\(within)",
        ].joined(separator: ",")
    }

    static func latencyCsv(seamStats: [SeamStats]) -> String {
        var lines = [latencyHeader]
        for stat in seamStats {
            for (i, result) in stat.results.enumerated() {
                lines.append(latencyRow(result, config: stat.config, runIndex: i))
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Summary CSV

    static let summaryHeader = "seam,total,ok,within_budget,p50_ms,p95_ms,budget_ms,p95_gate_ms,meets_gate,within_budget_p95"

    static func summaryRow(_ stat: SeamStats) -> String {
        [
            stat.seam.rawValue,
            "\(stat.totalRuns)",
            "\(stat.okRuns)",
            "\(stat.withinBudgetRuns)",
            stat.stats.p50Ms.map(String.init) ?? "",
            stat.stats.p95Ms.map(String.init) ?? "",
            "\(stat.config.budgetMs)",
            "\(stat.config.p95GateMs)",
            stat.meetsGate ? "1" : "0",
            stat.withinBudget ? "1" : "0",
        ].joined(separator: ",")
    }

    static func summaryCsv(seamStats: [SeamStats]) -> String {
        ([summaryHeader] + seamStats.map(summaryRow)).joined(separator: "\n")
    }

    // MARK: Memory timeline CSV

    static func memoryCsv(_ samples: [MemorySample]) -> String {
        MemoryCsvExporter.export(samples)
    }

    // MARK: Determinism CSV

    static let determinismHeader = "seam,repeats,byte_identical"

    static func determinismRow(_ d: DeterminismResult) -> String {
        "\(d.seam.rawValue),\(d.runs.count),\(d.isByteIdentical ? 1 : 0)"
    }

    static func determinismCsv(_ results: [DeterminismResult]) -> String {
        ([determinismHeader] + results.map(determinismRow)).joined(separator: "\n")
    }

    // MARK: Full bundle

    /// A single CSV file with labeled sections, for the report appendix.
    static func fullBundle(_ result: FeasibilityRunResult) -> String {
        var sections: [String] = []
        sections.append("# Phase 0.5 Gemma feasibility — \(result.loadKind.rawValue), backend=\(result.backendName), prewarm=\(result.prewarmLatencyMs ?? 0)ms")
        sections.append("# Recommendation: \(result.report.recommendation.rawValue)")
        sections.append("")
        sections.append("## latency")
        sections.append(latencyCsv(seamStats: result.seamStats))
        sections.append("")
        sections.append("## summary")
        sections.append(summaryCsv(seamStats: result.seamStats))
        sections.append("")
        sections.append("## determinism")
        sections.append(determinismCsv(result.determinism))
        sections.append("")
        sections.append("## memory_timeline")
        sections.append(memoryCsv(result.memorySamples))
        return sections.joined(separator: "\n")
    }
}
