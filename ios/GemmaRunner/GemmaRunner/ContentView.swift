import SwiftUI
import UniformTypeIdentifiers
import GemmaRunnerCore

// MARK: - ContentView (Phase 0.5 feasibility harness)

/// The Phase 0.5 feasibility harness UI. Evolved from the single-prompt demo
/// into the go/no-go harness: pick a load, prewarm the engine, run the sweep,
/// and read the go/no-go recommendation + CSV export.
struct ContentView: View {
    @StateObject private var service = GemmaInferenceService()
    @StateObject private var harness = FeasibilityHarnessViewModel()
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            Form {
                modelSection
                prewarmSection
                feasibilitySection
                reportSection
            }
            .navigationTitle("Gemma Feasibility")
            .task {
                // Launch-argument driven autorun, so the whole Phase 0.5
                // measurement can be driven from the Mac with no screen taps.
                // No-op unless --autorun-prewarm / --autorun-sweep was passed.
                await AutorunController(harness: harness, service: service).runIfRequested()
            }
            .fileImporter(
                isPresented: $isImporting,
                allowedContentTypes: [.init(filenameExtension: "litertlm")!],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case let .success(urls):
                    if let url = urls.first { service.importModel(from: url) }
                case let .failure(error):
                    service.importModelFailure(error)
                }
            }
        }
    }

    // MARK: Sections

    private var modelSection: some View {
        Section("Gemma 4 E2B model") {
            LabeledContent("Imported model", value: service.modelName ?? "None")
            Button("Import .litertlm model") { isImporting = true }
            if let name = service.modelName {
                LabeledContent("Model", value: name)
            }
            if !service.status.isEmpty {
                Text(service.status).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var prewarmSection: some View {
        Section("Engine") {
            LabeledContent("Backend", value: "GPU (Metal)")
            LabeledContent("Engine ready", value: harness.engineReady ? "yes" : "no")
            if let p = harness.prewarmLatencyMs {
                LabeledContent("Prewarm", value: "\(p) ms")
            }
            Button(harness.engineReady ? "Engine already ready" : "Prewarm engine") {
                Task { await harness.prewarm(service: service) }
            }
            .disabled(harness.isPrewarming || harness.engineReady)
        }
    }

    private var feasibilitySection: some View {
        Section("Phase 0.5 sweep") {
            Picker("Load", selection: $harness.loadKind) {
                ForEach(LoadKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            Stepper("Runs per seam: \(harness.runsPerSeam)", value: $harness.runsPerSeam, in: 5...40, step: 5)
            LabeledContent("Seams", value: "\(SeamKind.allCases.count) (resolveIntent / openQ / supplement / polish)")
            if harness.isRunning {
                ProgressView(value: harness.progress) {
                    Text(harness.status).font(.footnote)
                }
            }
            Button(harness.isRunning ? "Running…" : "Run go/no-go sweep") {
                Task { await harness.runSweep(service: service) }
            }
            .disabled(harness.isRunning || !harness.engineReady)
        }
    }

    private var reportSection: some View {
        Group {
            if let result = harness.result {
                Section("Go / no-go") {
                    recommendationBadge(result.report.recommendation)
                    LabeledContent("Backend", value: result.backendName)
                    LabeledContent("Load", value: result.loadKind.displayName)
                    if let p = result.prewarmLatencyMs {
                        LabeledContent("Prewarm", value: "\(p) ms")
                    }
                }
                Section("Per-seam verdict") {
                    ForEach(result.report.seamVerdicts, id: \.seam.rawValue) { verdict in
                        seamVerdictRow(verdict)
                    }
                }
                Section("Memory") {
                    if let peak = result.report.memory.peakPhysFootprintBytes {
                        LabeledContent("Peak phys_footprint", value: ByteCountFormatter.string(fromByteCount: Int64(peak), countStyle: .memory))
                    }
                    if let limit = result.report.memory.jetsamLimitBytes {
                        LabeledContent("Jetsam limit (observed)", value: ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .memory))
                    }
                    LabeledContent("Peak thermal", value: result.report.memory.peakThermalState.displayName)
                    LabeledContent("Within ceiling", value: result.report.memory.withinCeiling ? "yes" : "no")
                    ForEach(result.report.memory.notes, id: \.self) { Text("• \($0)").font(.footnote) }
                }
                Section("Export") {
                    Button("Copy CSV to clipboard") {
                        harness.copyCsv(result: result)
                    }
                    ShareLink(item: harness.csvShareItem(result: result), preview: SharePreview("phase05-feasibility.csv"))
                }
            }
        }
    }

    // MARK: Row builders

    private func recommendationBadge(_ rec: GoNoGoReport.Recommendation) -> some View {
        let (label, color): (String, Color) = {
            switch rec {
            case .go: return ("GO", .green)
            case .goWithCaveats: return ("GO WITH CAVEATS", .yellow)
            case .noGo: return ("NO-GO", .red)
            }
        }()
        return Text(label)
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(color, in: Capsule())
    }

    private func seamVerdictRow(_ verdict: GoNoGoReport.SeamVerdict) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verdict.seam.rawValue).fontWeight(.medium)
                Spacer()
                Text(verdict.pass ? "pass" : "fail")
                    .foregroundStyle(verdict.pass ? .green : .red)
            }
            HStack {
                if let p50 = verdict.stats.stats.p50Ms { Text("p50 \(p50)ms") }
                if let p95 = verdict.stats.stats.p95Ms { Text("p95 \(p95)ms") }
                Spacer()
                Text("budget \(verdict.stats.config.budgetMs)ms / gate \(verdict.stats.config.p95GateMs)ms")
            }
            .font(.footnote).foregroundStyle(.secondary)
            ForEach(verdict.notes, id: \.self) { Text("• \($0)").font(.caption).foregroundStyle(.secondary) }
        }
    }
}
