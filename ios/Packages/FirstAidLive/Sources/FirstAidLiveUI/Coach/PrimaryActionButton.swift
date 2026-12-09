#if os(iOS)
import SwiftUI

/// The full-width tap that moves the rescue forward.
///
/// Dark ink on the fill, never white. White on `progress` measures 3.3:1 and
/// fails AA; `onAccent` measures 8.9:1. This is the button a rescuer hits in
/// direct sunlight with the phone on the ground.
struct PrimaryActionButton: View {
    let label: String
    var tint: Color = FAColor.progress
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .faTitle()
                .foregroundStyle(FAColor.onAccent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .frame(height: FASize.primaryControl)
        }
        .background(tint)
        .clipShape(RoundedRectangle(cornerRadius: FARadius.button, style: .continuous))
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
    }
}

/// A quiet bordered control, for branches that exist only if something happened
/// in the room.
///
/// The weight difference is a safety property, not styling -- see
/// `SupplementaryActions.Prominence`. Rendering 「AED 到了」 as large as
/// 「继续按压」 is what produced the S7 ⇄ S8 ping-pong in the field.
struct SecondaryActionButton: View {
    let label: String
    var tint: Color = FAColor.textSecondary
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .faLabel()
                .foregroundStyle(tint)
                .lineLimit(1)
                // Shrinks rather than eliding: these labels name the branch they
                // take, and 「急救员到…」 is not a control anyone will trust.
                .minimumScaleFactor(0.75)
                .padding(.horizontal, FASpace.item)
                .frame(height: FASize.minTouch)
        }
        .overlay(
            RoundedRectangle(cornerRadius: FARadius.button, style: .continuous)
                .strokeBorder(FAColor.cardStroke, lineWidth: 1)
        )
        .accessibilityLabel(label)
    }
}
#endif
