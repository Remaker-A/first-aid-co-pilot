import Foundation
import SwiftUI
import UIKit
import GemmaRunnerCore

// MARK: - FeasibilityHarnessViewModel

/// The view-model backing the Phase 0.5 feasibility UI. Owns the
/// `FeasibilityEngine`, `SystemLoadHarness`, and `SystemMemoryProbe`, and
/// drives a `FeasibilityCoordinator` run. `@MainActor` because it surfaces
/// `@Published` state to SwiftUI.
@MainActor
final class FeasibilityHarnessViewModel: ObservableObject {

    @Published var loadKind: LoadKind = .all
    @Published var runsPerSeam: Int = 20
    @Published private(set) var engineReady = false
    @Published private(set) var isPrewarming = false
    @Published private(set) var isRunning = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var status = "Prewarm the engine to begin."
    @Published private(set) var prewarmLatencyMs: Int?
    @Published private(set) var result: FeasibilityRunResult?

    private var engine: FeasibilityEngine?
    private var coordinator: FeasibilityCoordinator?

    // MARK: Prewarm

    func prewarm(service: GemmaInferenceService) async {
        isPrewarming = true
        status = "Prewarming engine (GPU)…"
        let engine = ensureEngine(service: service)
        await engine.prewarm(backend: .gpu)
        engineReady = engine.isReady
        prewarmLatencyMs = engine.prewarmLatencyMs
        status = engine.isReady ? "Engine ready." : "Prewarm failed."
        isPrewarming = false
    }

    // MARK: Run sweep

    func runSweep(service: GemmaInferenceService) async {
        guard engineReady else { return }
        let engine = ensureEngine(service: service)
        let load = SystemLoadHarness()
        let probe = SystemMemoryProbe()
        let coordinator = FeasibilityCoordinator(
            engine: engine, loadHarness: load, memoryProbe: probe
        )
        self.coordinator = coordinator
        var config = FeasibilityRunConfig()
        config.loadKind = loadKind
        config.runsPerSeam = runsPerSeam

        // Mirror the coordinator's published state into ours for the UI.
        let observer = Task { @MainActor [weak self, weak coordinator] in
            guard let self, let coordinator else { return }
            while !Task.isCancelled {
                self.isRunning = coordinator.isRunning
                self.progress = coordinator.progress
                self.status = coordinator.status
                self.result = coordinator.result
                if !coordinator.isRunning { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            self.result = coordinator.result
            self.status = coordinator.status
        }
        await coordinator.run(config: config)
        // Deterministic final mirror. The observer above copies coordinator
        // state every 200ms, but `observer.cancel()` can preempt its final
        // post-loop copy — leaving `self.result` nil even though the coordinator
        // finished and set its own `result`. The autorun path reads
        // `harness.result` immediately after this returns, so copy directly here
        // rather than relying on the observer's timing.
        self.result = coordinator.result
        self.status = coordinator.status
        observer.cancel()
        isRunning = false
    }

    // MARK: CSV export

    func copyCsv(result: FeasibilityRunResult) {
        let csv = GoNoGoCsvExporter.fullBundle(result)
        UIPasteboard.general.string = csv
        status = "CSV copied to clipboard."
    }

    func csvShareItem(result: FeasibilityRunResult) -> URL {
        let csv = GoNoGoCsvExporter.fullBundle(result)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("phase05-feasibility-\(Int(Date().timeIntervalSince1970)).csv")
        try? csv.data(using: .utf8)?.write(to: url)
        return url
    }

    // MARK: Engine lazy init

    private func ensureEngine(service: GemmaInferenceService) -> FeasibilityEngine {
        if let engine { return engine }
        let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first!
        let modelStore = ModelStore(
            applicationSupportDirectory: applicationSupport,
            bundledModelURL: Bundle.main.url(forResource: "gemma-4-E2B-it", withExtension: "litertlm")
        )
        let cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let engine = FeasibilityEngine(modelStore: modelStore, cacheDirectory: cacheDirectory)
        self.engine = engine
        return engine
    }
}
