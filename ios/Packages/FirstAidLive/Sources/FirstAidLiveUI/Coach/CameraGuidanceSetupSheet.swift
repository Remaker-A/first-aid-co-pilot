#if os(iOS)
import FirstAidLiveCore
import SwiftUI

struct CameraGuidanceSetupSheet: View {
    @ObservedObject var vm: LiveSessionViewModel
    @Binding var isPresented: Bool

    @State private var captureMode: CprCaptureMode
    @State private var guidanceMode: CprGuidanceMode
    @State private var fallbackNotice: String?

    init(vm: LiveSessionViewModel, isPresented: Binding<Bool>) {
        self.vm = vm
        self._isPresented = isPresented
        self._captureMode = State(initialValue: vm.cameraConfiguration.captureMode)
        self._guidanceMode = State(initialValue: vm.cameraConfiguration.guidanceMode)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: FASpace.section) {
                    captureSection
                    guidanceSection
                    if let notice = fallbackNotice {
                        noticeRow(notice, tint: FAColor.warning)
                    } else if let reason = CprCameraPresentation.spatialUnavailableReason(
                        for: captureMode
                    ) {
                        noticeRow(reason, tint: FAColor.textSecondary)
                    }
                    actionButton
                    if vm.cameraRunning {
                        Button(role: .destructive) {
                            vm.disableCamera()
                            isPresented = false
                        } label: {
                            Label("关闭摄像头指导", systemImage: "video.slash.fill")
                                .frame(maxWidth: .infinity, minHeight: FASize.minTouch)
                        }
                    }
                }
                .padding(FASpace.screen)
            }
            .background(FAColor.background.ignoresSafeArea())
            .navigationTitle("设置摄像头指导")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { isPresented = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: FASpace.item) {
            Text("拍摄方式").faTitle().foregroundStyle(FAColor.textPrimary)
            HStack(spacing: FASpace.item) {
                captureCard(.fixedStand, symbol: "iphone.gen3.landscape")
                captureCard(.bystanderHandheld, symbol: "person.2.fill")
            }
        }
    }

    private func captureCard(_ mode: CprCaptureMode, symbol: String) -> some View {
        Button {
            fallbackNotice = CprCameraPresentation.fallbackNotice(
                from: draftConfiguration,
                toCaptureMode: mode
            )
            captureMode = mode
            if mode == .bystanderHandheld { guidanceMode = .planar }
        } label: {
            VStack(alignment: .leading, spacing: FASpace.tight) {
                HStack {
                    Image(systemName: symbol)
                    Spacer()
                    if captureMode == mode { Image(systemName: "checkmark.circle.fill") }
                }
                .font(.title3.weight(.semibold))
                Text(CprCameraPresentation.title(for: mode)).faBody()
                Text(CprCameraPresentation.subtitle(for: mode))
                    .faLabel()
                    .foregroundStyle(FAColor.textSecondary)
            }
            .foregroundStyle(captureMode == mode ? FAColor.info : FAColor.textPrimary)
            .padding(FASpace.item)
            .frame(maxWidth: .infinity, minHeight: 124, alignment: .leading)
            .faCard(
                fill: captureMode == mode ? FAColor.info.opacity(0.13) : FAColor.surface,
                stroke: captureMode == mode ? FAColor.info : FAColor.cardStroke,
                radius: FARadius.button
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(captureMode == mode ? .isSelected : [])
    }

    private var guidanceSection: some View {
        VStack(alignment: .leading, spacing: FASpace.item) {
            Text("指导方式").faTitle().foregroundStyle(FAColor.textPrimary)
            guidanceRow(
                .planar,
                title: "平面指导",
                detail: "稳定的 2D 姿态、节奏和动作分析",
                symbol: "figure.arms.open"
            )
            guidanceRow(
                .spatial,
                title: "空间指导 · 实验",
                detail: "支架模式下检查 Vision 3D 与 LiDAR 条件",
                symbol: "view.3d"
            )
        }
    }

    private func guidanceRow(
        _ mode: CprGuidanceMode,
        title: String,
        detail: String,
        symbol: String
    ) -> some View {
        let enabled = mode == .planar || captureMode == .fixedStand
        return Button {
            guard enabled else { return }
            guidanceMode = mode
            fallbackNotice = nil
        } label: {
            HStack(spacing: FASpace.item) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).faBody()
                    Text(detail).faLabel().foregroundStyle(FAColor.textSecondary)
                }
                Spacer()
                Image(systemName: guidanceMode == mode ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(guidanceMode == mode ? FAColor.info : FAColor.textTertiary)
            }
            .foregroundStyle(enabled ? FAColor.textPrimary : FAColor.textTertiary)
            .padding(FASpace.item)
            .faCard(fill: FAColor.surface, radius: FARadius.button)
            .opacity(enabled ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func noticeRow(_ text: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: FASpace.tight) {
            Image(systemName: "info.circle.fill")
            Text(text).faBody()
        }
        .foregroundStyle(tint)
        .padding(FASpace.item)
        .faCard(fill: tint.opacity(0.10), stroke: tint.opacity(0.5), radius: FARadius.button)
    }

    private var actionButton: some View {
        Button {
            let requested = draftConfiguration.normalized
            Task {
                await vm.enableCamera(configuration: requested)
                if vm.cameraRunning { isPresented = false }
            }
        } label: {
            Text(vm.cameraRunning ? "应用摄像头设置" : "开始摄像头指导")
                .faTitle()
                .foregroundStyle(FAColor.onAccent)
                .frame(maxWidth: .infinity, minHeight: FASize.primaryControl)
                .background(FAColor.progress)
                .clipShape(RoundedRectangle(cornerRadius: FARadius.button, style: .continuous))
        }
    }

    private var draftConfiguration: CprCameraConfiguration {
        CprCameraConfiguration(captureMode: captureMode, guidanceMode: guidanceMode)
    }
}
#endif
