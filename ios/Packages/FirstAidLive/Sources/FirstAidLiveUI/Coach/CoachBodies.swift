#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// Before the flow starts. One thing to do, and it is enormous.
struct EntryBody: View {
    let onStart: () -> Void
    let hasReportOnlyHandover: Bool
    let onShowReport: () -> Void
    let onDeleteReport: () -> Void

    var body: some View {
        VStack(spacing: FASpace.section) {
            Spacer(minLength: 0)
            Text("急救\n副驾")
                .faDisplayHero()
                .foregroundStyle(FAColor.textPrimary)
                .multilineTextAlignment(.center)
            Text("按下开始，我会一步一步告诉你怎么做。")
                .faBody()
                .foregroundStyle(FAColor.textSecondary)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
            PrimaryActionButton(label: "开始急救", tint: FAColor.critical, action: onStart)
            if hasReportOnlyHandover {
                SecondaryActionButton(label: "查看最近交接记录", action: onShowReport)
                SecondaryActionButton(
                    label: "立即删除最近交接记录",
                    tint: FAColor.warning,
                    action: onDeleteReport
                )
            }
        }
    }
}

/// Regular guidance: instruction, optional countdown, supporting line.
struct CoachBody: View {
    @ObservedObject var vm: LiveSessionViewModel
    let onShowReport: () -> Void

    var body: some View {
        VStack(spacing: FASpace.section) {
            InstructionSlot(text: vm.ui.mainText, scale: .headline)
            GemmaConfirmationSlot(vm: vm)
            if let card = vm.openQuestionCard {
                OpenQuestionCard(state: card)
            }
            if let prompt = vm.clarifyPrompt {
                ClarifyStrip(prompt: prompt) { vm.tap($0) }
            }
            Spacer(minLength: 0)
            if vm.ui.stage == .s3CheckBreathing {
                BreathingCountdownRing(secondsTotal: 10, resetKey: vm.ui.stage)
            }
            Spacer(minLength: 0)
            FlowActionsRow(vm: vm, onShowReport: onShowReport)
            ResponseStrip(text: vm.secondaryOrTags, speaking: vm.isSpeaking)
        }
    }
}

/// Compressions underway. The rescuer's eyes belong on the patient, so there is
/// one instruction at 62pt, the beat, and the numbers -- nothing to read.
struct EyesOffBody: View {
    @ObservedObject var vm: LiveSessionViewModel
    @ObservedObject var metrics: CprMetricsSource
    let onShowReport: () -> Void

    var body: some View {
        VStack(spacing: FASpace.section) {
            InstructionSlot(text: vm.ui.mainText, scale: .displayHero)
            GemmaConfirmationSlot(vm: vm)

            if let cue = vm.proactiveCueText {
                ProactiveCueStrip(text: cue, gemma: vm.proactiveCueWasGemma)
            }

            if let bpm = vm.ui.metronomeBpm {
                // The one and only beat source. It counts ticks from
                // `LiveHapticSink`, so the ring, the vibration and the click can
                // never drift apart.
                MetronomeBeatView(source: vm.metronome, bpm: bpm)
            }

            CprQualityReadout(metrics: metrics.metrics, stage: vm.ui.stage)

            // The compression correction always stays. It is continuous clinical
            // feedback on what the rescuer's hands are doing right now, and losing
            // it to a transient "I did not catch that" would be a bad trade.
            CprCorrectionHint(metrics: metrics.metrics, engineArrow: vm.ui.correctionArrow)

            // Only the escalated form is added here, and only because it carries a
            // button. The plain re-ask is already spoken aloud, so at S7 it costs
            // vertical space to repeat something the rescuer has just heard --
            // whereas a tap target they were told to press has to be reachable.
            if let prompt = vm.clarifyPrompt, prompt.isTapGuidance {
                ClarifyStrip(prompt: prompt) { vm.tap($0) }
            }

            Spacer(minLength: 0)
            FlowActionsRow(vm: vm, onShowReport: onShowReport)
        }
    }
}

/// Assistance and AED. A glance is enough, and the content sits low so it is
/// under the thumb.
struct GlanceableBody: View {
    @ObservedObject var vm: LiveSessionViewModel
    let onShowReport: () -> Void

    var body: some View {
        VStack(spacing: FASpace.section) {
            Spacer(minLength: 0)
            InstructionSlot(text: vm.ui.mainText, scale: .headline)
            GemmaConfirmationSlot(vm: vm)
            if let card = vm.openQuestionCard {
                OpenQuestionCard(state: card)
            }
            if let prompt = vm.clarifyPrompt {
                ClarifyStrip(prompt: prompt) { vm.tap($0) }
            }
            if vm.isAedAssistance {
                AedChecklistCard()
            }
            FlowActionsRow(vm: vm, onShowReport: onShowReport)
            ResponseStrip(text: vm.secondaryOrTags, speaking: vm.isSpeaking)
        }
    }
}

private struct GemmaConfirmationSlot: View {
    @ObservedObject var vm: LiveSessionViewModel

    var body: some View {
        if let pending = vm.pendingGemmaConfirmation {
            GemmaConfirmationCard(
                pending: pending,
                onConfirm: { vm.confirmPendingGemma(confirmationMethod: "tap") },
                onReject: { vm.rejectPendingGemma(confirmationMethod: "tap") }
            )
        }
    }
}
#endif
