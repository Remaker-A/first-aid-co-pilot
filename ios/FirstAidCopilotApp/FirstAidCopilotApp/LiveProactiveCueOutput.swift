import FirstAidLiveCore
import FirstAidLiveUI

/// App-layer delivery adapter for Function D.
///
/// It owns no clinical content. Its sole job is to re-check the instant speech
/// safety window, then route the already-approved text through the same
/// synthesizer and playback monitor as normal guidance so self-hearing remains
/// closed while the cue plays.
@MainActor
final class LiveProactiveCueOutput: ProactiveCueDelivering {
    private let tts: LiveTtsSink
    private let playbackMonitor: SpeechPlaybackMonitor

    init(tts: LiveTtsSink, playbackMonitor: SpeechPlaybackMonitor) {
        self.tts = tts
        self.playbackMonitor = playbackMonitor
    }

    var canDeliverProactiveCue: Bool {
        !playbackMonitor.isSpeakingNow && !LiveAudioSession.shared.isInterrupted
    }

    func deliverProactiveCue(_: ProactiveCue, text: String) -> Bool {
        guard canDeliverProactiveCue else { return false }
        return tts.speakProactive(text)
    }
}
