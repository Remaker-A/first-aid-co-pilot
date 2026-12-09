#if os(iOS)
import FirstAidDispatch
import FirstAidDomain
import FirstAidLiveCore
import FirstAidLiveUI
import Testing

@testable import FirstAidLiveUI

@Suite("Proactive cue clock integration")
@MainActor
struct ProactiveCueTickerIntegrationTests {

    @Test("Entering CPR schedules the AED cue without a camera frame")
    func cprClockDeliversAedCueWithoutVision() async throws {
        let clock = MutableClock(epochMs: 1_767_225_600_000)
        let deliverer = RecordingProactiveCueDeliverer()
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            clock: clock,
            idGenerator: SequentialIDGenerator(),
            proactiveDeliverer: deliverer
        )

        viewModel.start()
        clock.advance(ms: 10_000)
        viewModel.tap(.markSceneSafe)
        clock.advance(ms: 10_000)
        viewModel.tap(.markUnresponsive)
        clock.advance(ms: 10_000)
        viewModel.tap(.markNoNormalBreathing)
        clock.advance(ms: 10_000)
        viewModel.submitIntent(.suspectedCardiacArrest)
        clock.advance(ms: 10_000)
        viewModel.tap(.markEmergencyCalled)
        clock.advance(ms: 10_000)
        viewModel.tap(.markCprReady)
        #expect(viewModel.ui.stage == .s7CprLoop)

        clock.advance(ms: ProactiveCoach.aedDelayMs)
        try await Task.sleep(nanoseconds: 1_200_000_000)

        #expect(deliverer.delivered.map(\.kind) == [.aedReminder])
        #expect(deliverer.delivered.first?.text == "如有旁人，请尽快取 AED；你继续按压。")
        #expect(viewModel.proactiveCueText == "如有旁人，请尽快取 AED；你继续按压。")
        #expect(viewModel.ui.stage == .s7CprLoop)
    }
}

@MainActor
private final class RecordingProactiveCueDeliverer: ProactiveCueDelivering {
    struct Delivery: Equatable {
        let kind: ProactiveCue.Kind
        let text: String
    }

    var canDeliverProactiveCue = true
    private(set) var delivered: [Delivery] = []

    func deliverProactiveCue(_ cue: ProactiveCue, text: String) -> Bool {
        delivered.append(Delivery(kind: cue.kind, text: text))
        return true
    }
}
#endif
