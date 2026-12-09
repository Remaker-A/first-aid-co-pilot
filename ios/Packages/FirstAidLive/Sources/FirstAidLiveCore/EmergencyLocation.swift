import FirstAidDomain

/// The authorization state that the app layer maps from Core Location without
/// exposing any Apple framework types to the testable live-session core.
public enum EmergencyLocationAuthorization: Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted
    case servicesDisabled

    public var shouldRequestAtLaunch: Bool { self == .notDetermined }
    public var canReadLocation: Bool { self == .authorized }
}

/// The normalized one-shot location passed to the emergency call-brief reducer.
public struct EmergencyLocationSample: Sendable, Equatable {
    public let addressLine: String?
    public let latitude: Double
    public let longitude: Double
    public let accuracyM: Double
    public let capturedAt: String

    public init(
        addressLine: String?,
        latitude: Double,
        longitude: Double,
        accuracyM: Double,
        capturedAt: String
    ) {
        self.addressLine = addressLine
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyM = accuracyM
        self.capturedAt = capturedAt
    }

    public var jsonValue: JSONValue {
        .object([
            "address_line": addressLine.map(JSONValue.string) ?? .null,
            "latitude": .double(latitude),
            "longitude": .double(longitude),
            "accuracy_m": .double(accuracyM),
            "provider": .string("core_location"),
            "captured_at": .string(capturedAt),
        ])
    }
}

public enum EmergencyLocationFetchOutcome: Sendable, Equatable {
    case success(EmergencyLocationSample)
    case unavailable
}

/// Platform-neutral boundary for the iOS location adapter.
public protocol EmergencyLocationProviding: AnyObject {
    var authorization: EmergencyLocationAuthorization { get }
    func requestInitialAuthorizationIfNeeded()
    func requestCurrentLocation() async -> EmergencyLocationFetchOutcome
}
