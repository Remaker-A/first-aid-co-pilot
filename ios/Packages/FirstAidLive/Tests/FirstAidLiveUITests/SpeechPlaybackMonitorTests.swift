#if os(iOS)
import AVFoundation
import Testing

@testable import FirstAidLiveUI

@Suite("Speech playback monitor")
@MainActor
struct SpeechPlaybackMonitorTests {
    @Test("queued speech blocks recognition before the synthesizer starts")
    func reservationReportsSpeakingImmediately() {
        let monitor = SpeechPlaybackMonitor()
        var observedStates: [Bool] = []
        monitor.onSpeakingChanged = { observedStates.append($0) }
        let utterance = AVSpeechUtterance(string: "检查反应")

        monitor.reservePlayback(for: utterance)

        #expect(observedStates == [true])
        #expect(monitor.isSpeakingNow)
    }

    @Test("a playback reservation that never starts releases the microphone")
    func abandonedReservationDoesNotLeaveSpeechBlocked() async throws {
        let monitor = SpeechPlaybackMonitor(tailMs: 0)
        var observedStates: [Bool] = []
        monitor.onSpeakingChanged = { observedStates.append($0) }

        // This models a failed output-session activation: the sink reserved the
        // channel, but AVSpeechSynthesizer never sent didStart/didCancel/didFinish.
        monitor.reservePlayback(for: AVSpeechUtterance(string: "检查反应"))

        try await Task.sleep(for: .milliseconds(1_100))

        #expect(observedStates == [true, false])
        #expect(!monitor.isSpeakingNow)
    }
}
#endif
