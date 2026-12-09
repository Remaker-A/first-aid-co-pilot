import Foundation

/// A dynamically-typed JSON value.
///
/// Needed in two places where imposing a Swift type would be wrong:
///
/// - **Knowledge config passthrough.** `validator_rules` and the NLU slot schemas are
///   consumed by rules that read them by key. The Node core keeps them as plain
///   objects; typing them here would force a schema migration in Swift every time
///   the JSON grows a field, and the JSON is meant to be editable without a rebuild.
/// - **Event metadata.** `PerceptionEvent.metadata` is an open bag whose shape varies
///   by source. `sessionReducer.js` reads it with defensive key lookups.
///
/// Encoding preserves value types exactly so conformance output stays comparable with
/// Node: integers do not gain a `.0`, and explicit nulls survive as `.null` rather
/// than vanishing.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            // Int before Double so 100 round-trips as 100, not 100.0. The rate
            // fields in cpr_quality are integers on the wire.
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unrepresentable JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

// MARK: - Typed access

extension JSONValue {
    public var isNull: Bool { self == .null }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let value): return value
        // A JSON number that happens to be integral decodes as .int, but a value
        // computed as 2.0 should still read as 2 -- JS has one number type and the
        // reducer does not distinguish.
        case .double(let value) where value == value.rounded() && value.magnitude < 9e15:
            return Int(value)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// Key lookup, nil for non-objects and missing keys.
    public subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    /// Distinguishes a missing key from an explicit null, the same three-state
    /// question `Tristate` answers for typed fields.
    public func tristate(_ key: String) -> Tristate<JSONValue> {
        guard let object = objectValue else { return .absent }
        guard let value = object[key] else { return .absent }
        return value == .null ? .unknown : .known(value)
    }
}

// MARK: - Literals

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral,
                     ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(nilLiteral: ()) { self = .null }
}
