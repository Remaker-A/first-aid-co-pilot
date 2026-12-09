#if os(iOS)
import SwiftUI

/// The ambient pulse behind the guidance, tinted by the active overlay mode.
///
/// Atmosphere rather than information — everything it conveys is also stated in
/// words somewhere on screen. That is why it is safe to switch off entirely for
/// Reduce Motion, and why it is suppressed during eyes-off: its 545ms period is
/// close enough to a 110bpm compression beat to be mistaken for one, and a
/// rescuer who locks onto the decoration instead of the metronome compresses at
/// the wrong rate. Rhythm belongs to `MetronomeBeatView` alone.
struct CoachAmbienceCanvas: View {
    let tint: Color
    let showsSweep: Bool

    @State private var pulse: CGFloat = 0.78

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height * 0.43)
            let base = min(size.width, size.height) * 0.12

            func circle(_ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius,
                    width: radius * 2, height: radius * 2
                ))
            }

            context.fill(circle(base * pulse), with: .color(tint.opacity(0.18)))
            context.stroke(
                circle(base * 0.72), with: .color(tint.opacity(0.28)), lineWidth: 8
            )

            if showsSweep {
                let sweepRadius = base * 1.25
                var arc = Path()
                arc.addArc(
                    center: center,
                    radius: sweepRadius,
                    startAngle: .degrees(-90),
                    endAngle: .degrees(-90 + 270 * Double(min(pulse, 1))),
                    clockwise: false
                )
                context.stroke(
                    arc,
                    with: .color(tint.opacity(0.9)),
                    style: StrokeStyle(lineWidth: 10, lineCap: .round)
                )
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.545).repeatForever(autoreverses: true)) {
                pulse = 1.22
            }
        }
        .accessibilityHidden(true)
    }
}
#endif
