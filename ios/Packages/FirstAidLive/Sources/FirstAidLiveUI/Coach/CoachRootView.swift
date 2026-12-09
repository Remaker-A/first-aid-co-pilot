#if os(iOS)
import FirstAidDomain
import FirstAidLiveCore
import FirstAidReport
import SwiftUI
import UIKit

/// The rescue screen.
///
/// Laid out for someone kneeling over a patient with the phone on the ground.
/// Three things follow from that and shape everything else:
///
/// - **Nothing scrolls.** Content the rescuer would have to reach for is content
///   they will not see. Each attention mode fits one screen or it does not ship.
/// - **Nothing moves.** The instruction lives in a fixed slot in every mode, and
///   supporting views reserve their height, so a rescuer looking up from the
///   patient never has to re-find the text.
/// - **The chrome floats.** The status bar and the dock are attached with
///   `safeAreaInset`, which propagates their height into the body's padding
///   automatically. Android reserves a hard-coded 132dp gutter for the same job,
///   and it stops being correct the moment the dock changes height — which it
///   does, every time the text field expands.
public struct CoachRootView: View {
    @ObservedObject private var viewModel: LiveSessionViewModel
    @ObservedObject private var metrics: CprMetricsSource

    @State private var inputExpanded = false
    @State private var shownReport: ReportBox?
    @State private var showingDiagnostics = false
    @State private var showingCameraSetup = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(viewModel: LiveSessionViewModel) {
        self.viewModel = viewModel
        self.metrics = viewModel.cprMetrics
    }

    private var mode: AttentionMode {
        CoachPresentation.attentionMode(
            stage: viewModel.ui.stage,
            overlayMode: viewModel.ui.visualOverlayMode
        )
    }

    private var flowStarted: Bool { viewModel.ui.stage != .s0Init }

    public var body: some View {
        ZStack {
            FAColor.background.ignoresSafeArea()

            if let candidate = viewModel.recoveryCandidate {
                EmergencyRecoveryCard(
                    candidate: candidate,
                    onContinue: viewModel.confirmRecovery,
                    onReassess: viewModel.startReassessmentFromRecovery,
                    onAbandon: viewModel.abandonRecovery
                )
            } else {
                // `isCprStage` is S4 through S8 -- the whole span from the arrest
                // decision to assistance, not just the compression loop.
                if viewModel.cameraRunning, viewModel.ui.stage.isCprStage, let camera = viewModel.camera {
                    CameraStageLayer(
                        session: camera.session,
                        poseOverlay: viewModel.cprPoseOverlay,
                        configuration: viewModel.cameraConfiguration,
                        onOpenSettings: { showingCameraSetup = true }
                    )
                    .ignoresSafeArea()
                }

                if flowStarted, mode != .eyesOff, !reduceMotion {
                    CoachAmbienceCanvas(
                        tint: FAColor.overlay(viewModel.ui.visualOverlayMode),
                        showsSweep: CoachPresentation.showsRateSweep(viewModel.ui.visualOverlayMode)
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

                body(for: mode)
                    .padding(.horizontal, FASpace.screen)
            }
        }
        .safeAreaInset(edge: .top, spacing: FASpace.tight) {
            if flowStarted, viewModel.recoveryCandidate == nil {
                CoachTopBar(vm: viewModel, metrics: metrics)
                    // Long press, not a tap and not a visible button: the run log
                    // is the only way to see why the camera or the recogniser
                    // failed on a real phone, and it must not be one stray thumb
                    // away from a rescuer doing compressions.
                    .onLongPressGesture(minimumDuration: 1.0) {
                        showingDiagnostics = true
                    }
            }
        }
        .sheet(isPresented: $showingDiagnostics) {
            DiagnosticsSheet(vm: viewModel, metrics: metrics)
        }
        .safeAreaInset(edge: .bottom, spacing: FASpace.tight) {
            if viewModel.recoveryCandidate == nil {
                VoiceDock(
                    vm: viewModel,
                    inputExpanded: $inputExpanded,
                    showingCameraSetup: $showingCameraSetup
                )
            }
        }
        .sheet(isPresented: $showingCameraSetup) {
            CameraGuidanceSetupSheet(vm: viewModel, isPresented: $showingCameraSetup)
        }
        // Outside the content stack on purpose: in Compose z-order is declaration
        // order, so Android's banner can be buried by any layer added after it.
        // Hanging this off the outermost modifier means nothing can cover it.
        .overlay(alignment: .top) { ErrorBannerHost(vm: viewModel) }
        .preferredColorScheme(.dark)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            ScreenBrightness.restore()
        }
        .onChange(of: viewModel.ui.stage) { _, stage in
            ScreenBrightness.apply(for: stage)
        }
        .onChange(of: viewModel.ui.handoverReportReady) { _, ready in
            if ready, let report = viewModel.handoverReport {
                shownReport = ReportBox(report: report)
            }
        }
        .alert("确认患者当前情况", isPresented: cprRecoveryConfirmationBinding) {
            Button("患者仍无反应且无正常呼吸") {
                viewModel.confirmCprRecoveryStillIndicated()
            }
            Button("情况已变 / 不确定", role: .destructive) {
                viewModel.startReassessmentFromRecovery()
            }
        } message: {
            Text("确认后才会重新启动 CPR 节拍。若不确定，请从现场安全检查重新评估。")
        }
        .alert(
            CoachPresentation.toolTitle(viewModel.pendingToolDetail?.type ?? ""),
            isPresented: genericToolBinding
        ) {
            Button("好", role: .cancel) { viewModel.pendingToolDetail = nil }
        } message: {
            Text(toolDetailMessage)
        }
        .sheet(item: emergencyCallBinding) { tool in
            EmergencyCallSheet(
                briefing: tool.briefing,
                demoDetail: tool.detail,
                onLocationRefresh: viewModel.refreshEmergencyCallLocation
            ) {
                viewModel.pendingToolDetail = nil
            }
        }
        // `sheet(item:)` rather than `sheet(isPresented:)`: the latter presents an
        // empty sheet whenever the flag is set before the report exists.
        .sheet(item: $shownReport) { box in
            HandoverReportSheet(
                report: box.report,
                gemmaNarrative: viewModel.handoverNarrativeText
            )
        }
    }

    @ViewBuilder
    private func body(for mode: AttentionMode) -> some View {
        if !flowStarted {
            EntryBody(
                onStart: viewModel.start,
                hasReportOnlyHandover: viewModel.hasReportOnlyHandover,
                onShowReport: showReport,
                onDeleteReport: viewModel.deletePersistedSession
            )
        } else {
            switch mode {
            case .coach:
                CoachBody(vm: viewModel, onShowReport: showReport)
            case .eyesOff:
                EyesOffBody(vm: viewModel, metrics: metrics, onShowReport: showReport)
            case .glanceable:
                GlanceableBody(vm: viewModel, onShowReport: showReport)
            }
        }
    }

    /// Re-opens the report after the automatic presentation has been dismissed.
    /// Without this the S9 report is a one-shot: dismissed once, gone for good.
    private func showReport() {
        guard let report = viewModel.openHandoverReport()
            ?? viewModel.openReportOnlyHandover()
        else { return }
        shownReport = ReportBox(report: report)
    }

    // MARK: - Modal plumbing

    /// Everything except the 120 call, which gets a sheet of its own -- an alert
    /// cannot hold a briefing script meant to be read aloud.
    private var genericToolBinding: Binding<Bool> {
        Binding(
            get: {
                guard let tool = viewModel.pendingToolDetail else { return false }
                return tool.type != LiveSessionViewModel.emergencyCallToolType
            },
            set: { if !$0 { viewModel.pendingToolDetail = nil } }
        )
    }

    private var emergencyCallBinding: Binding<LiveSessionViewModel.ToolDetail?> {
        Binding(
            get: {
                guard let tool = viewModel.pendingToolDetail,
                    tool.type == LiveSessionViewModel.emergencyCallToolType
                else { return nil }
                return tool
            },
            set: { if $0 == nil { viewModel.pendingToolDetail = nil } }
        )
    }

    private var cprRecoveryConfirmationBinding: Binding<Bool> {
        Binding(
            get: { viewModel.cprRecoveryConfirmationRequired },
            set: { presented in
                // A swipe/dismissal must not silently approve CPR. Keep the
                // gate present until the rescuer explicitly chooses a path.
                if !presented, viewModel.cprRecoveryConfirmationRequired {
                    viewModel.startReassessmentFromRecovery()
                }
            }
        )
    }

    private var toolDetailMessage: String {
        guard let detail = viewModel.pendingToolDetail?.detail else { return "" }
        if let text = detail.stringValue { return text }
        if let lines = detail["visible_script"]?["lines"]?.arrayValue {
            return lines.compactMap(\.stringValue).joined(separator: "\n")
        }
        if let script = detail["script"]?.stringValue { return script }
        return "（详情已生成，未包含可显示文本）"
    }
}

/// Wraps the report for `sheet(item:)`.
///
/// `HandoverReport` is `Codable, Equatable, Sendable` but not `Identifiable`, and
/// adding that conformance in `FirstAidCore` for a presentation detail would push
/// a UI concern into the rule layer.
struct ReportBox: Identifiable {
    let id = UUID()
    let report: HandoverReportGenerator.HandoverReport
}
#endif
