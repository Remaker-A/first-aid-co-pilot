import Testing
@testable import FirstAidLiveCore

@Suite("CPR camera configuration")
struct CprCameraConfigurationTests {
    @Test("a new session defaults to stand-mounted planar guidance")
    func defaultConfiguration() {
        #expect(
            CprCameraConfiguration.default
                == CprCameraConfiguration(
                    captureMode: .fixedStand,
                    guidanceMode: .planar
                )
        )
        #expect(CprCameraConfiguration.default.modeLabel == "支架 · 平面")
        #expect(CprCameraConfiguration.default.spatialSelectionEnabled)
    }

    @Test("handheld spatial guidance safely falls back to planar guidance")
    func handheldSpatialFallsBackToPlanar() {
        let requested = CprCameraConfiguration(
            captureMode: .bystanderHandheld,
            guidanceMode: .spatial
        )

        #expect(
            requested.normalized
                == CprCameraConfiguration(
                    captureMode: .bystanderHandheld,
                    guidanceMode: .planar
                )
        )
        #expect(requested.normalized.modeLabel == "手持 · 平面")
        #expect(!requested.spatialSelectionEnabled)
    }

    @Test("stand-mounted spatial guidance remains an explicit experimental mode")
    func standSpatialRemainsSelected() {
        let requested = CprCameraConfiguration(
            captureMode: .fixedStand,
            guidanceMode: .spatial
        )

        #expect(requested.normalized == requested)
        #expect(requested.modeLabel == "支架 · 空间实验")
        #expect(requested.isSpatialRequested)
    }

    @Test("camera setup copy explains each physical capture mode")
    func captureModeCopy() {
        #expect(CprCameraPresentation.title(for: .fixedStand) == "手机支架")
        #expect(CprCameraPresentation.subtitle(for: .fixedStand) == "镜头保持固定")
        #expect(CprCameraPresentation.title(for: .bystanderHandheld) == "第二人手持")
        #expect(CprCameraPresentation.subtitle(for: .bystanderHandheld) == "由旁人拍摄")
    }

    @Test("handheld setup gives an actionable reason for disabling spatial guidance")
    func handheldSpatialReason() {
        #expect(
            CprCameraPresentation.spatialUnavailableReason(for: .bystanderHandheld)
                == "手持拍摄时镜头会移动，目前仅支持平面指导。"
        )
        #expect(CprCameraPresentation.spatialUnavailableReason(for: .fixedStand) == nil)
    }

    @Test("falling back from spatial to handheld produces one concise notice")
    func fallbackNotice() {
        let current = CprCameraConfiguration(
            captureMode: .fixedStand,
            guidanceMode: .spatial
        )
        #expect(
            CprCameraPresentation.fallbackNotice(
                from: current,
                toCaptureMode: .bystanderHandheld
            ) == "第二人手持时镜头会移动，已切换为平面指导。"
        )
        #expect(
            CprCameraPresentation.fallbackNotice(
                from: .default,
                toCaptureMode: .bystanderHandheld
            ) == nil
        )
    }
}
