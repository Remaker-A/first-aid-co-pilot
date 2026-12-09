import AVFoundation
import FirstAidDispatch
import FirstAidDomain
import FirstAidLiveUI

/// Real speech channel: composes the ported `TtsSink` for payload/mode
/// construction, then actually speaks the text with `AVSpeechSynthesizer`.
///
/// `TtsSink` already resolves `mode` (`interrupt` / `queue` /
/// `replace_same_intent` / `queue_behind_critical`) from `interrupt_policy` +
/// `priority`. `AVSpeechSynthesizer` has no native priority queue, so
/// `replace_same_intent` and `queue_behind_critical` degrade to plain queueing
/// for this MVP -- only `interrupt` actually stops in-flight speech first.
public final class LiveTtsSink: GuidanceSink {
    public let name = "tts"

    private let inner: TtsSink
    private let synthesizer: AVSpeechSynthesizer
    private let reservePlayback: ((AVSpeechUtterance) -> Void)?

    public init(
        inner: TtsSink = TtsSink(),
        synthesizer: AVSpeechSynthesizer = AVSpeechSynthesizer(),
        reservePlayback: ((AVSpeechUtterance) -> Void)? = nil
    ) {
        self.inner = inner
        self.synthesizer = synthesizer
        self.reservePlayback = reservePlayback
    }

    public convenience init(
        inner: TtsSink = TtsSink(), playbackMonitor: SpeechPlaybackMonitor
    ) {
        self.init(
            inner: inner,
            synthesizer: playbackMonitor.synthesizer,
            reservePlayback: { [weak playbackMonitor] utterance in
                playbackMonitor?.reservePlayback(for: utterance)
            }
        )
    }

    public func supports(_ action: JSONValue) -> Bool {
        inner.supports(action)
    }

    public func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery {
        let delivery = inner.deliver(action, context: context)
        speak(delivery.payload)
        return delivery
    }

    /// Speaks a pre-approved, low-priority companion cue. Unlike ordinary
    /// guidance it never interrupts or queues behind existing speech: the
    /// caller has already confirmed an idle audio window, and a `false` return
    /// makes it discard the cue immediately.
    @discardableResult
    public func speakProactive(_ text: String) -> Bool {
        guard !text.isEmpty, !synthesizer.isSpeaking,
              !LiveAudioSession.shared.isInterrupted,
              LiveAudioSession.shared.activateForPlayback()
        else { return false }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        reservePlayback?(utterance)
        synthesizer.speak(utterance)
        return true
    }

    private func speak(_ payload: JSONValue?) {
        guard let text = payload?["text"]?.stringValue, !text.isEmpty else { return }
        let mode = payload?["mode"]?.stringValue ?? "queue"

        // Reserve the microphone-blocking playback state only after the output
        // session is usable. Otherwise AVSpeechSynthesizer can accept neither
        // playback nor cancellation callbacks, leaving voice input muted.
        guard LiveAudioSession.shared.activateForPlayback() else { return }

        if mode == "interrupt" {
            synthesizer.stopSpeaking(at: .word)
        }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        reservePlayback?(utterance)
        synthesizer.speak(utterance)
    }
}
