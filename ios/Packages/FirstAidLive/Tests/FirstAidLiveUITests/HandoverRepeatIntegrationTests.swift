#if os(iOS)
import FirstAidDispatch
import FirstAidDomain
import FirstAidLiveUI
import Testing

@testable import FirstAidLiveUI

@Suite("Handover one-shot delivery")
@MainActor
struct HandoverRepeatIntegrationTests {
    @Test("repeated arrival input never speaks the arrival announcement twice")
    func repeatedArrivalIsSilent() {
        let tts = RecordingTtsSink()
        let dispatcher = GuidanceDispatcher(sinks: [
            UiSink(), tts, HapticSink(), ToolSink(),
        ])
        let viewModel = LiveSessionViewModel(dispatcher: dispatcher)
        viewModel.start()

        viewModel.requestHandover()
        viewModel.requestHandover()
        viewModel.submitIntent(.paramedicsArrived)

        #expect(tts.texts.filter { $0.contains("急救员到达") }.count == 1)
        #expect(tts.texts.filter { $0.contains("交接报告已生成") }.count == 1)
        #expect(viewModel.ui.stage == .s9Handover)
    }
}

private final class RecordingTtsSink: GuidanceSink {
    let name = "tts"
    private let inner = TtsSink()
    private(set) var texts: [String] = []

    func supports(_ action: JSONValue) -> Bool {
        inner.supports(action)
    }

    func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery {
        let delivery = inner.deliver(action, context: context)
        if let text = delivery.payload?["text"]?.stringValue, !text.isEmpty {
            texts.append(text)
        }
        return delivery
    }
}
#endif
