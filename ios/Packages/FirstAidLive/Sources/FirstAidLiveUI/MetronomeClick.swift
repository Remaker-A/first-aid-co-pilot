#if os(iOS)
import AVFoundation
import Foundation

/// The audible half of the CPR metronome.
///
/// Deliberately *not* self-scheduling. `LiveHapticSink` already owns a timer
/// running at the resolved bpm, and this is called from inside that timer's tick.
/// A second timer -- even one started from the same bpm at the same moment --
/// drifts against the first within a minute or two, and a click that lands a
/// hair before or after the buzz is worse than either alone: the rescuer ends up
/// compressing between the two.
///
/// The click is synthesised rather than bundled so there is no asset to ship,
/// misplace, or fail to load at the one moment it is needed.
public final class MetronomeClick {

    /// 1200 Hz reads as a "tick" rather than a "beep", and sits above the
    /// fundamental of a speaking voice so it stays audible under the coach's own
    /// guidance.
    private static let frequency: Double = 1200
    private static let sampleRate: Double = 44_100
    /// Long enough to hear, short enough that consecutive clicks never overlap --
    /// even at the 120 bpm top of the target band, beats are 500 ms apart.
    private static let durationSeconds: Double = 0.014
    /// Exponential decay rate. Fast: a click with a tail sounds like a beep.
    private static let decay: Double = 260

    private let player: AVAudioPlayer?
    private var sessionReady = false

    public init() {
        player = try? AVAudioPlayer(data: Self.clickWAV())
        player?.volume = 0.9
    }

    /// One beat. Restarts the clip rather than layering, so a late tick cannot
    /// stack on the previous one.
    public func tick() {
        guard let player else { return }
        if !sessionReady {
            // Claimed on the first beat rather than at construction: the sink is
            // built when the app launches, and ducking the rescuer's music from
            // launch until compressions begin would be rude and confusing.
            LiveAudioSession.shared.activateForPlayback()
            // Prepared after the category is set, so the player binds to the
            // route it will actually use. Without it the first beat is late --
            // and the first beat is the one the rescuer sets their rhythm by.
            player.prepareToPlay()
            sessionReady = true
        }
        player.currentTime = 0
        player.play()
    }

    // MARK: - Synthesis

    /// A 16-bit mono PCM WAV, built in memory.
    ///
    /// `AVAudioPlayer` needs a container, not raw samples, so the 44-byte
    /// canonical WAVE header is written by hand. It plays through the app's own
    /// `AVAudioSession` (`.playAndRecord` + `.defaultToSpeaker`), which matters:
    /// a metronome routed through the system-sound path would be silenced by the
    /// ring/silent switch, and a phone on silent is the normal state of a phone.
    private static func clickWAV() -> Data {
        let frameCount = Int(sampleRate * durationSeconds)
        var samples = [Int16]()
        samples.reserveCapacity(frameCount)
        for frame in 0..<frameCount {
            let t = Double(frame) / sampleRate
            let envelope = exp(-t * decay)
            let value = sin(2 * Double.pi * frequency * t) * envelope
            samples.append(Int16(max(-1, min(1, value)) * Double(Int16.max)))
        }

        let dataBytes = frameCount * MemoryLayout<Int16>.size
        var wav = Data(capacity: 44 + dataBytes)

        func appendASCII(_ text: String) { wav.append(contentsOf: Array(text.utf8)) }
        func appendUInt32(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendUInt32(UInt32(36 + dataBytes))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)          // PCM subchunk size
        appendUInt16(1)           // format = PCM
        appendUInt16(1)           // channels = mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate) * 2)  // byte rate = rate * channels * 2
        appendUInt16(2)           // block align
        appendUInt16(16)          // bits per sample
        appendASCII("data")
        appendUInt32(UInt32(dataBytes))
        for sample in samples {
            withUnsafeBytes(of: sample.littleEndian) { wav.append(contentsOf: $0) }
        }
        return wav
    }
}
#endif
