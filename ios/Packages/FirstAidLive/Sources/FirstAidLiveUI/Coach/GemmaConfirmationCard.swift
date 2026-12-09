#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// Explicit approval for a safety-sensitive Gemma reading. It is deliberately
/// secondary to the reducer-owned instruction and never substitutes for it.
struct GemmaConfirmationCard: View {
    let pending: PendingGemmaConfirmation
    let onConfirm: () -> Void
    let onReject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: FASpace.item) {
            HStack(spacing: FASpace.tight) {
                Image(systemName: "sparkles")
                    .foregroundStyle(FAColor.progress)
                Text("Gemma 本地理解")
                    .faLabel()
                    .foregroundStyle(FAColor.textSecondary)
                Spacer(minLength: 0)
                Text("需要确认")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(FAColor.warning)
            }

            Text(pending.prompt)
                .faBody()
                .foregroundStyle(FAColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: FASpace.item) {
                Button("确认", action: onConfirm)
                    .buttonStyle(GemmaConfirmationButtonStyle(
                        foreground: FAColor.onAccent,
                        background: FAColor.progress
                    ))
                Button("不是", role: .cancel, action: onReject)
                    .buttonStyle(GemmaConfirmationButtonStyle(
                        foreground: FAColor.textPrimary,
                        background: FAColor.surface
                    ))
            }
        }
        .padding(FASpace.item)
        .faCard(fill: FAColor.surface, radius: FARadius.card)
        .accessibilityElement(children: .contain)
    }
}

private struct GemmaConfirmationButtonStyle: ButtonStyle {
    let foreground: Color
    let background: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.bold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity)
            .frame(minHeight: FASize.minTouch)
            .background(background.opacity(configuration.isPressed ? 0.72 : 1))
            .clipShape(RoundedRectangle(cornerRadius: FARadius.button, style: .continuous))
    }
}
#endif
