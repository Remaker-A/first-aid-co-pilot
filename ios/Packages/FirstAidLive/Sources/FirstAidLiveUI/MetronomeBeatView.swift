#if os(iOS)
import SwiftUI

/// Carries the beat from the haptic timer to the screen.
///
/// Deliberately the *same* timer that drives the vibration and the click -- this
/// only counts the beats it is told about, and never schedules anything. A view
/// animating on its own `Timer`, even started from the same bpm at the same
/// instant, drifts against the haptics within a couple of minutes, and a ring
/// that flashes a beat away from the buzz is worse than no ring at all: the
/// rescuer splits the difference and compresses between them.
///
/// Separate from `LiveSessionViewModel` so a beat republishes only this, rather
/// than re-evaluating the whole coach screen -- including the camera preview --
/// twice a second during active CPR.
@MainActor
public final class MetronomeBeatSource: ObservableObject {
    /// Monotonic beat counter. The value carries no meaning; the *change* is the
    /// event, which is what lets the view re-trigger its animation.
    @Published public private(set) var beat: Int = 0

    public init() {}

    public func tick() {
        beat &+= 1
    }
}

/// The visual metronome: a ring that snaps open on each beat and eases back.
///
/// Sized and coloured to be readable at arm's length, on the floor, in a hurry --
/// the rescuer glances at it between compressions rather than reading it. There
/// is deliberately no number: a rate printed as text has to be read, converted to
/// a tempo, and matched, which is three steps more than watching something pulse.
public struct MetronomeBeatView: View {
    @ObservedObject private var source: MetronomeBeatSource
    private let bpm: Int

    /// How long the "struck" state lasts before it starts easing back. Short, so
    /// the snap reads as an instant rather than a swell -- the compression should
    /// land on the snap.
    private static let attack: Double = 0.07

    @State private var scale: CGFloat = 0.62
    @State private var glow: Double = 0.25

    /// Reduce Motion removes the geometry, not the beat.
    ///
    /// The rhythm is the whole content of this view -- a rescuer relies on it to
    /// set their compression rate -- so it degrades to an opacity step on the
    /// same tick rather than disappearing. Dropping the beat entirely would be a
    /// clinical regression dressed up as an accessibility feature.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(source: MetronomeBeatSource, bpm: Int) {
        self.source = source
        self.bpm = bpm
    }

    /// Seconds between beats. Clamped because a zero or negative bpm would make
    /// the decay animation duration invalid and freeze the ring mid-pulse.
    private var interval: Double {
        let safeBpm = max(30, min(200, bpm))
        return 60.0 / Double(safeBpm)
    }

    public var body: some View {
        ZStack {
            Circle()
                .fill(FAColor.progress.opacity(glow))
            Circle()
                .strokeBorder(FAColor.progress, lineWidth: 5)
                .scaleEffect(reduceMotion ? 0.86 : scale)
        }
        .frame(height: 96)
        .frame(maxWidth: .infinity)
        .animation(nil, value: bpm)
        .onChange(of: source.beat) { strike() }
        .onAppear { strike() }
        .accessibilityHidden(true)
    }

    private func strike() {
        guard !reduceMotion else {
            // Same tick, same duty cycle, no movement.
            withAnimation(.easeOut(duration: Self.attack)) { glow = 0.55 }
            withAnimation(.easeIn(duration: max(0.05, interval - Self.attack)).delay(Self.attack)) {
                glow = 0.12
            }
            return
        }

        withAnimation(.easeOut(duration: Self.attack)) {
            scale = 1.0
            glow = 0.42
        }
        // Decays over what remains of the beat, so the ring is back at rest
        // exactly as the next one lands.
        let decay = max(0.05, interval - Self.attack)
        withAnimation(.easeIn(duration: decay).delay(Self.attack)) {
            scale = 0.62
            glow = 0.10
        }
    }
}
#endif
