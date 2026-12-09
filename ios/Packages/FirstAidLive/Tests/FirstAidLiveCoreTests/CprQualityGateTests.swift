import FirstAidVisionMath
import Foundation
import Testing
@testable import FirstAidLiveCore

/// Pins the camera-to-reducer rate limit, and the one reading allowed to jump it.
@Suite("CPR quality gate")
struct CprQualityGateTests {

    /// Built by decoding rather than by a memberwise init: `CprQuality`'s is
    /// internal to FirstAidCore, and going through `Codable` also proves the key
    /// names this file assumes are the real ones.
    private func quality(started: Bool, visionReady: Bool = true) throws -> CprQuality {
        let json = """
        {
          "compressions_started": \(started), "started": \(started),
          "interruption_seconds": 0, "total_compressions": 0,
          "confidence": 0.9, "vision_ready": \(visionReady),
          "pose_coverage": 1, "frame_stability": 1,
          "observed_window_ms": 1000, "timestamp_ms": 0
        }
        """
        return try JSONDecoder().decode(CprQuality.self, from: Data(json.utf8))
    }

    /// `shouldSubmit` is mutating, and swift-testing's `#expect` macro evaluates its
    /// argument in a closure over an immutable copy -- so every call is bound to a
    /// local before being asserted on.
    private func submit(_ gate: inout CprQualityGate, _ quality: CprQuality, at nowMs: Int64) -> Bool {
        gate.shouldSubmit(quality, nowMs: nowMs)
    }

    @Test("The first reading is always submitted")
    func firstAlwaysSubmits() throws {
        var gate = CprQualityGate()
        let idle = try quality(started: false)
        let first = submit(&gate, idle, at: 0)
        #expect(first)
    }

    @Test("Readings inside the interval are dropped, and the one after it is not")
    func throttleWindow() throws {
        var gate = CprQualityGate()
        let idle = try quality(started: false)
        let first = submit(&gate, idle, at: 1_000)
        // 30fps means a frame every ~33ms; these are the next two.
        let tooSoon = submit(&gate, idle, at: 1_033)
        let stillTooSoon = submit(&gate, idle, at: 1_499)
        let due = submit(&gate, idle, at: 1_500)
        #expect(first)
        #expect(!tooSoon)
        #expect(!stillTooSoon)
        #expect(due)
    }

    @Test("The window restarts from the last submission, not from a fixed grid")
    func windowIsRelative() throws {
        var gate = CprQualityGate()
        let idle = try quality(started: false)
        _ = submit(&gate, idle, at: 0)
        let due = submit(&gate, idle, at: 700)
        let tooSoon = submit(&gate, idle, at: 1_100)  // only 400ms after 700
        let dueAgain = submit(&gate, idle, at: 1_200)
        #expect(due)
        #expect(!tooSoon)
        #expect(dueAgain)
    }

    @Test("The start of compressions jumps the queue")
    func compressionStartBypassesThrottle() throws {
        var gate = CprQualityGate()
        let idle = try quality(started: false)
        let compressing = try quality(started: true)

        _ = submit(&gate, idle, at: 0)
        // 100ms later -- deep inside the window, but this is the reading that
        // advances S6 to S7. Holding it would leave the rescuer reading
        // 「双手叠在胸口中央」 while already compressing.
        let edge = submit(&gate, compressing, at: 100)
        #expect(edge)
    }

    @Test("The bypass is one edge, not a permanent exemption")
    func latchedStartDoesNotKeepBypassing() throws {
        var gate = CprQualityGate()
        let compressing = try quality(started: true)

        let first = submit(&gate, compressing, at: 0)
        // `compressions_started` latches true for the rest of the session. Without
        // an edge check every frame from here would bypass, and the gate would
        // effectively stop existing at exactly the moment -- active CPR -- when it
        // matters most.
        let next = submit(&gate, compressing, at: 100)
        let alsoNext = submit(&gate, compressing, at: 200)
        let due = submit(&gate, compressing, at: 600)
        #expect(first)
        #expect(!next)
        #expect(!alsoNext)
        #expect(due)
    }

    @Test("A backwards clock jump opens the gate rather than locking it")
    func clockSkew() throws {
        var gate = CprQualityGate()
        let idle = try quality(started: false)
        _ = submit(&gate, idle, at: 10_000)
        // Locking shut until the clock caught up would mean minutes of silence.
        let afterJump = submit(&gate, idle, at: 9_000)
        #expect(afterJump)
    }

    @Test("reset makes the next reading a first reading again")
    func resetClears() throws {
        var gate = CprQualityGate()
        let idle = try quality(started: false)
        _ = submit(&gate, idle, at: 0)
        let suppressed = submit(&gate, idle, at: 100)
        gate.reset()
        let afterReset = submit(&gate, idle, at: 150)
        #expect(!suppressed)
        #expect(afterReset)
    }
}
