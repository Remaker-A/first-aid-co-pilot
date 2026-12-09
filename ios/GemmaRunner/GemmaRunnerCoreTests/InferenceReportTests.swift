import Foundation
import Testing
@testable import GemmaRunnerCore

@Suite("Inference report")
struct InferenceReportTests {

    /// `XCTAssertEqual(_:_:accuracy:)` has no swift-testing equivalent, so the
    /// tolerance is written out. It is still needed: these are `Double`
    /// millisecond differences derived from `TimeInterval` subtraction, which
    /// does not land on exact integers.
    @Test("Durations are derived from the recorded instants")
    func derivesLoadAndGenerationDurationsFromRecordedInstants() {
        let start = Date(timeIntervalSince1970: 100)
        let ready = Date(timeIntervalSince1970: 108.25)
        let firstToken = Date(timeIntervalSince1970: 109.0)
        let completed = Date(timeIntervalSince1970: 112.5)

        let report = InferenceReport(
            modelLoadStartedAt: start,
            modelReadyAt: ready,
            firstTokenAt: firstToken,
            completedAt: completed,
            output: "你好"
        )

        #expect(abs(report.loadMilliseconds - 8_250) < 0.001)
        #expect(abs(report.timeToFirstTokenMilliseconds - 750) < 0.001)
        #expect(abs(report.generationMilliseconds - 4_250) < 0.001)
        #expect(report.output == "你好")
    }
}
