#if os(iOS)
import FirstAidLiveCore
import Foundation

@MainActor
public final class CprPoseOverlaySource: ObservableObject {
    @Published public private(set) var snapshot: CprPoseOverlaySnapshot?
    @Published public private(set) var spatial: SpatialGuidanceUpdate?

    public init() {}

    public func publish(_ snapshot: CprPoseOverlaySnapshot?) {
        self.snapshot = snapshot
    }

    public func publishSpatial(_ update: SpatialGuidanceUpdate?) {
        spatial = update
    }

    public func clear() {
        snapshot = nil
        spatial = nil
    }
}
#endif
