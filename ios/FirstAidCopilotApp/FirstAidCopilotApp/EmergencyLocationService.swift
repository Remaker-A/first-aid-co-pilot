import Contacts
import CoreLocation
import FirstAidLiveCore
import Foundation

struct EmergencyLocationInitialAuthorizationGate {
    private(set) var didRequestInitialAuthorization = false

    mutating func requestIfNeeded(
        authorization: EmergencyLocationAuthorization,
        request: () -> Void
    ) {
        guard !didRequestInitialAuthorization, authorization.shouldRequestAtLaunch else { return }
        // Latch before invoking Core Location so a re-entrant SwiftUI task or
        // second scene cannot issue another request while status is unchanged.
        didRequestInitialAuthorization = true
        request()
    }
}

struct EmergencyLocationRequestCoordinator {
    /// A sub-second hardware sample that began immediately before the request is
    /// still current; older cached fixes must not populate the 120 call brief.
    static let maximumPreRequestAge: TimeInterval = 1
    /// Reject timestamps outside a small clock-skew allowance instead of treating
    /// a device-clock anomaly as a fresh location.
    static let maximumFutureSkew: TimeInterval = 1

    enum Event: Equatable {
        case location(generation: UUID, capturedAt: Date, now: Date)
        case resolved(generation: UUID, outcome: EmergencyLocationFetchOutcome)
        case failure(generation: UUID)
        case authorizationUnavailable(generation: UUID)
        case deadlineReached(generation: UUID)
        case cancelled(generation: UUID)

        var generation: UUID {
            switch self {
            case let .location(generation, _, _),
                 let .resolved(generation, _),
                 let .failure(generation),
                 let .authorizationUnavailable(generation),
                 let .deadlineReached(generation),
                 let .cancelled(generation):
                return generation
            }
        }
    }

    enum Decision: Equatable {
        case ignore
        case resolveLocation
        case complete(EmergencyLocationFetchOutcome)
    }

    private enum Phase {
        case awaitingLocation
        case resolvingLocation
    }

    private struct ActiveRequest {
        let generation: UUID
        let startedAt: Date
        var phase: Phase
    }

    private var activeRequest: ActiveRequest?

    @discardableResult
    mutating func begin(generation: UUID, startedAt: Date) -> Bool {
        guard activeRequest == nil else { return false }
        activeRequest = ActiveRequest(
            generation: generation,
            startedAt: startedAt,
            phase: .awaitingLocation
        )
        return true
    }

    func isPending(_ generation: UUID) -> Bool {
        activeRequest?.generation == generation
    }

    mutating func handle(_ event: Event) -> Decision {
        guard let request = activeRequest, request.generation == event.generation else {
            return .ignore
        }

        switch event {
        case let .location(_, capturedAt, now):
            guard request.phase == .awaitingLocation else { return .ignore }
            let earliestAccepted = request.startedAt.addingTimeInterval(-Self.maximumPreRequestAge)
            let latestAccepted = now.addingTimeInterval(Self.maximumFutureSkew)
            guard capturedAt >= earliestAccepted, capturedAt <= latestAccepted else {
                return .ignore
            }
            activeRequest?.phase = .resolvingLocation
            return .resolveLocation

        case let .resolved(_, outcome):
            guard request.phase == .resolvingLocation else { return .ignore }
            activeRequest = nil
            return .complete(outcome)

        case .failure, .authorizationUnavailable, .deadlineReached, .cancelled:
            activeRequest = nil
            return .complete(.unavailable)
        }
    }
}

/// The app-target bridge from Core Location to the platform-neutral emergency
/// location contract. Permission is requested only by the explicit launch hook;
/// the one-shot S5 path never opens a system prompt.
@MainActor
final class EmergencyLocationService: NSObject, @preconcurrency EmergencyLocationProviding {
    private static let timeoutNanoseconds: UInt64 = 5_000_000_000

    private let authorizationManager: CLLocationManager
    private let geocoder: CLGeocoder
    private var initialAuthorizationGate = EmergencyLocationInitialAuthorizationGate()
    private var requestCoordinator = EmergencyLocationRequestCoordinator()
    private var pendingRequest: PendingRequest?
    private var timeoutTask: Task<Void, Never>?

    private struct PendingRequest {
        let generation: UUID
        let manager: CLLocationManager
        let delegate: LocationRequestDelegate
        let continuation: CheckedContinuation<EmergencyLocationFetchOutcome, Never>
    }

    override init() {
        authorizationManager = CLLocationManager()
        geocoder = CLGeocoder()
        super.init()
    }

    var authorization: EmergencyLocationAuthorization {
        guard CLLocationManager.locationServicesEnabled() else {
            return .servicesDisabled
        }
        switch authorizationManager.authorizationStatus {
        case .notDetermined:
            return .notDetermined
        case .authorizedAlways, .authorizedWhenInUse:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .denied
        }
    }

    func requestInitialAuthorizationIfNeeded() {
        initialAuthorizationGate.requestIfNeeded(authorization: authorization) {
            authorizationManager.requestWhenInUseAuthorization()
        }
    }

    func requestCurrentLocation() async -> EmergencyLocationFetchOutcome {
        guard authorization.canReadLocation, pendingRequest == nil else {
            return .unavailable
        }

        let generation = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let startedAt = Date()
                let manager = CLLocationManager()
                manager.desiredAccuracy = kCLLocationAccuracyBest
                let delegate = LocationRequestDelegate(
                    generation: generation,
                    onLocations: { [weak self] generation, locations in
                        self?.didUpdateLocations(locations, generation: generation)
                    },
                    onFailure: { [weak self] generation in
                        self?.handle(.failure(generation: generation))
                    },
                    onAuthorizationChange: { [weak self] generation in
                        self?.authorizationDidChange(generation: generation)
                    }
                )

                guard requestCoordinator.begin(generation: generation, startedAt: startedAt) else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                pendingRequest = PendingRequest(
                    generation: generation,
                    manager: manager,
                    delegate: delegate,
                    continuation: continuation
                )
                manager.delegate = delegate
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: Self.timeoutNanoseconds)
                    guard !Task.isCancelled else { return }
                    self?.handle(.deadlineReached(generation: generation))
                }
                if Task.isCancelled {
                    handle(.cancelled(generation: generation))
                } else {
                    manager.requestLocation()
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.handle(.cancelled(generation: generation))
            }
        }
    }

    private func didUpdateLocations(_ locations: [CLLocation], generation: UUID) {
        guard pendingRequest?.generation == generation else { return }

        let now = Date()
        for location in locations.reversed() {
            guard CLLocationCoordinate2DIsValid(location.coordinate),
                  location.horizontalAccuracy >= 0
            else { continue }

            let decision = requestCoordinator.handle(
                .location(
                    generation: generation,
                    capturedAt: location.timestamp,
                    now: now
                )
            )
            guard decision == .resolveLocation else { continue }
            resolve(location, generation: generation)
            return
        }
        // Cached, future-skewed, or invalid samples do not finish the request.
        // Its original generation-stamped five-second deadline stays active.
    }

    private func resolve(_ location: CLLocation, generation: UUID) {
        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let addressLine = Self.addressLine(from: placemarks?.first)
                let sample = EmergencyLocationSample(
                    addressLine: addressLine,
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    accuracyM: location.horizontalAccuracy,
                    capturedAt: ISO8601DateFormatter().string(from: location.timestamp)
                )
                self.handle(.resolved(generation: generation, outcome: .success(sample)))
            }
        }
    }

    private func authorizationDidChange(generation: UUID) {
        guard !authorization.canReadLocation else { return }
        handle(.authorizationUnavailable(generation: generation))
    }

    private func handle(_ event: EmergencyLocationRequestCoordinator.Event) {
        let decision = requestCoordinator.handle(event)
        guard case let .complete(outcome) = decision,
              let request = pendingRequest,
              request.generation == event.generation
        else { return }

        request.manager.delegate = nil
        pendingRequest = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        if outcome == .unavailable {
            geocoder.cancelGeocode()
        }
        request.continuation.resume(returning: outcome)
    }

    private static func addressLine(from placemark: CLPlacemark?) -> String? {
        guard let placemark else { return nil }

        let rawAddress: String
        if let postalAddress = placemark.postalAddress {
            rawAddress = CNPostalAddressFormatter.string(from: postalAddress, style: .mailingAddress)
        } else {
            rawAddress = [
                placemark.name,
                placemark.thoroughfare,
                placemark.subThoroughfare,
                placemark.locality,
                placemark.administrativeArea,
                placemark.country,
            ]
            .compactMap { $0 }
            .joined(separator: " ")
        }

        let normalized = rawAddress
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return normalized.isEmpty ? nil : normalized
    }
}

@MainActor
private final class LocationRequestDelegate: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let generation: UUID
    private let onLocations: (UUID, [CLLocation]) -> Void
    private let onFailure: (UUID) -> Void
    private let onAuthorizationChange: (UUID) -> Void

    init(
        generation: UUID,
        onLocations: @escaping (UUID, [CLLocation]) -> Void,
        onFailure: @escaping (UUID) -> Void,
        onAuthorizationChange: @escaping (UUID) -> Void
    ) {
        self.generation = generation
        self.onLocations = onLocations
        self.onFailure = onFailure
        self.onAuthorizationChange = onAuthorizationChange
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        onLocations(generation, locations)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        onFailure(generation)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorizationChange(generation)
    }
}
