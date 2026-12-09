#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// Floating status chrome: what the phone can see, where the protocol is, and
/// how long this has been going on.
///
/// Pinned by `safeAreaInset` rather than laid out in the body, so the body's
/// content padding accounts for it automatically. Android hard-codes a 132dp
/// vertical gutter for the same job, which breaks the moment the dock changes
/// height.
struct CoachTopBar: View {
    @ObservedObject var vm: LiveSessionViewModel
    @ObservedObject var metrics: CprMetricsSource

    var body: some View {
        VStack(spacing: FASpace.tight) {
            if vm.gemmaRuntimeEnabled {
                GemmaRuntimeBadge(state: vm.gemmaRuntimeBadgeState)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: FASpace.tight) {
                PerceptionChip(cameraRunning: vm.cameraRunning, metrics: metrics.metrics)
                Spacer(minLength: 0)
                if let since = vm.sessionStartedAt {
                    ElapsedTimeLabel(since: since)
                }
                Text(CoachPresentation.stageLabel(vm.ui.stage))
                    .faLabel()
                    .foregroundStyle(FAColor.textSecondary)
                    .lineLimit(1)
            }
            StageProgressRail(stage: vm.ui.stage)
        }
        .padding(.horizontal, FASpace.item)
        .padding(.vertical, FASpace.tight)
        .faCard(fill: FAColor.scrim, radius: FARadius.chip)
        .padding(.horizontal, FASpace.item)
    }
}

private struct GemmaRuntimeBadge: View {
    let state: GemmaRuntimeBadgeState

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(state == .ruleMode ? FAColor.warning : FAColor.progress)
                .frame(width: 7, height: 7)
            Text("Gemma 4 · 本地 · \(state.rawValue)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(FAColor.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(FAColor.surface.opacity(0.82), in: Capsule())
        .accessibilityLabel("Gemma 4，本地，\(state.rawValue)")
    }
}

/// Time since the session opened.
///
/// `Text(_:style:.timer)` is driven by the system, so this ticks without a
/// `Timer`, without an `ObservableObject`, and without re-evaluating the view
/// tree once a second -- which matters on a screen that is also rendering a
/// camera feed and a 110bpm pulse.
struct ElapsedTimeLabel: View {
    let since: Date

    var body: some View {
        Text(since, style: .timer)
            .faLabel()
            .monospacedDigit()
            .foregroundStyle(FAColor.textTertiary)
            .accessibilityLabel("已经过时间")
    }
}
#endif
