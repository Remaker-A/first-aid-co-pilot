import FirstAidDispatch
import FirstAidDomain

/// Real tool channel: composes the ported `ToolSink` for its branch logic
/// (critical/share/confirmation-request/default) and payload -- including the
/// full `EmergencyCallDemoTool` detail object, which is already a faithful,
/// never-dials-a-real-number mock, so no new safety work is needed here.
///
/// On top of that payload, surfaces each tool's `detail` (a free-text string
/// for the confirmation-request branch, or the full emergency-call-demo
/// object for the critical branch) through a callback so the app can show it
/// in an alert/sheet -- otherwise a tool action would only be visible in the
/// log, which defeats the point of a sink demo.
public final class LiveToolSink: GuidanceSink {
    public let name = "tool"

    private let inner: ToolSink
    private let onToolDetail: (String, JSONValue) -> Void

    public init(inner: ToolSink = ToolSink(), onToolDetail: @escaping (String, JSONValue) -> Void) {
        self.inner = inner
        self.onToolDetail = onToolDetail
    }

    public func supports(_ action: JSONValue) -> Bool {
        inner.supports(action)
    }

    public func deliver(_ action: JSONValue, context: DispatchContext) -> Delivery {
        let delivery = inner.deliver(action, context: context)
        guard let tools = delivery.payload?["tools"]?.arrayValue else { return delivery }
        for tool in tools {
            guard let detail = tool["detail"], detail != .null else { continue }
            let type = tool["type"]?.stringValue ?? "tool"
            onToolDetail(type, detail)
        }
        return delivery
    }
}
