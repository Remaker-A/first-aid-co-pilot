#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// The bottom dock: the voice control, the camera toggle, and the typed fallback.
///
/// Pinned with `safeAreaInset`, so expanding the text field pushes the body's
/// content padding down instead of covering the instruction. Android reserves a
/// fixed 132dp gutter and then has to special-case the expanded height; here the
/// system does it.
struct VoiceDock: View {
    @ObservedObject var vm: LiveSessionViewModel
    @Binding var inputExpanded: Bool
    @Binding var showingCameraSetup: Bool
    @State private var typed = ""
    @FocusState private var fieldFocused: Bool

    private var flowStarted: Bool { vm.ui.stage != .s0Init }
    private var voiceEnabled: Bool {
        vm.ui.voiceTurnPhase != .off && vm.ui.voiceTurnPhase != .error
    }

    var body: some View {
        VStack(spacing: FASpace.item) {
            recentOpenQuestionEntry
            primaryRow
            heardLine
            controlRow
        }
        .padding(FASpace.item)
        .faCard()
        .padding(.horizontal, FASpace.item)
    }

    @ViewBuilder
    private var recentOpenQuestionEntry: some View {
        if vm.showsOpenQuestionInVoiceDock, let card = vm.openQuestionCard {
            HStack(alignment: .top, spacing: FASpace.tight) {
                Image(systemName: "questionmark.bubble.fill")
                    .foregroundStyle(FAColor.info)
                    .padding(.top, 2)
                Text(card.displayAnswer)
                    .faLabel()
                    .foregroundStyle(FAColor.textSecondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, FASpace.item)
            .padding(.vertical, FASpace.tight)
            .frame(minHeight: FASize.minTouch)
            .overlay(
                RoundedRectangle(cornerRadius: FARadius.button, style: .continuous)
                    .strokeBorder(FAColor.cardStroke, lineWidth: 1)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("急救问答，\(card.displayAnswer)")
        }
    }

    /// What the recogniser is hearing, live.
    ///
    /// Without this the microphone is a black box: the button says 「停止聆听」
    /// and nothing else on screen ever changes, so a rescuer cannot tell speech
    /// that was misheard from speech that was never picked up at all -- and
    /// neither can anyone testing the build. The previous screen showed this and
    /// rebuilding around attention modes dropped it.
    ///
    /// Non-final by definition: `partialTranscript` is the running hypothesis and
    /// is never reduced. It is styled quietly for exactly that reason -- it is
    /// what the phone *thinks* it heard, not a fact anyone has acted on.
    @ViewBuilder
    private var heardLine: some View {
        if !vm.ui.partialTranscript.isEmpty {
            HStack(spacing: FASpace.tight) {
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FAColor.progress)
                Text(vm.ui.partialTranscript)
                    .faBody()
                    .foregroundStyle(FAColor.textSecondary)
                    .opacity(isLockedTranscript ? 0.62 : 1)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("听到：\(vm.ui.partialTranscript)")
        }
    }

    // MARK: - Primary action

    /// The engine's button, or the supplementary tap for a stage it forgot one for.
    @ViewBuilder
    private var primaryRow: some View {
        if !flowStarted {
            PrimaryActionButton(label: "开始急救") { vm.start() }
        } else if let button = vm.ui.primaryButton {
            PrimaryActionButton(label: button.label, tint: FAColor.banner(vm.ui.banner)) {
                vm.tap(button.action)
            }
        } else if let item = SupplementaryActions.forStage(vm.ui.stage)
            .first(where: { $0.prominence == .primary })
        {
            PrimaryActionButton(label: item.label) { vm.submitIntent(item.intent) }
        }
    }

    // MARK: - Controls

    @ViewBuilder
    private var controlRow: some View {
        if inputExpanded {
            expandedInput
        } else {
            collapsedControls
        }
    }

    private var collapsedControls: some View {
        HStack(spacing: FASpace.tight) {
            Button {
                toggleMic()
            } label: {
                VStack(spacing: 1) {
                    Text(voiceActionLabel)
                        .faTitle()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if vm.ui.voiceTurnPhase != .off {
                        Text(voiceStatusLabel)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .opacity(0.82)
                    }
                }
                .foregroundStyle(FAColor.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: FASize.primaryControl)
            }
            .background(voiceTint)
            .clipShape(RoundedRectangle(cornerRadius: FARadius.button, style: .continuous))
            .accessibilityLabel(
                vm.ui.voiceTurnPhase == .off
                    ? voiceActionLabel
                    : "\(voiceActionLabel)，\(voiceStatusLabel)"
            )
            .accessibilityHint(voiceEnabled ? "点按关闭语音" : "点按开启连续语音")

            VoiceLevelDot(phase: vm.ui.voiceTurnPhase)

            // The only way to turn the camera on. Without it the compression
            // metrics can never populate on a fresh install, because nothing else
            // calls `enableCamera()`.
            dockChip(vm.cameraRunning ? vm.cameraConfiguration.modeLabel : "镜头") {
                showingCameraSetup = true
            }

            dockChip("输入") {
                inputExpanded = true
                fieldFocused = true
            }
        }
    }

    private var expandedInput: some View {
        HStack(spacing: FASpace.tight) {
            TextField("例如：他没有反应", text: $typed)
                .faBody()
                .foregroundStyle(FAColor.textPrimary)
                .padding(.horizontal, FASpace.item)
                .frame(height: FASize.minTouch)
                .background(FAColor.surfaceVariant)
                .clipShape(RoundedRectangle(cornerRadius: FARadius.button, style: .continuous))
                .focused($fieldFocused)
                .submitLabel(.send)
                .onSubmit(send)

            dockChip("发送", tint: FAColor.progress, action: send)
            dockChip("收起") {
                inputExpanded = false
                fieldFocused = false
            }
        }
    }

    private func dockChip(
        _ label: String, tint: Color = FAColor.textSecondary, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .faLabel()
                .foregroundStyle(tint)
                .lineLimit(1)
                .padding(.horizontal, FASpace.item)
                .frame(minWidth: FASize.minTouch, minHeight: FASize.minTouch)
        }
        .overlay(
            RoundedRectangle(cornerRadius: FARadius.button, style: .continuous)
                .strokeBorder(FAColor.cardStroke, lineWidth: 1)
        )
        .accessibilityLabel(label)
    }

    // MARK: - Behaviour

    private func toggleMic() {
        if voiceEnabled {
            vm.disableMicrophone()
        } else {
            Task { await vm.enableMicrophone() }
        }
    }

    private func send() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Takes the same path a final ASR result does, minus the gate: typed text
        // is deliberate, so it can never be a duplicate or the coach self-hearing.
        vm.submitTranscript(text)
        typed = ""
        inputExpanded = false
        fieldFocused = false
    }

    private var voiceActionLabel: String {
        voiceEnabled ? "关闭语音" : "开启语音"
    }

    private var voiceStatusLabel: String {
        switch vm.ui.voiceTurnPhase {
        case .off: return "开启语音"
        case .listening: return "聆听中"
        case .capturing: return "正在听…"
        case .finalizing, .awaitingResponse: return "正在理解…"
        case .speaking: return "播报中"
        case .cooldown: return "即将继续聆听"
        case .error: return "麦克风错误"
        }
    }

    private var voiceTint: Color {
        switch vm.ui.voiceTurnPhase {
        case .off: return FAColor.info
        case .listening, .capturing: return FAColor.critical
        case .finalizing, .awaitingResponse, .cooldown: return FAColor.progress
        case .speaking: return FAColor.warning
        case .error: return FAColor.critical
        }
    }

    private var isLockedTranscript: Bool {
        vm.ui.voiceTurnPhase == .finalizing || vm.ui.voiceTurnPhase == .awaitingResponse
    }
}

/// A dot that grows while the microphone is live.
private struct VoiceLevelDot: View {
    let phase: VoiceTurnPhase

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.22))
                .frame(width: 34, height: 34)
            Circle()
                .fill(tint)
                .frame(width: 14, height: 14)
        }
        .accessibilityHidden(true)
    }

    private var tint: Color {
        switch phase {
        case .listening, .capturing: return FAColor.progress
        case .finalizing, .awaitingResponse, .cooldown: return FAColor.info
        case .speaking: return Color(hex: 0xA78BFA)
        case .error: return FAColor.critical
        case .off: return FAColor.textTertiary
        }
    }
}
#endif
