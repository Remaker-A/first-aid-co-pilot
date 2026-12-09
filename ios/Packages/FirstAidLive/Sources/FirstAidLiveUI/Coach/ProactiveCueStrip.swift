#if os(iOS)
import SwiftUI

/// A deliberately subordinate, time-limited companion cue.
///
/// It lives in the CPR body's normal vertical layout immediately below the
/// reducer-owned instruction. It is not an overlay, so it cannot cover the
/// correction card, AED controls, dialling sheet, or metronome.
struct ProactiveCueStrip: View {
    let text: String
    let gemma: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: FASpace.item) {
            Image(systemName: "waveform")
                .font(.caption.weight(.semibold))
                .foregroundStyle(FAColor.progress)
                .accessibilityHidden(true)
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(FAColor.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if gemma {
                Text("Gemma · 本地")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(FAColor.progress)
            }
        }
        .padding(.horizontal, FASpace.item)
        .padding(.vertical, FASpace.tight)
        .background(FAColor.surface.opacity(0.82), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("辅助提示：\(text)")
    }
}
#endif
