#if os(iOS)
import SwiftUI

/// Covers the screen while the on-device model loads.
///
/// Only ever seen in an `--nlu` build. There, `GemmaNLUEngine.prewarm()` loads a
/// multi-gigabyte model and can take tens of seconds, during which the coach
/// screen was previously fully interactive and completely inert -- taps landed,
/// nothing happened, and there was no way to tell a loading app from a hung one.
/// Android puts a blocking overlay here for the same reason.
///
/// Indeterminate rather than a progress bar: `prewarm()` is a single `await` with
/// no reporting, and a fake bar that jumps 0 → 100 tells the rescuer less than an
/// honest spinner.
/// `public` because the app target mounts it: the prewarm it covers is kicked off
/// from `ContentView`, which is where `GemmaNluSetup` lives. Every other view in
/// this directory is internal and reached only through `CoachRootView`.
public struct PrewarmOverlay: View {

    public init() {}

    public var body: some View {
        ZStack {
            FAColor.background.opacity(0.94).ignoresSafeArea()

            VStack(spacing: FASpace.section) {
                ProgressView()
                    .controlSize(.large)
                    .tint(FAColor.progress)

                Text("正在加载离线模型")
                    .faTitle()
                    .foregroundStyle(FAColor.textPrimary)

                // The wait is long enough that a rescuer would otherwise assume
                // the app is broken and force-quit it -- which restarts the load.
                Text("首次启动需要几十秒，完成后全程离线可用。\n请不要退出。")
                    .faBody()
                    .foregroundStyle(FAColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(FASpace.screen)
            .frame(maxWidth: .infinity)
            .faCard(fill: FAColor.surface)
            .padding(.horizontal, FASpace.screen)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("正在加载离线模型，请不要退出")
    }
}
#endif
