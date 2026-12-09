#if os(iOS)
import SwiftUI

/// Surfaces a microphone or camera problem, over everything else.
///
/// Attached with `.overlay(alignment: .top)` on the outermost modifier rather
/// than as another layer inside the content `ZStack`. In Compose the z-order is
/// declaration order, so Android's error banner sits wherever it happens to be
/// written and a layer added later can bury it. Hanging this off the outside
/// means no future layer can.
struct ErrorBannerHost: View {
    @ObservedObject var vm: LiveSessionViewModel

    private var message: String? {
        vm.micProblem ?? vm.cameraProblem
    }

    var body: some View {
        if let message {
            HStack(alignment: .top, spacing: FASpace.tight) {
                Circle()
                    .fill(FAColor.critical)
                    .frame(width: 8, height: 8)
                    .padding(.top, 7)

                Text(message)
                    .faBody()
                    .foregroundStyle(FAColor.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    vm.dismissProblems()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(FAColor.textSecondary)
                        // The glyph is small; the target is not. A rescuer with
                        // adrenaline shakes gets the full 56pt either way.
                        .frame(width: FASize.minTouch, height: FASize.minTouch)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("关闭提示")
            }
            .padding(.leading, FASpace.item)
            .padding(.vertical, FASpace.tight)
            .faCard(
                fill: FAColor.critical.opacity(0.18),
                stroke: FAColor.critical,
                radius: FARadius.chip
            )
            .padding(.horizontal, FASpace.item)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }
}
#endif
