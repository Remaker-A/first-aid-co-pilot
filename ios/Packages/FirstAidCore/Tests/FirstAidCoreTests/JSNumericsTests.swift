import Testing
@testable import FirstAidDomain

/// Pins JS-compatible arithmetic.
///
/// Every expectation here was produced by running the expression in Node v22 and
/// pasting the result, not by reasoning about it -- the interesting cases are exactly
/// the ones intuition gets wrong.
///
/// Uses swift-testing rather than XCTest because XCTest is not shipped with the
/// Command Line Tools, and the whole point of `FirstAidCore` being a standalone
/// package is that its tests run without Xcode. See scripts/ios/swiftTest.sh.
@Suite("JS numeric parity")
struct JSNumericsTests {

    /// Ground truth from `node -e 'Math.round(x)'`.
    @Test("Math.round semantics", arguments: [
        (0.5, 1.0),
        (1.5, 2.0),
        (2.5, 3.0),
        (4.5, 5.0),
        // Ties go toward +infinity. Swift's .rounded() would give -1, -2, -3, -5.
        (-0.5, 0.0),
        (-1.5, -1.0),
        (-2.5, -2.0),
        (-4.5, -4.0),
        (2.4, 2.0),
        (2.6, 3.0),
        (0.0, 0.0),
        (1e-10, 0.0),
    ])
    func roundMatchesJavaScript(input: Double, expected: Double) {
        #expect(JSNumerics.round(input) == expected)
    }

    /// The one input per sign where the textbook `floor(x + 0.5)` definition breaks.
    ///
    /// `0.49999999999999994` is the largest Double below 0.5; adding 0.5 rounds up to
    /// exactly 1.0 in binary floating point, so `floor(x + 0.5)` yields 1 while JS
    /// yields 0. The spec defines Math.round on the mathematical value and V8
    /// special-cases it. Verified in Node v22.
    @Test("largest Double below one half rounds to zero")
    func roundHandlesLargestDoubleBelowOneHalf() {
        #expect(JSNumerics.round(0.49999999999999994) == 0)
        #expect(JSNumerics.round(-0.49999999999999994) == 0)
    }

    /// `Math.round(-0.5)` is `-0`, not `0`.
    ///
    /// Asserted on the sign bit because `==` would pass either way: IEEE-754 says
    /// `-0.0 == 0.0`. It matters at the Codable boundary, where Node serialises
    /// negative zero as `-0` -- a Swift `0` would be a byte-level conformance diff
    /// even though the numbers compare equal.
    @Test("negative zero is preserved")
    func roundPreservesNegativeZero() {
        #expect(JSNumerics.round(-0.5).sign == .minus)
        #expect(JSNumerics.round(-0.2).sign == .minus)
        #expect(JSNumerics.round(-0.49999999999999994).sign == .minus)
        #expect(JSNumerics.round(0.2).sign == .plus)
        #expect(JSNumerics.round(0).sign == .plus)
    }

    @Test("non-finite values pass through")
    func roundPassesThroughNonFinite() {
        #expect(JSNumerics.round(.infinity) == .infinity)
        #expect(JSNumerics.round(-.infinity) == -.infinity)
        #expect(JSNumerics.round(.nan).isNaN)
    }

    /// ruleFeedbackEngine.js:52 interpolates a rounded second count into a reason
    /// code, so this rounding is user-visible in `reason_codes` and diffed by the
    /// conformance corpus.
    @Test("interruption reason-code rounding", arguments: [
        (1.4, 1), (1.5, 2), (2.0, 2), (2.5, 3),
    ])
    func roundToIntCoversInterruptionRange(input: Double, expected: Int) {
        #expect(JSNumerics.roundToInt(input) == expected)
    }

    /// Ground truth from `node -e 's.length'`.
    @Test("jsLength counts UTF-16 code units", arguments: [
        ("按压", 2),
        ("不要停，继续按压。", 9),
        ("AED来了", 5),
        ("é", 1),
        // ZWJ family emoji: 8 UTF-16 code units, 1 grapheme cluster.
        ("👨‍👩‍👧", 8),
    ])
    func jsLengthMatchesJavaScript(text: String, expected: Int) {
        #expect(text.jsLength == expected)
    }

    /// The reason `.count` must never be used for the TTS length limit: it would let
    /// an utterance past the 30/60-character validator on one platform but not the
    /// other.
    @Test("grapheme count differs from jsLength")
    func graphemeCountDivergesFromJSLength() {
        #expect("👨‍👩‍👧".count == 1)
        #expect("👨‍👩‍👧".jsLength == 8)
    }

    /// Ground truth from `node -e 'new Date(ms).toISOString()'`. Always three
    /// fractional digits, always a Z suffix.
    @Test("ISO8601 formatting matches toISOString", arguments: [
        (Int64(0), "1970-01-01T00:00:00.000Z"),
        (Int64(1_700_000_000_000), "2023-11-14T22:13:20.000Z"),
        (Int64(1_700_000_000_123), "2023-11-14T22:13:20.123Z"),
        // Pre-epoch: the millisecond part must stay non-negative, so this is
        // ...59.000Z rather than a second off.
        (Int64(-1000), "1969-12-31T23:59:59.000Z"),
        (Int64(1_000_000_000_001), "2001-09-09T01:46:40.001Z"),
    ])
    func iso8601MatchesJavaScript(epochMs: Int64, expected: String) {
        #expect(ISO8601Millis.string(fromEpochMs: epochMs) == expected)
    }

    @Test("MutableClock steps deterministically")
    func mutableClockIsDeterministic() {
        let clock = MutableClock(epochMs: 1_700_000_000_000)
        #expect(clock.nowISO8601() == "2023-11-14T22:13:20.000Z")

        // TTL expiry is exactly 5000 ms, so the boundary has to be steppable.
        clock.advance(ms: 5000)
        #expect(clock.nowMs() == 1_700_000_005_000)
        #expect(clock.nowISO8601() == "2023-11-14T22:13:25.000Z")
    }

    @Test("SequentialIDGenerator is stable per prefix")
    func sequentialIDGeneratorIsStable() {
        let ids = SequentialIDGenerator()
        #expect(ids.next(prefix: "action") == "action_1")
        #expect(ids.next(prefix: "action") == "action_2")
        #expect(ids.next(prefix: "event") == "event_1")
        ids.reset()
        #expect(ids.next(prefix: "action") == "action_1")
    }
}
