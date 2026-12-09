#if os(iOS)
import AVFoundation
import Foundation

/// Reports whether the coach is currently speaking.
///
/// This is the missing half of the self-hearing defence. `AsrFinalGate` knows what
/// to do with a result that arrives mid-playback, but it cannot know that playback
/// is happening -- `AVSpeechSynthesizer` only tells its delegate. So the synthesizer
/// the TTS sink speaks through is created *here*, with this object as its delegate,
/// and injected into `LiveTtsSink`.
///
/// Hold on to the instance. `AVSpeechSynthesizer.delegate` is a weak reference, and
/// a monitor that gets deallocated stops reporting without any error -- the
/// microphone simply starts hearing the coach again.
public final class SpeechPlaybackMonitor: NSObject, AVSpeechSynthesizerDelegate {

    /// How long after the last utterance ends the coach still counts as speaking.
    ///
    /// Two reasons, both real:
    ///
    /// - **Queued utterances.** A dispatch that queues three sentences produces
    ///   start/finish/start/finish/start/finish. Without a tail, the microphone
    ///   would unmute in the gaps between them and hear the next one.
    /// - **The room.** `didFinish` fires when the synthesizer stops generating,
    ///   not when the sound stops arriving at the microphone. The speaker's decay
    ///   and the room's reverb outlast it.
    public static let defaultTailMs: Int = 400

    /// A reservation must become real playback promptly.  If AVFoundation never
    /// begins the utterance (for example because its output session could not be
    /// activated), it will not necessarily send a terminal delegate callback.
    /// Leaving that reservation live would mute the microphone indefinitely.
    public static let reservationStartTimeoutMs: Int = 700

    /// The synthesizer to hand to `LiveTtsSink`. Speaking through any other
    /// instance bypasses this monitor entirely.
    public let synthesizer: AVSpeechSynthesizer

    /// Called on the main queue whenever the speaking state flips.
    public var onSpeakingChanged: ((Bool) -> Void)?
    private var speakingObservers: [UUID: (Bool) -> Void] = [:]

    /// Immediate delivery gate for low-priority audio. `AVSpeechSynthesizer`
    /// can have an utterance accepted a fraction before its delegate's
    /// `didStart`, so consult both the monitor state and the synthesizer rather
    /// than allowing a proactive cue into that narrow overlap.
    public var isSpeakingNow: Bool { isSpeaking || synthesizer.isSpeaking }

    private let tailMs: Int
    /// Utterances reserved or started but not yet finished/cancelled.
    ///
    /// A reservation is registered before `AVSpeechSynthesizer.speak(_:)`. Waiting
    /// for `didStart` leaves a real gap in which the response grace timer can open
    /// the microphone again and let it hear the coach's first words. Identity
    /// tracking also keeps queued and cancelled utterances balanced: a later
    /// `didStart` for a reserved utterance does not increment it twice.
    private var activeUtterances: Set<ObjectIdentifier> = []
    /// A reservation is optimistic; a start callback proves it became real
    /// playback. These work items recover reservations that never do.
    private var reservationTimeouts: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var isSpeaking = false
    private var tailWork: DispatchWorkItem?

    public init(
        synthesizer: AVSpeechSynthesizer = AVSpeechSynthesizer(),
        tailMs: Int = SpeechPlaybackMonitor.defaultTailMs
    ) {
        self.synthesizer = synthesizer
        self.tailMs = tailMs
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - AVSpeechSynthesizerDelegate

    public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance
    ) {
        onMain { self.began(utterance) }
    }

    public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
    ) {
        onMain { self.ended(utterance) }
    }

    public func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
    ) {
        onMain { self.ended(utterance) }
    }

    // MARK: - State

    /// Reserves the shared playback channel before an utterance is handed to the
    /// system synthesizer. This closes the microphone synchronously, rather than
    /// relying on the later `didStart` delegate callback.
    public func reservePlayback(for utterance: AVSpeechUtterance) {
        onMain {
            self.began(utterance)
            self.scheduleReservationTimeout(for: utterance)
        }
    }

    private func began(_ utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        reservationTimeouts.removeValue(forKey: id)?.cancel()
        activeUtterances.insert(id)
        tailWork?.cancel()
        tailWork = nil
        setSpeaking(true)
    }

    private func ended(_ utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        reservationTimeouts.removeValue(forKey: id)?.cancel()
        guard activeUtterances.remove(id) != nil else { return }
        guard activeUtterances.isEmpty else { return }

        tailWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activeUtterances.isEmpty else { return }
            self.setSpeaking(false)
        }
        tailWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(tailMs), execute: work)
    }

    private func scheduleReservationTimeout(for utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        reservationTimeouts[id]?.cancel()
        let work = DispatchWorkItem { [weak self, utterance] in
            guard let self else { return }
            // A `didStart` callback removes this item. If it is still current,
            // the system accepted neither playback nor cancellation, so release
            // only this orphaned reservation.
            guard self.reservationTimeouts.removeValue(forKey: id) != nil else { return }
            self.ended(utterance)
        }
        reservationTimeouts[id] = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .milliseconds(Self.reservationStartTimeoutMs),
            execute: work
        )
    }

    private func setSpeaking(_ speaking: Bool) {
        guard speaking != isSpeaking else { return }
        isSpeaking = speaking
        onSpeakingChanged?(speaking)
        for observer in speakingObservers.values { observer(speaking) }
    }

    /// Adds a secondary observer without replacing the microphone's primary
    /// self-hearing callback.
    @discardableResult
    public func addSpeakingObserver(_ observer: @escaping (Bool) -> Void) -> UUID {
        let id = UUID()
        speakingObservers[id] = observer
        return id
    }

    public func removeSpeakingObserver(_ id: UUID) {
        speakingObservers.removeValue(forKey: id)
    }

    /// Delegate callbacks are not documented to arrive on any particular queue, and
    /// everything downstream (`micState`, the view model) is main-actor bound.
    private func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread {
            body()
        } else {
            DispatchQueue.main.async(execute: body)
        }
    }
}
#endif
