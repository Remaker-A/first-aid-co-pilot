#if os(iOS)
import AVFoundation
import Foundation

/// Single owner of the app's `AVAudioSession` category.
///
/// Two subsystems want the session and want different things from it: the
/// recogniser needs input, and the metronome plus the spoken guidance need
/// output. Left to configure it independently they overwrite each other -- the
/// metronome setting `.playback` silently kills recognition, the recogniser
/// setting `.playAndRecord` prompts for microphone permission that a
/// playback-only user never agreed to give.
///
/// The rule is that recording, once requested, wins: `.playAndRecord` can play,
/// so there is never a reason to downgrade while the microphone is live.
///
/// **Both categories used here ignore the ring/silent switch.** That is the
/// point. `.soloAmbient` -- the default an app gets for free -- does not, and a
/// phone on silent is the normal state of a phone. A CPR metronome that goes
/// quiet because of a hardware switch the rescuer flipped yesterday is the kind
/// of failure nobody notices until it matters.
public final class LiveAudioSession: @unchecked Sendable {

    public static let shared = LiveAudioSession()

    private let lock = NSLock()
    private var recordingActive = false
    private var interrupted = false
    private var observer: NSObjectProtocol?

    private init() {
        observeInterruptions()
    }

    /// Restores the session after a phone call.
    ///
    /// This stopped being hypothetical the moment the 120 sheet grew a real
    /// `tel://` button. iOS tears the audio session down for the duration of a
    /// call and does **not** put it back: without this the metronome goes silent
    /// and the recogniser stays deaf for the rest of the resuscitation, starting
    /// at the exact moment the rescuer hangs up on the dispatcher and returns to
    /// compressions. Nothing on screen would change, so it reads as the app
    /// having quietly died.
    ///
    /// Only `.ended` is handled. On `.began` there is nothing to do -- the
    /// session is already gone -- and `recordingActive` deliberately survives it
    /// so the right category comes back.
    private func observeInterruptions() {
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw)
            else { return }
            switch type {
            case .began:
                self.setInterrupted(true)
            case .ended:
                self.setInterrupted(false)
                self.reactivate()
            @unknown default:
                break
            }
        }
    }

    /// Whether iOS has withdrawn the audio session for a phone call or another
    /// interruption. Low-priority companion speech must not start in this
    /// window; it is discarded rather than replayed after the interruption.
    public var isInterrupted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return interrupted
    }

    private func setInterrupted(_ value: Bool) {
        lock.lock()
        interrupted = value
        lock.unlock()
    }

    /// Reapplies whichever category was in force before the interruption.
    private func reactivate() {
        lock.lock()
        let recording = recordingActive
        lock.unlock()

        if recording {
            apply(
                category: .playAndRecord,
                mode: .spokenAudio,
                options: [.defaultToSpeaker, .duckOthers, .allowBluetooth]
            )
        } else {
            apply(category: .playback, mode: .spokenAudio, options: [.duckOthers])
        }
    }

    /// Output only, for a caller that never needs the microphone.
    ///
    /// A no-op while recording is live: that session is already `.playAndRecord`,
    /// which plays perfectly well, and switching to `.playback` would deafen the
    /// recogniser mid-sentence.
    @discardableResult
    public func activateForPlayback() -> Bool {
        lock.lock()
        let recording = recordingActive
        lock.unlock()
        // Already satisfied by the recording category.
        guard !recording else { return true }
        return apply(
            category: .playback,
            mode: .spokenAudio,
            options: [.duckOthers]
        )
    }

    @discardableResult
    public func activateForRecording() -> Bool {
        lock.lock()
        recordingActive = true
        lock.unlock()
        return apply(
            category: .playAndRecord,
            mode: .spokenAudio,
            // `.defaultToSpeaker` because the phone is on the ground next to the
            // patient, not held to an ear.
            options: [.defaultToSpeaker, .duckOthers, .allowBluetooth]
        )
    }

    /// The microphone is done, but the session is not deactivated.
    ///
    /// Deactivating here would stop the metronome, which outlives the microphone
    /// in every realistic sequence -- a rescuer who mutes the mic to talk to a
    /// bystander still needs the beat. The session goes away when the app does.
    public func endRecording() {
        lock.lock()
        recordingActive = false
        lock.unlock()
        apply(category: .playback, mode: .spokenAudio, options: [.duckOthers])
    }

    @discardableResult
    private func apply(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(category, mode: mode, options: options)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            return true
        } catch {
            return false
        }
    }
}
#endif
