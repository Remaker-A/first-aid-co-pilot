#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// The L3 clarification: "I did not catch that, and here are the words that work."
///
/// Rendered **alongside** the instruction rather than in place of it, which is the
/// whole reason `clarifyPrompt` is published separately from `LiveUiState` instead
/// of folded into it. Replacing the instruction would cost the rescuer the step
/// they are on in order to tell them the microphone missed a word -- a bad trade
/// at any stage and a dangerous one at S7.
///
/// Amber, not red. A missed word is not an emergency inside the emergency, and
/// `critical` here would compete with the compression corrections, which are the
/// only thing on this screen that should ever be red.
struct ClarifyStrip: View {
    let prompt: ClarifyPrompter.Prompt
    /// Tapping the offered button. Only ever non-nil once the miss streak has
    /// escalated -- see `ClarifyPrompter.decide`.
    let onTapButton: (RescuerButton) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: FASpace.tight) {
            HStack(alignment: .firstTextBaseline, spacing: FASpace.tight) {
                Image(systemName: "ear.trianglebadge.exclamationmark")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(FAColor.warning)

                Text(prompt.text)
                    .faTitle()
                    .foregroundStyle(FAColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !prompt.secondary.isEmpty {
                Text(prompt.secondary)
                    .faBody()
                    .foregroundStyle(FAColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // The escalation. After two misses the correct next move is the
            // rescuer's hands, not their voice, so the button they were told to
            // press is put directly under the sentence telling them to press it --
            // rather than leaving them to find it in the dock.
            if let button = prompt.button {
                PrimaryActionButton(
                    label: prompt.buttonLabel ?? "确认",
                    tint: FAColor.warning
                ) {
                    onTapButton(button)
                }
            }
        }
        .padding(FASpace.item)
        .frame(maxWidth: .infinity, alignment: .leading)
        .faCard(fill: FAColor.scrimSoft, stroke: FAColor.warning, lineWidth: 2)
        .accessibilityElement(children: .contain)
        // Spoken by the coach as well, so VoiceOver would otherwise say it twice
        // over the top of the synthesiser. The label names the affordance; the
        // sentence itself is already audible.
        .accessibilityLabel(
            prompt.isTapGuidance ? "没听清，请点击按钮：\(prompt.buttonLabel ?? "")" : "没听清，换个说法"
        )
    }
}
#endif
