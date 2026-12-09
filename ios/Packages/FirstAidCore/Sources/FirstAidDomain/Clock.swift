import Foundation

/// Hand placement classification, ported from `src/vision/cprMetrics.js:45`.
///
/// Closed enum: this is derived by our own pose math from BlazePose landmarks, not
/// received from a model, so five cases is the whole world.
public enum HandPosition: String, CaseIterable, Codable, Sendable {
    case center
    case leftOffset = "left_offset"
    case rightOffset = "right_offset"
    case tooHigh = "too_high"
    case tooLow = "too_low"
}

/// Injectable time source.
///
/// The rule engine reads time for TTL expiry (5000 ms), repeat suppression (60 s),
/// and `min_interval_ms` cooldowns. Every one of those is a behaviour the conformance
/// corpus has to pin exactly, which is impossible against the wall clock. Tests
/// inject `MutableClock` and step it deliberately.
public protocol Clock: Sendable {
    /// Milliseconds since the Unix epoch, matching JS `Date.now()`.
    func nowMs() -> Int64
    /// ISO-8601 with exactly three fractional digits and a `Z` suffix, matching JS
    /// `Date.prototype.toISOString()`.
    func nowISO8601() -> String
}

/// Formats epoch milliseconds the way JS `toISOString()` does.
///
/// Timestamps stay `String` throughout the domain rather than becoming `Date`. The
/// conformance corpus compares serialised output byte-for-byte against Node, and a
/// `Date` round-trip would reformat and lose the fixed three-digit precision.
public enum ISO8601Millis {
    public static func string(fromEpochMs epochMs: Int64) -> String {
        // Floor division so pre-1970 values keep a non-negative millisecond part,
        // matching JS semantics rather than truncating toward zero.
        var seconds = epochMs / 1000
        var millis = epochMs % 1000
        if millis < 0 {
            millis += 1000
            seconds -= 1
        }

        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        let components = utcCalendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date
        )

        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
            components.year ?? 1970, components.month ?? 1, components.day ?? 1,
            components.hour ?? 0, components.minute ?? 0, components.second ?? 0,
            Int(millis)
        )
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// Parses an ISO-8601 timestamp back to epoch milliseconds.
    ///
    /// The reverse of `string(fromEpochMs:)`. The conformance harness needs this to
    /// build a `MutableClock` from a fixture's `clock.now_iso[0]` (e.g.
    /// `2026-01-01T00:00:00.000Z`). Accepts timestamps with or without fractional
    /// seconds. Returns nil for unparseable input rather than trapping, matching JS
    /// `Date.parse` returning `NaN`.
    public static func epochMs(fromISO text: String) -> Int64? {
        for formatter in isoFormatters {
            if let date = formatter.date(from: text) {
                return Int64((date.timeIntervalSince1970 * 1000).rounded())
            }
        }
        return nil
    }

    /// Formatter pair covering the two shapes `string(fromEpochMs:)` and Node emit:
    /// with three fractional digits (`...Z`) and with whole seconds (`...Z`). Both
    /// fixed to UTC; `.withInternetDateTime` alone rejects fractional seconds.
    private static let isoFormatters: [ISO8601DateFormatter] = {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let wholeSeconds = ISO8601DateFormatter()
        wholeSeconds.formatOptions = [.withInternetDateTime]
        return [withFractional, wholeSeconds]
    }()
}

/// Production clock, reading the system time.
public struct SystemClock: Clock {
    public init() {}

    public func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    public func nowISO8601() -> String {
        ISO8601Millis.string(fromEpochMs: nowMs())
    }
}

/// Test clock with an explicitly advanced cursor.
public final class MutableClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var currentMs: Int64

    public init(epochMs: Int64 = 1_700_000_000_000) {
        self.currentMs = epochMs
    }

    public func nowMs() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return currentMs
    }

    public func nowISO8601() -> String {
        ISO8601Millis.string(fromEpochMs: nowMs())
    }

    /// Moves time forward. Negative values are allowed for testing clock skew.
    public func advance(ms: Int64) {
        lock.lock()
        currentMs += ms
        lock.unlock()
    }

    public func set(epochMs: Int64) {
        lock.lock()
        currentMs = epochMs
        lock.unlock()
    }
}

/// Injectable identifier source for action and event IDs.
///
/// Same rationale as `Clock`: random IDs would make conformance output undiffable.
public protocol IDGenerator: Sendable {
    func next(prefix: String) -> String
}

/// Production generator using UUIDs.
public struct UUIDGenerator: IDGenerator {
    public init() {}

    public func next(prefix: String) -> String {
        "\(prefix)_\(UUID().uuidString.lowercased())"
    }
}

/// Deterministic counter-based generator: `prefix_1`, `prefix_2`, ...
public final class SequentialIDGenerator: IDGenerator, @unchecked Sendable {
    private let lock = NSLock()
    private var counters: [String: Int] = [:]

    public init() {}

    public func next(prefix: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let next = (counters[prefix] ?? 0) + 1
        counters[prefix] = next
        return "\(prefix)_\(next)"
    }

    public func reset() {
        lock.lock()
        counters.removeAll()
        lock.unlock()
    }
}
