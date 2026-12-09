#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// A small labelled pill with a status dot.
struct StatusChip: View {
    let label: String
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 8, height: 8)
            Text(label)
                .faLabel()
                .foregroundStyle(FAColor.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(tint.opacity(0.18))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.5), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }
}

/// What the camera is contributing right now.
///
/// Android's equivalent chip reports the network transport, which iOS does not
/// have -- everything runs on the device. The slot is worth keeping, though: the
/// question a rescuer actually has at this point in the screen is whether the
/// phone can see them, and until now nothing answered it. `visionReady` is the
/// difference between numbers worth trusting and a camera pointed at a ceiling.
struct PerceptionChip: View {
    let cameraRunning: Bool
    let metrics: CprLiveMetrics?

    var body: some View {
        StatusChip(label: label, tint: tint)
    }

    private var label: String {
        guard cameraRunning else { return "未开摄像头" }
        guard let metrics else { return "启动中" }
        return metrics.visionReady ? "实时识别" : "仅采集"
    }

    private var tint: Color {
        guard cameraRunning else { return FAColor.textTertiary }
        guard let metrics else { return FAColor.info }
        return metrics.visionReady ? FAColor.progress : FAColor.warning
    }
}
#endif
