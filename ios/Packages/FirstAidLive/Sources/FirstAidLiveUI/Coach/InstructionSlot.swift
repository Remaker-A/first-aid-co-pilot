#if os(iOS)
import SwiftUI

/// The current instruction, in a slot that does not move.
///
/// Two rules, both learned from the Android layout:
///
/// - **Shrink before truncating.** A clinical instruction cut off mid-sentence is
///   worse than a smaller one. `minimumScaleFactor` gets three lines' worth of
///   text down to a readable size before `lineLimit` ever bites.
/// - **The frame is fixed and the text is centred in every mode.** Android
///   left-aligns the coach layout and centres the other two, and uses
///   `SpaceBetween`, so the instruction slides up and down as supporting content
///   arrives and jumps left to right when the attention mode changes. A rescuer
///   looking up from the patient has to re-find it every time. Here it is always
///   in the same place.
struct InstructionSlot: View {
    enum Scale {
        case displayHero
        case headline
    }

    let text: String
    let scale: Scale
    /// Shown when the engine has not said anything yet.
    var placeholder: String = "准备就绪"

    private var shown: String { text.isEmpty ? placeholder : text }

    var body: some View {
        Group {
            switch scale {
            case .displayHero:
                Text(shown).faDisplayHero()
            case .headline:
                Text(shown).faHeadline()
            }
        }
        .foregroundStyle(text.isEmpty ? FAColor.textTertiary : FAColor.textPrimary)
        .multilineTextAlignment(.center)
        .lineLimit(3)
        .minimumScaleFactor(0.6)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .center)
        // Tells VoiceOver to re-announce when this changes without the rescuer
        // having to move focus -- the whole screen is driven by the engine, not
        // by taps, so nothing else would prompt a read.
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityLabel(shown)
    }

    /// Reserved height, so arriving supporting content pushes nothing around.
    private var minHeight: CGFloat {
        switch scale {
        case .displayHero: return 160
        case .headline: return 110
        }
    }
}
#endif
