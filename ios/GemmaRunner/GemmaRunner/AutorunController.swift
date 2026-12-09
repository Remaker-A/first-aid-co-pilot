import Foundation
import OSLog
import UIKit
import GemmaRunnerCore

// MARK: - AutorunController

/// Drives the Phase 0.5 harness from launch arguments so the whole measurement
/// can be run from the Mac with
/// `xcrun devicectl device process launch --device <id> com.firstaidcopilot.gemmarunner --<flag>`
/// with no screen interaction.
///
/// Two stages, deliberately separable:
///
/// - `--autorun-prewarm` — load the 2.4GB model and stop. This alone answers the
///   decisive question (does LiteRT-LM mmap the weights, or go resident and get
///   jetsam-killed?) and costs seconds instead of minutes. Touches no camera or
///   microphone, so it cannot be confounded by a TCC prompt.
/// - `--autorun-sweep` — the full latency/determinism/memory sweep under load.
///   Only worth running once prewarm has been shown to survive.
///
/// **Everything is logged via OSLog as it happens.** If the app is jetsam-killed
/// the results file is never written, so the log is the only surviving evidence
/// of how far we got and what the footprint was at the time. Each milestone is
/// emitted at the moment it occurs, never batched.
@MainActor
final class AutorunController {

    static let prewarmFlag = "--autorun-prewarm"
    static let sweepFlag = "--autorun-sweep"
    /// `--load=none|camera|audio|gpuBurn|all`
    static let loadFlagPrefix = "--load="
    /// `--runs=<n>`
    static let runsFlagPrefix = "--runs="

    private let logger = Logger(subsystem: "com.firstaidcopilot.gemmarunner", category: "Autorun")

    private let arguments: [String]
    private let harness: FeasibilityHarnessViewModel
    private let service: GemmaInferenceService
    private let memoryProbe: MemoryProbing

    init(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        harness: FeasibilityHarnessViewModel,
        service: GemmaInferenceService,
        memoryProbe: MemoryProbing = SystemMemoryProbe()
    ) {
        self.arguments = arguments
        self.harness = harness
        self.service = service
        self.memoryProbe = memoryProbe
    }

    var isAutorunRequested: Bool {
        arguments.contains(Self.prewarmFlag) || arguments.contains(Self.sweepFlag)
    }

    // MARK: Entry point

    func runIfRequested() async {
        guard isAutorunRequested else { return }
        // Keep the screen awake: a locked screen can suspend the app mid-run and
        // corrupt the timing data (and looks identical to a hang from the Mac).
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }

        // Reset the load-progress side-channel journal so a stale file from a
        // prior run cannot masquerade as this run's progress.
        LoadProgress.reset()

        logBanner()

        await runPrewarmStage()

        guard harness.engineReady else {
            logger.error("AUTORUN_RESULT stage=prewarm outcome=FAILED — engine not ready, aborting before sweep")
            emit("AUTORUN_DONE stage=prewarm outcome=failed")
            return
        }

        if arguments.contains(Self.sweepFlag) {
            await runSweepStage()
        } else {
            emit("AUTORUN_DONE stage=prewarm outcome=ok (sweep not requested)")
        }
    }

    // MARK: Stage 1 — prewarm (the decisive jetsam test)

    private func runPrewarmStage() async {
        let before = memoryProbe.sample(nowMs: nowMs(), thermalState: currentThermal())
        emit("PREWARM_BEGIN phys_footprint=\(before.physFootprintBytes) limit_remaining=\(before.limitBytesRemaining.map(String.init) ?? "unknown") thermal=\(before.thermalState.displayName)")

        let started = nowMs()
        await harness.prewarm(service: service)
        let elapsed = nowMs() - started

        let after = memoryProbe.sample(nowMs: nowMs(), thermalState: currentThermal())
        let delta = after.physFootprintBytes - before.physFootprintBytes

        if harness.engineReady {
            // The number that decides mmap-vs-resident: if the 2.4GB model were
            // read into dirty pages, this delta would be ~2.4GB and we would very
            // likely never reach this line at all.
            emit("PREWARM_OK latency_ms=\(elapsed) phys_footprint=\(after.physFootprintBytes) delta_bytes=\(delta) delta_human=\(human(delta)) limit_remaining=\(after.limitBytesRemaining.map(String.init) ?? "unknown") thermal=\(after.thermalState.displayName)")
            emit("PREWARM_VERDICT \(mmapVerdict(deltaBytes: delta))")
        } else {
            emit("PREWARM_FAILED latency_ms=\(elapsed) status=\(harness.status) phys_footprint=\(after.physFootprintBytes) delta_bytes=\(delta)")
        }
    }

    /// Interpret the footprint delta across model load.
    ///
    /// A 2.4GB model that is memory-mapped costs only the pages actually touched
    /// during init (typically well under a few hundred MB); one that is read into
    /// anonymous memory costs the whole file. The gap between those two outcomes is
    /// large enough that a coarse threshold is sufficient and honest.
    private func mmapVerdict(deltaBytes: Int) -> String {
        let modelBytes = 2_588_147_712
        let ratio = Double(deltaBytes) / Double(modelBytes)
        if deltaBytes < 600_000_000 {
            return "likely_mmap delta_is_\(pct(ratio))_of_model — weights appear clean/evictable, survives without increased-memory-limit"
        } else if deltaBytes < 1_400_000_000 {
            return "partial_resident delta_is_\(pct(ratio))_of_model — meaningful dirty component, headroom is thin on a free-team build"
        } else {
            return "likely_resident delta_is_\(pct(ratio))_of_model — weights appear dirty; increased-memory-limit (paid team) is a hard prerequisite"
        }
    }

    // MARK: Stage 2 — full sweep

    private func runSweepStage() async {
        if let load = parsedLoad() { harness.loadKind = load }
        if let runs = parsedRuns() { harness.runsPerSeam = runs }

        emit("SWEEP_BEGIN load=\(harness.loadKind.rawValue) runs_per_seam=\(harness.runsPerSeam)")

        // The camera/microphone load paths require TCC authorization. On a device
        // that has never granted it, the first access raises a modal prompt with
        // nobody there to answer it — the load would silently never start and the
        // "under load" numbers would be a lie. Pre-authorize and report honestly.
        if harness.loadKind.needsCameraAuthorization || harness.loadKind.needsMicrophoneAuthorization {
            let granted = await LoadAuthorization.ensure(for: harness.loadKind)
            emit("SWEEP_AUTHORIZATION camera=\(granted.camera) microphone=\(granted.microphone)")
            if !granted.satisfies(harness.loadKind) {
                emit("SWEEP_WARNING requested load '\(harness.loadKind.rawValue)' is NOT fully authorized — the applied load is weaker than reported; treat latency as optimistic")
            }
        }

        await harness.runSweep(service: service)

        guard let result = harness.result else {
            emit("SWEEP_FAILED status=\(harness.status)")
            return
        }

        for verdict in result.report.seamVerdicts {
            emit("SEAM \(verdict.seam.rawValue) pass=\(verdict.pass) caveat=\(verdict.hasCaveat) p50=\(verdict.stats.stats.p50Ms.map(String.init) ?? "n/a") p95=\(verdict.stats.stats.p95Ms.map(String.init) ?? "n/a") budget=\(verdict.stats.config.budgetMs) gate=\(verdict.stats.config.p95GateMs) ok=\(verdict.stats.okRuns)/\(verdict.stats.totalRuns)")
        }
        let mem = result.report.memory
        emit("MEMORY peak_phys=\(mem.peakPhysFootprintBytes.map(String.init) ?? "n/a") limit=\(mem.jetsamLimitBytes.map(String.init) ?? "unknown") peak_thermal=\(mem.peakThermalState.displayName) within_ceiling=\(mem.withinCeiling) thermal_held=\(mem.thermalHeld)")
        emit("RECOMMENDATION \(result.report.recommendation.rawValue)")

        writeResults(result)
        emit("AUTORUN_DONE stage=sweep outcome=\(result.report.recommendation.rawValue)")
    }

    // MARK: Results file

    /// Write the CSV bundle into the app's Documents directory, which is
    /// retrievable from the Mac via
    /// `xcrun devicectl device copy from --domain-type appDataContainer
    ///  --domain-identifier com.firstaidcopilot.gemmarunner --source Documents/<name>`.
    private func writeResults(_ result: FeasibilityRunResult) {
        let csv = GoNoGoCsvExporter.fullBundle(result)
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            emit("RESULTS_WRITE_FAILED no documents directory")
            return
        }
        let url = documents.appendingPathComponent("phase05-feasibility.csv")
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            emit("RESULTS_WRITTEN path=Documents/phase05-feasibility.csv bytes=\(size)")
        } catch {
            emit("RESULTS_WRITE_FAILED \(error.localizedDescription)")
        }
    }

    // MARK: Logging

    /// Emit at `.fault` level. Lower levels can be dropped or deferred by the
    /// unified logging system under memory pressure — precisely the condition we
    /// are trying to observe — so the milestones that matter are logged at a level
    /// that is always persisted and never coalesced away.
    private func emit(_ message: String) {
        logger.fault("PHASE05 \(message, privacy: .public)")
    }

    private func logBanner() {
        let args = arguments.dropFirst().joined(separator: " ")
        emit("AUTORUN_BEGIN args=[\(args)] device=\(UIDevice.current.model) os=\(UIDevice.current.systemVersion)")

        // Report the jetsam ceiling this process is actually subject to, measured
        // rather than inferred. `phys_footprint + limit_bytes_remaining` is the
        // kernel's own view of the budget, so it reflects the real entitlement
        // state of the signed binary — no need to introspect the entitlement blob
        // (and no risk of reporting the wrong signing configuration).
        let s = memoryProbe.sample(nowMs: nowMs(), thermalState: currentThermal())
        if let remaining = s.limitBytesRemaining {
            let ceiling = s.physFootprintBytes + remaining
            emit("AUTORUN_BUDGET measured_jetsam_ceiling=\(ceiling) (\(human(ceiling))) phys_footprint=\(s.physFootprintBytes) limit_remaining=\(remaining)")
        } else {
            emit("AUTORUN_BUDGET measured_jetsam_ceiling=unknown (kernel did not report limit_bytes_remaining) phys_footprint=\(s.physFootprintBytes)")
        }
    }

    // MARK: Helpers

    private func parsedLoad() -> LoadKind? {
        guard let raw = arguments.first(where: { $0.hasPrefix(Self.loadFlagPrefix) })?
            .dropFirst(Self.loadFlagPrefix.count) else { return nil }
        return LoadKind(rawValue: String(raw))
    }

    private func parsedRuns() -> Int? {
        guard let raw = arguments.first(where: { $0.hasPrefix(Self.runsFlagPrefix) })?
            .dropFirst(Self.runsFlagPrefix.count) else { return nil }
        return Int(raw)
    }

    private func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    private func currentThermal() -> ThermalState {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .critical
        }
    }

    private func human(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
            .replacingOccurrences(of: " ", with: "")
    }

    private func pct(_ ratio: Double) -> String {
        "\(Int((ratio * 100).rounded()))%"
    }
}

// MARK: - LoadKind authorization requirements

extension LoadKind {
    var needsCameraAuthorization: Bool { self == .camera || self == .all }
    var needsMicrophoneAuthorization: Bool { self == .audio || self == .all }
}
