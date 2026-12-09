#if os(iOS)
import FirstAidDomain
import SwiftUI

/// The ten-second breathing check, as a ring that drains.
///
/// The number alone is not enough: "look for no more than ten seconds" is a
/// clinical limit, and a rescuer staring at a chest needs to see the budget
/// running out in their peripheral vision without reading a digit.
///
/// Sweeps continuously rather than stepping. Android redraws the arc once a
/// second, so it jumps 36° at a time and reads as a stutter.
struct BreathingCountdownRing: View {
    let secondsTotal: Int
    /// Restarts the count when it changes. The stage is the natural key: leaving
    /// S3 and coming back should be a fresh ten seconds, not a resumed one.
    let resetKey: AgentStage

    @State private var secondsLeft: Int = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ratio: Double {
        guard secondsTotal > 0 else { return 0 }
        return Double(max(0, min(secondsLeft, secondsTotal))) / Double(secondsTotal)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(FAColor.surfaceVariant, lineWidth: FASize.railBar)

            Circle()
                .trim(from: 0, to: ratio)
                .stroke(
                    tint,
                    style: StrokeStyle(lineWidth: FASize.railBar, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .linear(duration: 1), value: secondsLeft)

            VStack(spacing: 0) {
                Text(String(max(0, secondsLeft)))
                    .faMetric()
                    .foregroundStyle(tint)
                    .monospacedDigit()
                Text("观察呼吸")
                    .faLabel()
                    .foregroundStyle(FAColor.textSecondary)
            }
        }
        .frame(width: 190, height: 190)
        .task(id: resetKey) {
            secondsLeft = secondsTotal
            while secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                secondsLeft -= 1
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("观察呼吸倒计时")
        .accessibilityValue("还剩 \(max(0, secondsLeft)) 秒")
    }

    /// Green while there is time, amber as it runs short, red at the end.
    private var tint: Color {
        if ratio >= 0.5 { return FAColor.progress }
        if ratio >= 0.2 { return FAColor.warning }
        return FAColor.critical
    }
}
#endif
