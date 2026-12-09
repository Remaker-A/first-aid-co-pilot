#if os(iOS)
import SwiftUI

/// The supporting line under the instruction, with a pulse while the coach speaks.
///
/// Keeps its height whether or not it has text: this screen's contract is that
/// nothing moves, and a strip that collapses when a turn carries no secondary
/// copy would shift the instruction above it.
struct ResponseStrip: View {
    let text: String
    let speaking: Bool

    var body: some View {
        HStack(spacing: FASpace.item) {
            if speaking { SpeakingIndicator() }

            Text(text)
                .faBody()
                .foregroundStyle(FAColor.textPrimary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(FASpace.item)
        .frame(minHeight: 64)
        .faCard()
        .opacity(text.isEmpty ? 0 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(speaking ? "正在播报：\(text)" : text)
        .accessibilityHidden(text.isEmpty)
    }
}

/// A slow pulse that means "audio is playing".
///
/// Answers a question the rescuer cannot otherwise answer in a noisy street:
/// whether the phone is speaking at all, or whether they simply cannot hear it.
private struct SpeakingIndicator: View {
    @State private var loud = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(FAColor.progress)
            .frame(width: 12, height: 12)
            .opacity(loud ? 1.0 : 0.35)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.65).repeatForever(autoreverses: true),
                value: loud
            )
            .onAppear { loud = true }
    }
}
#endif
