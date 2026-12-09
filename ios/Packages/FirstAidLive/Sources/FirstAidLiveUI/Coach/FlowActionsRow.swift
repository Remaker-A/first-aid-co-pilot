#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// Every branch the rescuer can take that the engine did not put a button on.
///
/// Three sources, one row, so there is exactly one place on screen to look for
/// "something changed in the room":
///
/// - `SupplementaryActions` — the stage-specific optional intents (「AED 到了」).
/// - **Handover** — paramedics arrived. This is not an intent: it goes through
///   `requestHandover()`, which submits `handover_requested` and jumps to S9 from
///   wherever the session is.
/// - **The report** — reachable again after the sheet has been dismissed once.
///
/// The handover button is the reason this file exists. It was present in the
/// screen this one replaced, and rebuilding around attention modes dropped it:
/// `requestHandover()` had no caller at all, so S9 was unreachable and no report
/// could ever be generated. Everything else here is a convenience; that was a
/// dead end in the middle of the protocol.
///
/// Rendered at `.optional` weight throughout — see
/// `SupplementaryActions.Prominence`. These are detours, and one of them ends the
/// resuscitation; none of them should compete with the instruction.
struct FlowActionsRow: View {
    @ObservedObject var vm: LiveSessionViewModel
    let onShowReport: () -> Void

    private var supplementary: [SupplementaryActions.Item] {
        SupplementaryActions.forStage(vm.ui.stage).filter { $0.prominence == .optional }
    }

    /// Available from the moment the flow starts until it has already handed over.
    /// Paramedics can arrive at any point, including before compressions.
    private var showsHandover: Bool {
        vm.ui.stage != .s0Init && vm.ui.stage != .s9Handover
    }

    private var isEmpty: Bool {
        supplementary.isEmpty && !showsHandover && !vm.ui.handoverReportReady
    }

    var body: some View {
        if !isEmpty {
            // A plain `HStack`, deliberately, after a custom `Layout` here shipped
            // a bug worse than the one it was written to prevent.
            //
            // That layout measured with `proposal.width ?? .infinity`. SwiftUI
            // probes children with an unspecified proposal, so it reported the
            // full unwrapped width, was then given exactly that, and placed the
            // second control past the screen edge -- where the parent's horizontal
            // padding clipped it. On device that read as 「急救员到达」 simply not
            // existing at S7: the one control that reaches the handover, silently
            // absent from the stage a rescuer spends the longest in.
            //
            // Three short labels fit across a 393pt screen with room to spare, and
            // the shrink-to-fit below covers the rest. Predictable beats clever.
            HStack(spacing: FASpace.tight) {
                ForEach(supplementary) { item in
                    SecondaryActionButton(label: item.label) { vm.submitIntent(item.intent) }
                }
                if showsHandover {
                    SecondaryActionButton(label: "急救员到达") { vm.requestHandover() }
                }
                if vm.ui.handoverReportReady {
                    SecondaryActionButton(label: "交接报告", tint: FAColor.progress) {
                        onShowReport()
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}
#endif
