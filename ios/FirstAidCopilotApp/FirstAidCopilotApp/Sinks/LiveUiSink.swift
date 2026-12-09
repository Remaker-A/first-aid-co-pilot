import Foundation
import FirstAidDispatch
import FirstAidDomain

/// Real UI channel: composes the ported `UiSink` for payload construction and
/// mirrors the latest payload into a callback the view model can publish to
/// SwiftUI. No Apple framework beyond Foundation is needed here -- the actual
/// rendering happens in `ContentView`, driven by the published payload.
public final class LiveUiSink: GuidanceSink {
    public let name = "ui"

    private let inner: UiSink
    private let onPayload: (JSONValue?) -> Void

    public init(inner: UiSink = UiSink(), onPayload: @escaping (JSONValue?) -> Void) {
        self.inner = inner
        self.onPayload = onPayload
    }

    public func supports(_ action: JSONValue) -> Bool {
        inner.supports(action)
    }

    public func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery {
        let delivery = inner.deliver(action, context: context)
        onPayload(delivery.payload)
        return delivery
    }
}
