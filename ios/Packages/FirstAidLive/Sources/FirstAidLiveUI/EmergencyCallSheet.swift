#if os(iOS)
import FirstAidDomain
import Foundation
import SwiftUI

/// What the rescuer sees when the coach reaches "call 120".
///
/// **This never places a call.** The tool behind it (`EmergencyCallDemoTool`) is a
/// deliberate mock carrying `demo_only: true` and `no_real_dial_from_node: true`,
/// and this screen keeps that contract: it counts down, it says 「已模拟接通」,
/// and no telephony API is touched anywhere in the path.
///
/// The two payloads it shows come from different places and must not be confused:
///
/// - **`briefing`** is the script the rescuer reads to the dispatcher, generated
///   by `CallBrief.generateCallBrief` and attached to the *action*. This is the
///   only thing on screen in large type.
/// - **`demoDetail`** is `EmergencyCallDemoTool`'s output: dial mode, target,
///   audit flags, and an English `visible_script` describing what a real Android
///   integration *would* do. It is for whoever is reviewing the demo, so it lives
///   in a collapsed section.
///
/// Showing `demoDetail.visible_script` as the briefing -- which is the obvious
/// mistake, since it is the only thing in the tool payload that looks like a
/// script -- puts "Open dialer target: 120" in front of someone trying to
/// describe a cardiac arrest.
public struct EmergencyCallSheet: View {

    /// Seconds before the simulated call "connects". Long enough to start reading
    /// the script, short enough not to feel like an obstacle.
    private static let countdownSeconds = 3

    private let briefing: JSONValue?
    private let demoDetail: JSONValue
    private let onLocationRefresh: @MainActor () async -> Void
    private let onDismiss: () -> Void

    @State private var remaining = EmergencyCallSheet.countdownSeconds
    @State private var cancelled = false
    @Environment(\.dismiss) private var dismiss

    public init(
        briefing: JSONValue?,
        demoDetail: JSONValue,
        onLocationRefresh: @escaping @MainActor () async -> Void = {},
        onDismiss: @escaping () -> Void
    ) {
        self.briefing = briefing
        self.demoDetail = demoDetail
        self.onLocationRefresh = onLocationRefresh
        self.onDismiss = onDismiss
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    demoBanner
                    dialButton
                    status
                    scriptCard
                    disclosures
                }
                .padding()
            }
            .navigationTitle("呼叫 120")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !scriptText.isEmpty {
                        ShareLink(item: scriptText) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { finish() }
                }
            }
        }
        // Half height by default, and the coach screen stays live behind it.
        //
        // This is the single-rescuer case and it is not an edge case: the person
        // reading this script is the same person doing compressions. A full-screen
        // sheet hides the instruction and the metronome for exactly as long as the
        // call takes. At `.medium` the script is readable and the beat is still
        // visible and tappable underneath.
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .task {
            async let countdown: Void = runCountdown()
            async let locationRefresh: Void = onLocationRefresh()
            _ = await (countdown, locationRefresh)
        }
    }

    /// The real call. Everything else on this screen is a simulation; this is not.
    ///
    /// The demo tool deliberately never dials, which is correct for a demo and
    /// useless to someone kneeling next to a patient. Handing the rescuer a real
    /// dialler costs one `Link` and is the difference between a rehearsal and a
    /// resuscitation.
    @ViewBuilder
    private var dialButton: some View {
        if let url = URL(string: "tel://120") {
            Link(destination: url) {
                Label("拨打 120", systemImage: "phone.fill")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 60)
            }
            .background(Color.red)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityHint("使用系统电话拨打急救电话")
        }
    }

    // MARK: - Sections

    private var demoBanner: some View {
        Label(
            "演示模式：不会真正拨打任何号码。请自行拨打当地急救电话。",
            systemImage: "exclamationmark.triangle.fill"
        )
        .font(.footnote.bold())
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var status: some View {
        if cancelled {
            Text("已取消").font(.title2.bold()).foregroundStyle(.secondary)
        } else if remaining > 0 {
            HStack(spacing: 12) {
                ProgressView()
                Text("模拟拨号中… \(remaining)").font(.title2.bold())
                Spacer()
                Button("取消") { cancelled = true }.buttonStyle(.bordered)
            }
        } else {
            // Deliberately not green, and 「模拟」 leads.
            //
            // A green "connected" badge is the one thing on this screen that could
            // convince a rescuer the call is already handled, which would cost the
            // patient the entire response time. The simulation is a rehearsal of
            // the script, not of the call.
            Label("模拟完成 — 请按上方按钮真正拨打，并照下面念给调度员", systemImage: "text.bubble.fill")
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var scriptCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("播报稿").font(.caption).foregroundStyle(.secondary)
            if scriptText.isEmpty {
                // Not a cosmetic gap: an empty script means `LiveSession` was built
                // without a `callBriefGenerator`, so S5 has nothing to hand over.
                Text("（本轮没有生成播报稿 — 检查 LiveSession 的 callBriefGenerator）")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                // Large, because it is meant to be read aloud under stress.
                Text(scriptText)
                    .font(.system(size: 22, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.blue.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// Both payloads verbatim, collapsed. Pretty-printed rather than curated so a
    /// reviewer can confirm the audit flags without a debugger, and so a field
    /// this screen has not been taught about is never silently dropped.
    private var disclosures: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let briefing {
                DisclosureGroup("完整播报数据 (call_brief)") {
                    monospaced(Self.prettyJSON(briefing))
                }
            }
            DisclosureGroup("演示细节（不会真拨号）") {
                monospaced(Self.prettyJSON(demoDetail))
            }
        }
        .font(.caption)
    }

    private func monospaced(_ text: String) -> some View {
        Text(text)
            .font(.caption2.monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    // MARK: - Behaviour

    private func runCountdown() async {
        while remaining > 0 && !cancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !cancelled else { return }
            remaining -= 1
        }
    }

    private func finish() {
        onDismiss()
        dismiss()
    }

    // MARK: - Payload probing

    /// The dispatcher script.
    ///
    /// `script` is what `AgentTurnRunner` reads off the call brief
    /// (`callBrief["script"]`), so it is checked first; the rest are fallbacks for
    /// the shapes the brief has carried at other points. Deliberately never falls
    /// back to `demoDetail` -- see the type comment.
    private var scriptText: String {
        guard let briefing else { return "" }
        if let script = briefing["script"]?.stringValue, !script.isEmpty { return script }
        if let text = briefing["text"]?.stringValue, !text.isEmpty { return text }
        if let lines = briefing["lines"]?.arrayValue {
            let joined = lines.compactMap(\.stringValue).joined(separator: "\n")
            if !joined.isEmpty { return joined }
        }
        if let text = briefing.stringValue, !text.isEmpty { return text }
        return ""
    }

    private static func prettyJSON(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard
            let data = try? encoder.encode(value),
            let text = String(data: data, encoding: .utf8)
        else { return "（无法序列化）" }
        return text
    }
}
#endif
