import CoreHaptics
import FirstAidDispatch
import FirstAidDomain
import UIKit

/// Real haptic channel: composes the ported `HapticSink` for its
/// start/update/stop state machine and payload (bpm/pattern/running), then
/// drives an actual `CHHapticEngine` transient pulse on a repeating timer at
/// the resolved bpm. A single timer tick per beat is simpler and just as
/// correct as building one long looping `CHHapticPattern`, and it makes
/// bpm changes on `update` trivial (just re-schedule the timer).
///
/// Falls back to `UIImpactFeedbackGenerator` fired on the same timer when
/// `CHHapticEngine` is unavailable (iOS Simulator, or a device with no haptic
/// engine) so the demo still does *something* visible/felt there.
public final class LiveHapticSink: GuidanceSink {
    public let name = "haptic"

    private let inner: HapticSink
    private let engine: CHHapticEngine?
    private let fallbackGenerator = UIImpactFeedbackGenerator(style: .rigid)
    private var timer: Timer?

    /// Fired on every beat, from inside this sink's existing timer.
    ///
    /// The audible metronome hangs off this rather than scheduling itself. Two
    /// timers started from the same bpm at the same instant still drift apart
    /// within a couple of minutes, and a click that lands slightly off the buzz
    /// is worse than either on its own -- the rescuer splits the difference and
    /// compresses between them. One timer, two effects.
    public var onTick: (() -> Void)?

    // MARK: - Diagnostics
    //
    // "haptic" appearing in a dispatch's channel list only proves `deliver` ran.
    // It says nothing about whether a timer was ever scheduled, whether it
    // fired, or whether `CHHapticEngine` accepted the pattern -- and those are
    // exactly the three places a silent metronome hides.

    /// Beats actually fired since launch.
    public private(set) var pulseCount = 0
    /// Beats that fell back to `UIImpactFeedbackGenerator` because the haptic
    /// engine was missing or refused the pattern.
    public private(set) var fallbackPulseCount = 0
    public private(set) var lastCommand: String?
    public private(set) var lastBpm: Int?
    /// Nil when `CHHapticEngine` was unavailable at init (Simulator, or a device
    /// that does not support Core Haptics).
    public var hapticEngineAvailable: Bool { engine != nil }

    public var diagnosticSummary: String {
        "haptic cmd=\(lastCommand ?? "-") bpm=\(lastBpm.map(String.init) ?? "-")"
            + " pulses=\(pulseCount) fallback=\(fallbackPulseCount)"
            + " engine=\(hapticEngineAvailable) timer=\(timer != nil)"
    }

    public init(inner: HapticSink = HapticSink()) {
        self.inner = inner
        self.engine = try? CHHapticEngine()
        try? self.engine?.start()

        // `CHHapticEngine` stops itself on a media-services reset and whenever the
        // audio session is reconfigured out from under it -- which this app now
        // does, twice: `LiveAudioSession` claims `.playAndRecord` when the
        // microphone starts and `.playback` when the metronome's first beat
        // fires. Without these handlers the engine is dead from that moment on
        // and every beat silently falls through to the weak
        // `UIImpactFeedbackGenerator` path, or to nothing at all.
        engine?.stoppedHandler = { [weak self] _ in
            try? self?.engine?.start()
        }
        engine?.resetHandler = { [weak self] in
            try? self?.engine?.start()
        }
        // Keeping it running between beats costs a little idle power but removes
        // the start-up latency from the first beat, which is the one the rescuer
        // sets their rhythm by.
        engine?.isAutoShutdownEnabled = false
    }

    public func supports(_ action: JSONValue) -> Bool {
        inner.supports(action)
    }

    public func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery {
        let delivery = inner.deliver(action, context: context)
        lastCommand = delivery.command
        lastBpm = delivery.payload?["bpm"]?.intValue
        switch delivery.command {
        case "start", "update":
            if let bpm = delivery.payload?["bpm"]?.intValue, bpm > 0 {
                schedule(bpm: bpm)
            }
        case "stop":
            stop()
        default:
            break
        }
        return delivery
    }

    private func schedule(bpm: Int) {
        timer?.invalidate()
        let interval = 60.0 / Double(bpm)
        fallbackGenerator.prepare()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.pulse()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func pulse() {
        // Audio first: `AVAudioPlayer.play()` has a little more start-up latency
        // than a transient haptic, so firing it first lands the two closer
        // together than the other order would.
        onTick?()
        pulseCount += 1

        guard let engine else {
            fallbackPulseCount += 1
            fallbackGenerator.impactOccurred()
            return
        }
        do {
            let event = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.8),
                ],
                relativeTime: 0
            )
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: 0)
        } catch {
            fallbackPulseCount += 1
            fallbackGenerator.impactOccurred()
        }
    }
}
