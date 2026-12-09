import FirstAidLiveCore
import XCTest

final class EmergencyLocationServicePolicyTests: XCTestCase {
    private let generationA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let generationB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
    private let startedAt = Date(timeIntervalSince1970: 1_000)

    func testStaleAndFutureCallbacksStayPendingUntilFreshLocationResolves() {
        var coordinator = EmergencyLocationRequestCoordinator()
        coordinator.begin(generation: generationA, startedAt: startedAt)

        XCTAssertEqual(
            coordinator.handle(
                .location(
                    generation: generationA,
                    capturedAt: startedAt.addingTimeInterval(-1.001),
                    now: startedAt.addingTimeInterval(0.5)
                )
            ),
            .ignore
        )
        XCTAssertEqual(
            coordinator.handle(
                .location(
                    generation: generationA,
                    capturedAt: startedAt.addingTimeInterval(1.501),
                    now: startedAt.addingTimeInterval(0.5)
                )
            ),
            .ignore
        )
        XCTAssertTrue(coordinator.isPending(generationA))

        XCTAssertEqual(
            coordinator.handle(
                .location(
                    generation: generationA,
                    capturedAt: startedAt.addingTimeInterval(0.25),
                    now: startedAt.addingTimeInterval(0.5)
                )
            ),
            .resolveLocation
        )
        XCTAssertTrue(coordinator.isPending(generationA))

        let outcome = successfulOutcome(capturedAt: startedAt.addingTimeInterval(0.25))
        XCTAssertEqual(
            coordinator.handle(.resolved(generation: generationA, outcome: outcome)),
            .complete(outcome)
        )
        XCTAssertFalse(coordinator.isPending(generationA))
    }

    func testStaleCallbackStaysPendingUntilOriginalDeadline() {
        var coordinator = EmergencyLocationRequestCoordinator()
        coordinator.begin(generation: generationA, startedAt: startedAt)

        XCTAssertEqual(
            coordinator.handle(
                .location(
                    generation: generationA,
                    capturedAt: startedAt.addingTimeInterval(-10),
                    now: startedAt.addingTimeInterval(0.5)
                )
            ),
            .ignore
        )
        XCTAssertTrue(coordinator.isPending(generationA))
        XCTAssertEqual(
            coordinator.handle(.deadlineReached(generation: generationA)),
            .complete(.unavailable)
        )
        XCTAssertFalse(coordinator.isPending(generationA))
    }

    func testOldGenerationEventsCannotFinishOrFailActiveGeneration() {
        var coordinator = EmergencyLocationRequestCoordinator()
        coordinator.begin(generation: generationA, startedAt: startedAt)
        XCTAssertEqual(
            coordinator.handle(.deadlineReached(generation: generationA)),
            .complete(.unavailable)
        )

        coordinator.begin(generation: generationB, startedAt: startedAt.addingTimeInterval(10))
        XCTAssertEqual(coordinator.handle(.failure(generation: generationA)), .ignore)
        XCTAssertEqual(
            coordinator.handle(
                .resolved(
                    generation: generationA,
                    outcome: successfulOutcome(capturedAt: startedAt)
                )
            ),
            .ignore
        )
        XCTAssertTrue(coordinator.isPending(generationB))
        XCTAssertEqual(
            coordinator.handle(.authorizationUnavailable(generation: generationB)),
            .complete(.unavailable)
        )
    }

    func testCompetingTerminalEventsProduceExactlyOneCompletion() {
        let winners: [EmergencyLocationRequestCoordinator.Event] = [
            .resolved(
                generation: generationA,
                outcome: successfulOutcome(capturedAt: startedAt)
            ),
            .failure(generation: generationA),
            .deadlineReached(generation: generationA),
            .cancelled(generation: generationA),
        ]

        for winner in winners {
            var coordinator = EmergencyLocationRequestCoordinator()
            coordinator.begin(generation: generationA, startedAt: startedAt)
            XCTAssertEqual(
                coordinator.handle(
                    .location(
                        generation: generationA,
                        capturedAt: startedAt,
                        now: startedAt
                    )
                ),
                .resolveLocation
            )

            let decisions = ([winner] + winners).map { coordinator.handle($0) }
            XCTAssertEqual(
                decisions.filter(\.isCompletion).count,
                1,
                "winner: \(winner)"
            )
            XCTAssertFalse(coordinator.isPending(generationA))
        }
    }

    func testRepeatedStartupCallsInvokeAuthorizationRequestOnce() {
        var gate = EmergencyLocationInitialAuthorizationGate()
        var requestCount = 0

        gate.requestIfNeeded(authorization: .notDetermined) { requestCount += 1 }
        gate.requestIfNeeded(authorization: .notDetermined) { requestCount += 1 }

        XCTAssertEqual(requestCount, 1)
        XCTAssertTrue(gate.didRequestInitialAuthorization)
    }

    private func successfulOutcome(capturedAt: Date) -> EmergencyLocationFetchOutcome {
        .success(
            EmergencyLocationSample(
                addressLine: nil,
                latitude: 31.2304,
                longitude: 121.4737,
                accuracyM: 8,
                capturedAt: ISO8601DateFormatter().string(from: capturedAt)
            )
        )
    }
}

private extension EmergencyLocationRequestCoordinator.Decision {
    var isCompletion: Bool {
        if case .complete = self { return true }
        return false
    }
}
