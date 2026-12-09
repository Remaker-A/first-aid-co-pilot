import FirstAidDispatch
import FirstAidDomain
import Foundation

/// A single mutable slot, shared by reference between the sink closures (which
/// write into it during `deliver`) and the view model (which reads it right
/// after `dispatcher.dispatch(...)` returns). Explicit instead of relying on
/// implicit local-variable capture semantics, so the sharing is obvious to a
/// reader.
private final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Owns the one `GuidanceDispatcher` instance for the app's lifetime.
///
/// Built once (not per-action): `LiveHapticSink` tracks running/bpm state
/// across calls and owns a `CHHapticEngine`, so a fresh dispatcher per tap
/// would lose that state and restart the engine every time -- the same
/// "fresh dispatcher per independent unit of work, never per action" rule
/// documented for `HapticSink` in the FirstAidCore port.
@MainActor
public final class DispatchViewModel: ObservableObject {
    @Published public var uiPayload: JSONValue?
    @Published public var log: [String] = []
    @Published public var toolDetail: (type: String, detail: JSONValue)?

    private let dispatcher: GuidanceDispatcher
    private let uiPayloadBox = Box<JSONValue?>(nil)
    private let toolDetailBox = Box<(String, JSONValue)?>(nil)

    public init() {
        let box1 = uiPayloadBox
        let box2 = toolDetailBox
        let uiSink = LiveUiSink { payload in box1.value = payload }
        let ttsSink = LiveTtsSink()
        let hapticSink = LiveHapticSink()
        let toolSink = LiveToolSink { type, detail in box2.value = (type, detail) }
        self.dispatcher = GuidanceDispatcher(sinks: [uiSink, ttsSink, hapticSink, toolSink])
    }

    public func dispatch(_ preset: DemoActionCatalog.Preset) {
        toolDetailBox.value = nil
        do {
            let result = try dispatcher.dispatch(preset.action)
            uiPayload = uiPayloadBox.value
            if let detail = toolDetailBox.value {
                toolDetail = detail
            }
            appendLog("已派发: \(preset.label) -> channels: \(result.channels.joined(separator: ", "))")
            if !result.warnings.isEmpty {
                appendLog("  警告: \(result.warnings.joined(separator: ", "))")
            }
        } catch {
            appendLog("派发失败: \(preset.label) -> \(error)")
        }
    }

    /// Not real intent classification. A small keyword router over the
    /// canned preset catalog, so free text still demonstrates a real sink
    /// pipeline without pretending `FastIntentClassifier` is wired in.
    public func dispatchFreeText(_ text: String) {
        let preset: DemoActionCatalog.Preset
        if text.contains("按压") || text.lowercased().contains("cpr") {
            preset = DemoActionCatalog.startCprLoop
        } else if text.contains("120") || text.contains("呼叫") || text.contains("急救") {
            preset = DemoActionCatalog.mockEmergencyCall
        } else if text.contains("分享") || text.contains("视频") {
            preset = DemoActionCatalog.shareVideoUnconfirmed
        } else {
            preset = DemoActionCatalog.unknownIntentFallback
        }
        appendLog("(关键词匹配，非真实意图识别) \"\(text)\" -> \(preset.label)")
        dispatch(preset)
    }

    private func appendLog(_ line: String) {
        log.insert(line, at: 0)
    }
}
