import Testing
@testable import FirstAidLiveCore

@Suite("Speech endpoint detector")
struct SpeechEndpointDetectorTests {
    private let configuration = SpeechEndpointConfiguration(
        trailingSilenceMs: 1_000,
        minimumCapturedAudioMs: 250,
        minimumVoicedBurstMs: 160,
        finalizationTimeoutMs: 1_500,
        responseStartGraceMs: 300,
        responseWatchdogMs: 3_000,
        playbackTailMs: 400
    )

    private func finish(
        _ detector: inout SpeechEndpointDetector,
        atMs: Int64,
        isEligible: Bool = true
    ) -> Bool {
        detector.shouldFinish(atMs: atMs, isEligible: isEligible)
    }

    @Test("a recognised utterance ends at one second of trailing silence")
    func exactTrailingSilenceBoundary() {
        var detector = SpeechEndpointDetector(configuration: configuration)
        detector.noteAudio(rms: 0.05, durationMs: 250, atMs: 0)
        detector.notePartial("他没有反应", atMs: 0)

        let beforeBoundary = finish(&detector, atMs: 999)
        let atBoundary = finish(&detector, atMs: 1_000)
        let repeated = finish(&detector, atMs: 1_001)
        #expect(!beforeBoundary)
        #expect(atBoundary)
        #expect(!repeated)
    }

    @Test("continued speech moves the endpoint instead of splitting the sentence")
    func continuedSpeechResetsTrailingSilence() {
        var detector = SpeechEndpointDetector(configuration: configuration)
        detector.noteAudio(rms: 0.05, durationMs: 250, atMs: 0)
        detector.notePartial("救护车到之前", atMs: 0)
        detector.noteAudio(rms: 0.05, durationMs: 200, atMs: 800)

        let beforeBoundary = finish(&detector, atMs: 1_799)
        let atBoundary = finish(&detector, atMs: 1_800)
        #expect(!beforeBoundary)
        #expect(atBoundary)
    }

    @Test("a changed partial protects quiet speech from an early endpoint")
    func changedPartialCountsAsActivity() {
        var detector = SpeechEndpointDetector(configuration: configuration)
        detector.noteAudio(rms: 0.05, durationMs: 250, atMs: 0)
        detector.notePartial("我很紧张", atMs: 0)
        detector.notePartial("我很紧张怎么办", atMs: 850)

        let beforeBoundary = finish(&detector, atMs: 1_849)
        let atBoundary = finish(&detector, atMs: 1_850)
        #expect(!beforeBoundary)
        #expect(atBoundary)
    }

    @Test("the fourteen millisecond metronome click cannot extend a speech turn")
    func metronomeClickIsNotVoiceActivity() {
        var detector = SpeechEndpointDetector(configuration: configuration)
        detector.noteAudio(rms: 0.05, durationMs: 250, atMs: 0)
        detector.notePartial("我按得对吗", atMs: 0)
        detector.noteAudio(rms: 0.20, durationMs: 14, atMs: 500)

        let ended = finish(&detector, atMs: 1_000)
        #expect(ended)
    }

    @Test("a new burst must cross the speech-start threshold")
    func startThresholdRejectsLowLevelNoise() {
        var detector = SpeechEndpointDetector(configuration: configuration)
        detector.noteAudio(rms: 0.05, durationMs: 250, atMs: 0)
        detector.notePartial("继续按压", atMs: 0)
        // Above the continuation floor (0.008), but below the new-voice floor
        // (0.012). After a long gap this is room noise, not a new voiced burst.
        detector.noteAudio(rms: 0.009, durationMs: 200, atMs: 800)

        #expect(finish(&detector, atMs: 1_000))
    }

    @Test("a started voiced burst may continue at the lower hysteresis threshold")
    func continuationThresholdKeepsSoftSpeechActive() {
        var detector = SpeechEndpointDetector(configuration: configuration)
        detector.noteAudio(rms: 0.05, durationMs: 250, atMs: 0)
        detector.notePartial("救护车到之前", atMs: 0)
        detector.noteAudio(rms: 0.013, durationMs: 80, atMs: 800)
        detector.noteAudio(rms: 0.009, durationMs: 80, atMs: 850)

        #expect(!finish(&detector, atMs: 1_849))
        #expect(finish(&detector, atMs: 1_850))
    }

    @Test("noise without a partial never creates a turn")
    func noPartialNeverFinishes() {
        var detector = SpeechEndpointDetector(configuration: configuration)
        detector.noteAudio(rms: 0.08, durationMs: 800, atMs: 0)

        let ended = finish(&detector, atMs: 10_000)
        #expect(!ended)
    }

    @Test("steady room noise is learned before speech and cannot hold a completed partial open")
    func learnedRoomNoiseDoesNotPreventEndpoint() {
        var detector = SpeechEndpointDetector(configuration: configuration)

        // A real iPhone's AGC can keep a quiet room above the detector's 0.012
        // absolute floor. Feed that idle level long enough to establish the
        // environment before the recogniser produces a partial.
        for timestamp in stride(from: Int64(0), to: 2_000, by: 20) {
            detector.noteAudio(rms: 0.020, durationMs: 20, atMs: timestamp)
        }
        detector.notePartial("没有正常呼吸", atMs: 2_000)

        // The same steady room level continues after the user stops speaking.
        // It must not refresh voice activity forever.
        for timestamp in stride(from: Int64(2_020), through: 3_000, by: 20) {
            detector.noteAudio(rms: 0.020, durationMs: 20, atMs: timestamp)
        }

        #expect(detector.estimatedNoiseFloorRms > 0.015)
        #expect(finish(&detector, atMs: 3_000))
    }

    @Test("speaking immediately after listening starts still reaches a bounded endpoint")
    func immediateSpeechWithoutNoiseCalibrationStillEnds() {
        var detector = SpeechEndpointDetector(configuration: configuration)

        // The rescuer starts before the 320 ms noise bootstrap completes. Speech
        // produces a partial, then the phone's AGC settles at a steady 0.020 RMS.
        detector.noteAudio(rms: 0.050, durationMs: 200, atMs: 0)
        detector.notePartial("确认现场安全", atMs: 200)
        for timestamp in stride(from: Int64(220), through: 2_200, by: 20) {
            detector.noteAudio(rms: 0.020, durationMs: 20, atMs: timestamp)
        }

        // RMS may protect a short continuation, but a complete unchanged partial
        // must never remain in capturing forever. The extra 1 s is the bounded
        // audio-activity grace beyond the normal 1 s text-inactivity endpoint.
        #expect(finish(&detector, atMs: 2_200))
    }

    @Test("muted ineligible and too-short captures do not endpoint")
    func eligibilityAndMinimumAudioAreRequired() {
        var detector = SpeechEndpointDetector(configuration: configuration)
        detector.noteAudio(rms: 0.05, durationMs: 249, atMs: 0)
        detector.notePartial("开始", atMs: 0)

        let tooShort = finish(&detector, atMs: 1_000)
        #expect(!tooShort)
        detector.noteAudio(rms: 0, durationMs: 1, atMs: 1)
        let ineligible = finish(&detector, atMs: 1_000, isEligible: false)
        let eligible = finish(&detector, atMs: 1_000)
        #expect(!ineligible)
        #expect(eligible)
    }
}
