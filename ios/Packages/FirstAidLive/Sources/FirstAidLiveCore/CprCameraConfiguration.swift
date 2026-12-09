import Foundation

public enum CprCaptureMode: String, Codable, CaseIterable, Equatable, Sendable {
    case fixedStand
    case bystanderHandheld
}

public enum CprGuidanceMode: String, Codable, CaseIterable, Equatable, Sendable {
    case planar
    case spatial
}

public struct CprCameraConfiguration: Codable, Equatable, Sendable {
    public static let `default` = CprCameraConfiguration(
        captureMode: .fixedStand,
        guidanceMode: .planar
    )

    public var captureMode: CprCaptureMode
    public var guidanceMode: CprGuidanceMode

    public init(captureMode: CprCaptureMode, guidanceMode: CprGuidanceMode) {
        self.captureMode = captureMode
        self.guidanceMode = guidanceMode
    }

    public var normalized: CprCameraConfiguration {
        guard captureMode == .bystanderHandheld, guidanceMode == .spatial else {
            return self
        }
        return CprCameraConfiguration(
            captureMode: .bystanderHandheld,
            guidanceMode: .planar
        )
    }

    public var spatialSelectionEnabled: Bool {
        captureMode == .fixedStand
    }

    public var isSpatialRequested: Bool {
        normalized.guidanceMode == .spatial
    }

    public var modeLabel: String {
        switch normalized {
        case CprCameraConfiguration(captureMode: .fixedStand, guidanceMode: .planar):
            return "支架 · 平面"
        case CprCameraConfiguration(captureMode: .fixedStand, guidanceMode: .spatial):
            return "支架 · 空间实验"
        case CprCameraConfiguration(captureMode: .bystanderHandheld, guidanceMode: .planar):
            return "手持 · 平面"
        default:
            return "手持 · 平面"
        }
    }
}

public enum CprCameraPresentation {
    public static func title(for mode: CprCaptureMode) -> String {
        switch mode {
        case .fixedStand: "手机支架"
        case .bystanderHandheld: "第二人手持"
        }
    }

    public static func subtitle(for mode: CprCaptureMode) -> String {
        switch mode {
        case .fixedStand: "镜头保持固定"
        case .bystanderHandheld: "由旁人拍摄"
        }
    }

    public static func spatialUnavailableReason(for mode: CprCaptureMode) -> String? {
        guard mode == .bystanderHandheld else { return nil }
        return "手持拍摄时镜头会移动，目前仅支持平面指导。"
    }

    public static func fallbackNotice(
        from configuration: CprCameraConfiguration,
        toCaptureMode mode: CprCaptureMode
    ) -> String? {
        guard configuration.guidanceMode == .spatial,
              mode == .bystanderHandheld
        else { return nil }
        return "第二人手持时镜头会移动，已切换为平面指导。"
    }
}
