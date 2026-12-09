#if os(iOS)
import FirstAidDomain
import UIKit

/// Drives the screen to full brightness once compressions are imminent.
///
/// The rescue screen is near-black by design, which is right indoors and at
/// night and wrong in direct sun -- the exact conditions of a street collapse.
/// Rather than lighten the palette for the rare case, the screen is turned up
/// for the stages where the rescuer can no longer afford to squint.
///
/// Restored on the way out. A phone left at 100% after a resuscitation is a flat
/// battery an hour later, and the user did not choose this setting.
@MainActor
public enum ScreenBrightness {

    private static var saved: CGFloat?

    /// Raises brightness from S6 onward; leaves it alone before that.
    ///
    /// S6 rather than S7 because the hands go on the chest at S6 and the rescuer
    /// stops being able to fiddle with the phone from then on.
    public static func apply(for stage: AgentStage) {
        switch stage {
        case .s6CprReady, .s7CprLoop, .s8Assistance:
            boost()
        default:
            break
        }
    }

    private static func boost() {
        guard saved == nil else { return }
        saved = UIScreen.main.brightness
        UIScreen.main.brightness = 1.0
    }

    /// Puts the user's brightness back. Safe to call when nothing was changed.
    public static func restore() {
        guard let saved else { return }
        UIScreen.main.brightness = saved
        Self.saved = nil
    }
}
#endif
