/// A field that may be absent, explicitly unknown, or carry a value.
///
/// This exists to preserve a distinction the Node core depends on and that Swift
/// would otherwise erase. `src/engine/sessionReducer.js` treats three input
/// states differently:
///
/// - **absent** (`undefined` in JS): the turn said nothing about this fact, so the
///   reducer skips it entirely. `isKnown(value)` there is `value !== undefined`,
///   i.e. it really means *present*, not *known*.
/// - **unknown** (`null`): the turn addressed the fact but could not resolve it --
///   a fuzzy or low-confidence answer. This must **not** overwrite an already
///   confirmed boolean (`sessionReducer.js:598` and `:641`).
/// - **known(value)**: a resolved fact, subject to conflict arbitration.
///
/// Modelling this as `Bool?` merges the first two, because `if let` cannot tell
/// "field was omitted" from "field was explicitly null". The consequence is not
/// cosmetic: a single fuzzy turn would overwrite a confirmed
/// `normal_breathing: false`, and CPR would never start. Making the third state
/// a distinct case forces every `switch` to account for it.
///
/// Encoding round-trips through JSON exactly as the Node core writes it: `absent`
/// omits the key, `unknown` emits `null`, `known` emits the value. That fidelity
/// is what lets the conformance corpus diff Swift output against Node output.
public enum Tristate<Wrapped> {
    /// The field was not mentioned by this turn; reducers skip it.
    case absent
    /// The field was mentioned but could not be resolved (JS `null`).
    case unknown
    /// The field resolved to a value.
    case known(Wrapped)

    /// True when the field carries a resolved value.
    public var isKnown: Bool {
        if case .known = self { return true }
        return false
    }

    /// True when the reducer should consider this field at all -- the direct
    /// analogue of `isKnown(value)` in sessionReducer.js, which tests only for
    /// `!== undefined`. Named `isPresent` here because that is what it means.
    public var isPresent: Bool {
        if case .absent = self { return false }
        return true
    }

    /// The resolved value, or nil for `.absent` and `.unknown`.
    ///
    /// Use this only where collapsing those two states is provably harmless.
    /// Anywhere the distinction matters, `switch` over the cases instead.
    public var value: Wrapped? {
        if case .known(let wrapped) = self { return wrapped }
        return nil
    }

    /// Builds a Tristate from an optional, mapping nil to `.unknown`.
    ///
    /// Note this never yields `.absent`: an `Optional` cannot express absence
    /// distinctly from null, which is exactly the ambiguity this type removes.
    /// Callers decoding a payload should use the `Codable` path or construct
    /// `.absent` explicitly when a key is missing.
    public static func explicit(_ wrapped: Wrapped?) -> Tristate<Wrapped> {
        guard let wrapped else { return .unknown }
        return .known(wrapped)
    }
}

extension Tristate: Equatable where Wrapped: Equatable {}
extension Tristate: Hashable where Wrapped: Hashable {}
extension Tristate: Sendable where Wrapped: Sendable {}

// MARK: - Codable

extension Tristate: Codable where Wrapped: Codable {
    /// Decodes `null` to `.unknown` and a value to `.known`.
    ///
    /// `.absent` is unreachable here by construction: `init(from:)` only runs when
    /// the key exists. Containers must use `decodeTristate(_:forKey:)` below so a
    /// missing key becomes `.absent` rather than silently defaulting.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .unknown
        } else {
            self = .known(try container.decode(Wrapped.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .absent:
            // Reaching here means an `.absent` field was encoded through a path
            // that cannot omit the key. Callers must use
            // `encodeTristate(_:forKey:)`, which skips the key entirely, so that
            // Swift output stays byte-comparable with the Node core.
            throw EncodingError.invalidValue(self, EncodingError.Context(
                codingPath: encoder.codingPath,
                debugDescription: "Tristate.absent must be encoded by omitting the key; use encodeTristate(_:forKey:)"
            ))
        case .unknown:
            try container.encodeNil()
        case .known(let wrapped):
            try container.encode(wrapped)
        }
    }
}

extension KeyedDecodingContainer {
    /// Decodes a Tristate, distinguishing a missing key (`.absent`) from an
    /// explicit `null` (`.unknown`).
    public func decodeTristate<Wrapped: Codable>(
        _ type: Wrapped.Type,
        forKey key: Key
    ) throws -> Tristate<Wrapped> {
        guard contains(key) else { return .absent }
        return try decode(Tristate<Wrapped>.self, forKey: key)
    }
}

extension KeyedEncodingContainer {
    /// Encodes a Tristate, omitting the key for `.absent` and emitting `null` for
    /// `.unknown`, matching how the Node core serialises session state.
    public mutating func encodeTristate<Wrapped: Codable>(
        _ value: Tristate<Wrapped>,
        forKey key: Key
    ) throws {
        switch value {
        case .absent:
            return
        case .unknown:
            try encodeNil(forKey: key)
        case .known(let wrapped):
            try encode(wrapped, forKey: key)
        }
    }
}
