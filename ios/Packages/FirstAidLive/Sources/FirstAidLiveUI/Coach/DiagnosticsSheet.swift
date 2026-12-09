#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// The run log, plus the state of the two inputs that fail silently.
///
/// The previous screen kept this in a `DisclosureGroup` at the bottom; the
/// rebuild dropped it, which took every camera and recogniser diagnostic off the
/// device with it. `CprPoseCamera.start()` reports a configuration failure
/// through `onDiagnostic` and nowhere else, so with no log UI the symptom on
/// device was a camera toggle that did nothing and explained nothing.
///
/// Behind a long press on the status bar rather than a visible control: it is a
/// developer surface, and a rescuer has no reason to reach it -- but it has to be
/// reachable on a real phone, where there is no console.
struct DiagnosticsSheet: View {
    @ObservedObject var vm: LiveSessionViewModel
    @ObservedObject var metrics: CprMetricsSource
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("输入状态") {
                    row("摄像头", vm.cameraRunning ? "运行中" : "未开")
                    row("摄像头问题", vm.cameraProblem ?? "无")
                    row("麦克风", String(describing: vm.ui.micState))
                    row("语音轮次", vm.ui.voiceTurnPhase.rawValue)
                    row("麦克风问题", vm.micProblem ?? "无")
                    row("识别中文本", vm.ui.partialTranscript.isEmpty ? "（空）" : vm.ui.partialTranscript)
                }

                // The three questions a silent microphone raises, answered
                // separately, because they have different fixes: is there a
                // recogniser at all, is audio reaching it, and is it running
                // offline. Without this the sheet showed 「聆听中」 and stopped.
                Section("语音链路") {
                    if let d = vm.speechDiagnostics {
                        row("识别引擎", d.onDevice ? "本机离线" : "服务器")
                        row("播报静音中", d.mutedForPlayback ? "是（不喂音频）" : "否")
                        row("已喂入音频块", String(d.buffersAppended))
                        row("静音丢弃块", String(d.buffersDroppedWhileMuted))
                        row("最近音量峰值", String(format: "%.3f", d.peak))
                        row("最近 RMS", String(format: "%.4f", d.rms))
                        row("累计音频", "\(d.appendedAudioMs)ms")
                        row("本轮音频", "\(d.currentTurnAudioMs)ms")
                        row("环境噪声 RMS", String(format: "%.4f", d.noiseFloorRms))
                        row(
                            "尾随静音",
                            d.lastActivityToEndpointMs.map { "\($0)ms" } ?? "尚未触发端点"
                        )
                    } else {
                        Text("此构建未接入语音识别").foregroundStyle(.secondary)
                    }
                }

                Section("视觉指标") {
                    if let m = metrics.metrics {
                        row("vision_ready", m.visionReady ? "true" : "false")
                        row("频率", m.rateBpm.map { String(format: "%.1f", $0) } ?? "nil")
                        row("手位", m.handPosition.map(\.rawValue) ?? "nil")
                        row("手臂伸直", m.armStraight.map { $0 ? "true" : "false" } ?? "nil")
                        row("质量分", m.qualityScore.map(String.init) ?? "nil")
                        row("累计按压", String(m.totalCompressions))
                    } else {
                        Text("尚无任何一帧读数").foregroundStyle(.secondary)
                    }
                }

                Section("阶段") {
                    row("stage", vm.ui.stage.rawValue)
                    row("overlay", vm.ui.visualOverlayMode ?? "nil")
                    row("banner", vm.ui.banner)
                    row("兜底", vm.ui.isFallback ? (vm.ui.fallbackReason ?? "true") : "否")
                }

                Section("Gemma") {
                    row("模型", vm.gemmaModelName)
                    row("运行状态", vm.gemmaRuntimeBadgeState.rawValue)
                    row("backend", vm.gemmaBackend ?? "-")
                    row("预热", vm.gemmaPrewarmMs.map { "\($0)ms" } ?? "-")
                    row("thermal", vm.gemmaThermalState)
                    row("fallback reason", vm.gemmaFallbackReason ?? "-")
                    if let latest = vm.gemmaActivity.first {
                        row("最近 seam", latest.kind.rawValue)
                        row("最近状态", latest.status.rawValue)
                        row("耗时", latest.latencyMs.map { "\($0)ms" } ?? "-")
                        row("标签", latest.label ?? "-")
                        row("disposition", latest.disposition?.rawValue ?? "-")
                        row("guard reason", latest.reason ?? "-")
                    } else {
                        row("最近 seam", "-")
                    }
                    let counts = vm.gemmaActivityCounts
                    row(
                        "累计计数",
                        "started=\(counts.started) accepted=\(counts.accepted) "
                            + "confirmed=\(counts.confirmed) rejected=\(counts.rejected) "
                            + "fallback=\(counts.fallback)"
                    )
                }

                Section("Gemma 最近事件（新→旧）") {
                    if vm.gemmaActivity.isEmpty {
                        Text("（空）").foregroundStyle(.secondary)
                    } else {
                        ForEach(vm.gemmaActivity) { event in
                            Text(gemmaEventLine(event))
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }

                Section("运行日志（新→旧）") {
                    if vm.log.isEmpty {
                        Text("（空）").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(vm.log.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: exportText) { Image(systemName: "square.and.arrow.up") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: FASpace.item)
            Text(value)
                .font(.caption.monospaced())
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    /// So a tester can get the log off the phone without a cable.
    private var exportText: String {
        let counts = vm.gemmaActivityCounts
        let events = vm.gemmaActivity.map(gemmaEventLine).joined(separator: "\n")
        return """
        stage=\(vm.ui.stage.rawValue) overlay=\(vm.ui.visualOverlayMode ?? "nil")
        camera=\(vm.cameraRunning) problem=\(vm.cameraProblem ?? "-")
        mic=\(vm.ui.micState) voiceTurn=\(vm.ui.voiceTurnPhase.rawValue) problem=\(vm.micProblem ?? "-")

        [Gemma]
        model=\(vm.gemmaModelName) state=\(vm.gemmaRuntimeBadgeState.rawValue) backend=\(vm.gemmaBackend ?? "-") prewarm_ms=\(vm.gemmaPrewarmMs.map(String.init) ?? "-") thermal=\(vm.gemmaThermalState)
        fallback_reason=\(vm.gemmaFallbackReason ?? "-")
        counts started=\(counts.started) accepted=\(counts.accepted) confirmed=\(counts.confirmed) rejected=\(counts.rejected) fallback=\(counts.fallback)
        \(events)

        \(vm.log.joined(separator: "\n"))
        """
    }

    private func gemmaEventLine(_ event: GemmaActivityEvent) -> String {
        [
            String(event.timestampMs),
            event.kind.rawValue,
            event.stage?.rawValue ?? "-",
            event.status.rawValue,
            "latency=\(event.latencyMs.map(String.init) ?? "-")",
            "label=\(event.label ?? "-")",
            "disposition=\(event.disposition?.rawValue ?? "-")",
            "reason=\(event.reason ?? "-")",
        ].joined(separator: " | ")
    }
}
#endif
