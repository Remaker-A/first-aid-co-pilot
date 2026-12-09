#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// The rescue screen's colour tokens, ported value-for-value from Android's
/// `FirstAidColors.kt`.
///
/// Deliberately not SwiftUI semantic colours. Two reasons, and the second is the
/// binding one: the translucent card fills that carry this design lose their
/// contrast entirely when the ground beneath them is light, and the screen has
/// to match Android's so that a demo recorded on one device describes the other.
/// The root view pins `.preferredColorScheme(.dark)` to make that stick.
public enum FAColor {

    // MARK: Surfaces

    public static let background = Color(hex: 0x080D14)
    public static let surface = Color(hex: 0x111A27)
    public static let surfaceVariant = Color(hex: 0x1D2736)
    public static let cardStroke = Color(hex: 0x334155)

    /// Opaque enough to make text legible over a live camera frame.
    public static let scrim = Color(hex: 0x080D14, alpha: 0.90)
    /// For panels that sit on the background rather than on video.
    public static let scrimSoft = Color(hex: 0x0F172A, alpha: 0.60)

    // MARK: Semantic status

    /// Danger, or the one action that stops something.
    public static let critical = Color(hex: 0xFF4D55)
    /// On target, or progress made.
    public static let progress = Color(hex: 0x34C77B)
    /// Adjust something.
    public static let warning = Color(hex: 0xFFB02E)
    /// Neutral but active.
    public static let info = Color(hex: 0x60A5FA)

    // MARK: Text

    public static let textPrimary = Color(hex: 0xF8FAFC)
    public static let textSecondary = Color(hex: 0xD7DEE8)
    public static let textTertiary = Color(hex: 0x8A99AD)

    /// Ink for text sitting on a saturated fill.
    ///
    /// Green buttons must use this, never white: white on `progress` measures
    /// 3.3:1 and fails AA, while this measures 8.9:1. Android made the same call
    /// and it is the reason its primary button reads as dark-on-green.
    public static let onAccent = Color(hex: 0x080D14)

    // MARK: Mode tints

    /// The hue for a `visual_overlay.mode`, matching Android's `CprCoachOverlay`.
    ///
    /// Lives here rather than in `CoachPresentation` because `Color` is a
    /// SwiftUI type and `FirstAidLiveCore` has to keep compiling — and testing —
    /// on macOS with no UI framework at all.
    public static func overlay(_ mode: String?) -> Color {
        switch CoachPresentation.normalizeOverlayMode(mode) {
        case "hand_position_feedback": return Color(hex: 0xFBBF24)
        case "rate_feedback": return Color(hex: 0x38BDF8)
        case "arm_posture_feedback": return Color(hex: 0xF97316)
        case "aed_assistance": return Color(hex: 0x22C55E)
        case "rescuer_assistance": return Color(hex: 0xA78BFA)
        default: return Color(hex: 0x34D399)
        }
    }

    /// `UiSink`'s banner string as a colour.
    public static func banner(_ raw: String) -> Color {
        switch raw {
        case "alert": return critical
        case "warning": return warning
        case "muted": return textTertiary
        default: return info
        }
    }

    /// The colour for a quality band.
    public static func tone(_ tone: CoachPresentation.QualityTone) -> Color {
        switch tone {
        case .good: return progress
        case .steady: return info
        case .adjust: return warning
        case .pending: return textTertiary
        }
    }
}

/// Spacing tokens, from `FirstAidDimens.kt`. dp maps to pt 1:1.
public enum FASpace {
    public static let screen: CGFloat = 22
    public static let section: CGFloat = 18
    public static let item: CGFloat = 12
    public static let tight: CGFloat = 8
}

public enum FARadius {
    public static let card: CGFloat = 30
    public static let chip: CGFloat = 24
    public static let button: CGFloat = 22
}

public enum FASize {
    /// Minimum touch target. Larger than Apple's 44pt on purpose -- Android's
    /// token carries the comment "usable under stress with shaky hands", and a
    /// rescuer mid-resuscitation is the worst-case tap accuracy this app will
    /// ever see.
    public static let minTouch: CGFloat = 56
    /// Height of the voice button, the primary action, and the dock rows.
    public static let primaryControl: CGFloat = 76
    /// Height of one progress-rail segment bar.
    public static let railBar: CGFloat = 8
}

// MARK: - Type scale

/// One step of the type scale, wired to Dynamic Type.
///
/// Android's `sp` units scale with the system font size for free; SwiftUI's
/// `.system(size:)` does not. `@ScaledMetric` restores that, so a rescuer who
/// runs their phone at a larger text size gets a larger instruction rather than
/// the same 34 points everyone else sees.
public struct FATextStyle: ViewModifier {
    private let weight: Font.Weight
    private let lineHeight: CGFloat
    @ScaledMetric private var size: CGFloat

    init(size: CGFloat, weight: Font.Weight, lineHeight: CGFloat, relativeTo: Font.TextStyle) {
        self.weight = weight
        self.lineHeight = lineHeight
        self._size = ScaledMetric(wrappedValue: size, relativeTo: relativeTo)
    }

    public func body(content: Content) -> some View {
        content
            .font(.system(size: size, weight: weight))
            .lineSpacing(max(0, lineHeight - size))
    }
}

public extension View {
    /// 62/68 Black. The eyes-off compression instruction and the entry title --
    /// those two places only.
    func faDisplayHero() -> some View {
        modifier(FATextStyle(size: 62, weight: .black, lineHeight: 68, relativeTo: .largeTitle))
    }

    /// 34/42 ExtraBold. Coach and glanceable instructions, and the correction
    /// hint when it is raising an alarm.
    func faHeadline() -> some View {
        modifier(FATextStyle(size: 34, weight: .heavy, lineHeight: 42, relativeTo: .title))
    }

    /// 23/30 SemiBold. Card titles, button labels, the calm correction hint.
    func faTitle() -> some View {
        modifier(FATextStyle(size: 23, weight: .semibold, lineHeight: 30, relativeTo: .title3))
    }

    /// 17/26 Regular. Body copy and supporting instructions.
    func faBody() -> some View {
        modifier(FATextStyle(size: 17, weight: .regular, lineHeight: 26, relativeTo: .body))
    }

    /// 12/16 SemiBold. Labels, chips, metric cell captions.
    func faLabel() -> some View {
        modifier(FATextStyle(size: 12, weight: .semibold, lineHeight: 16, relativeTo: .caption))
    }

    /// 46/52 Black. Big numbers: countdown seconds, compression counts.
    func faMetric() -> some View {
        modifier(FATextStyle(size: 46, weight: .black, lineHeight: 52, relativeTo: .largeTitle))
    }
}

// MARK: - Card chrome

public extension View {
    /// The standard card treatment: translucent fill, rounded corner, hairline
    /// stroke.
    ///
    /// The stroke is an addition to the Android design, not a decoration.
    /// Measured against the background, `scrim` sits at 1.00:1 and `scrimSoft`
    /// at 1.05:1 -- the fills are very nearly invisible as shapes, and Android
    /// relies on swapping between them to signal that a hint has escalated. That
    /// channel does not exist visually, so here the stroke carries it: its
    /// *colour* changes, which is a difference the eye can actually resolve.
    func faCard(
        fill: Color = FAColor.scrim,
        stroke: Color = FAColor.cardStroke,
        lineWidth: CGFloat = 1,
        radius: CGFloat = FARadius.card
    ) -> some View {
        background(fill)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(stroke, lineWidth: lineWidth)
            )
    }
}

extension Color {
    /// 0xRRGGBB with a separate opacity, so the tokens read like the Kotlin ones.
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}
#endif
