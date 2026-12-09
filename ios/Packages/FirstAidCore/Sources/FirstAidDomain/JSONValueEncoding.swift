import Foundation

extension JSONValue {
    /// Encodes any `Encodable` to a `JSONValue` via a `Data` round-trip.
    ///
    /// Exists because the report layer's entry points -- `SessionLog.recordEvent`,
    /// `HandoverReportGenerator.generateHandoverReport`, `CallBrief.generateCallBrief`
    /// -- all take `JSONValue`, while everything upstream of them holds typed values
    /// (`SessionState`, `PerceptionEvent`, `NormalizedAction`). Something has to
    /// bridge the two, and until now every caller wrote its own copy: there is a
    /// private one in `FirstAidReport/HandoverNarrative.swift` and another in
    /// `Tests/FirstAidReportTests/ReportParityTests.swift`. This is that function,
    /// promoted rather than written a third time.
    ///
    /// The `Data` round-trip is deliberate. Reflecting over `Mirror` would be faster
    /// but would bypass the custom `encode(to:)` implementations that carry the
    /// port's load-bearing wire semantics -- `Tristate` omits absent keys entirely,
    /// and the `CodingKeys` maps produce snake_case. Going through the real encoder
    /// is what makes the result byte-comparable with what Node emits.
    ///
    /// Returns nil rather than throwing: every call site here treats an
    /// unencodable value as "no data", and none of them can meaningfully recover
    /// from an encoder error.
    public static func encoding<T: Encodable>(_ value: T) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// `encoding(_:)` with an empty object as the fallback.
    ///
    /// The report entry points default their parameters to `.object([:])`, so a
    /// failed encode should degrade to the same thing rather than force every
    /// caller to write `?? .object([:])`.
    public static func encodingOrEmpty<T: Encodable>(_ value: T) -> JSONValue {
        encoding(value) ?? .object([:])
    }
}
