#if os(iOS)
import FirstAidDispatch
import FirstAidDomain
import FirstAidLiveCore
import FirstAidLiveUI
import Testing

@testable import FirstAidLiveUI

@Suite("Emergency call location refresh")
@MainActor
struct EmergencyCallLocationRefreshTests {

    @Test("refresh completion is latched before a waiter starts")
    func refreshCompletionBeforeWaitIsLatched() async {
        let provider = ControlledLocationProvider(authorization: .authorized)

        provider.markRefreshProcessed()

        #expect(provider.refreshProcessed)
        await provider.waitForRefreshProcessing()
    }

    @Test("refresh completion resumes an already registered waiter")
    func refreshCompletionAfterWaitResumesWaiter() async {
        let provider = ControlledLocationProvider(authorization: .authorized)

        await provider.waitForRefreshProcessing {
            #expect(!provider.refreshProcessed)
            provider.markRefreshProcessed()
        }

        #expect(provider.refreshProcessed)
    }

    @Test(
        "unavailable authorization keeps the visible manual location instruction",
        arguments: [
            EmergencyLocationAuthorization.denied,
            .restricted,
            .servicesDisabled,
        ]
    )
    func unavailableAuthorizationKeepsManualInstruction(
        authorization: EmergencyLocationAuthorization
    ) async throws {
        let provider = ControlledLocationProvider(authorization: authorization)
        let viewModel = makeS5ViewModel(provider: provider)
        let original = try #require(viewModel.pendingToolDetail)

        viewModel.refreshEmergencyCallLocation()
        await Task.yield()

        #expect(provider.requestCount == 0)
        #expect(viewModel.pendingToolDetail == original)
        #expect(
            original.briefing?["script"]?.stringValue?
                .contains("位置未获取，请告知附近地址或地标") == true
        )
    }

    @Test("duplicate refresh shares one location request")
    func duplicateRefreshRequestsLocationOnce() async {
        let provider = ControlledLocationProvider(authorization: .authorized)
        let viewModel = makeS5ViewModel(provider: provider)

        viewModel.refreshEmergencyCallLocation()
        viewModel.refreshEmergencyCallLocation()
        await provider.waitForRequest()

        #expect(provider.requestCount == 1)
    }

    @Test("successful location changes only the active briefing")
    func successPreservesToolIdentityAndDetail() async throws {
        let provider = ControlledLocationProvider(authorization: .authorized)
        let viewModel = makeS5ViewModel(provider: provider)
        let original = try #require(viewModel.pendingToolDetail)

        viewModel.refreshEmergencyCallLocation()
        await provider.waitForRequest()
        provider.resolve(.success(sample))
        await provider.waitForRefreshProcessing()

        let refreshed = try #require(viewModel.pendingToolDetail)
        #expect(refreshed.id == original.id)
        #expect(refreshed.detail == original.detail)
        #expect(refreshed.briefing != original.briefing)
        let visibleScript = try #require(refreshed.briefing?["script"]?.stringValue)
        #expect(visibleScript.contains("人民大道 200 号"))
        #expect(visibleScript.contains("定位精度约8米"))
        #expect(visibleScript.contains("位置采集时间：2026年8月11日 10:00（UTC）"))
    }

    @Test("unavailable location leaves the manual briefing unchanged")
    func unavailableLeavesBriefingUnchanged() async throws {
        let provider = ControlledLocationProvider(authorization: .authorized)
        let viewModel = makeS5ViewModel(provider: provider)
        let original = try #require(viewModel.pendingToolDetail)

        viewModel.refreshEmergencyCallLocation()
        await provider.waitForRequest()
        provider.resolve(.unavailable)
        await Task.yield()
        await Task.yield()

        #expect(viewModel.pendingToolDetail == original)
        #expect(
            original.briefing?["script"]?.stringValue?
                .contains("位置未获取，请告知附近地址或地标") == true
        )
    }

    @Test("dismissed sheet ignores a late location result")
    func dismissedSheetIgnoresLateResult() async {
        let provider = ControlledLocationProvider(authorization: .authorized)
        let viewModel = makeS5ViewModel(provider: provider)

        viewModel.refreshEmergencyCallLocation()
        await provider.waitForRequest()
        viewModel.pendingToolDetail = nil
        provider.resolve(.success(sample))
        await provider.waitForRefreshProcessing()

        #expect(viewModel.pendingToolDetail == nil)
    }

    @Test("replaced emergency sheet ignores a stale location result")
    func replacedSheetIgnoresLateResult() async throws {
        let provider = ControlledLocationProvider(authorization: .authorized)
        let viewModel = makeS5ViewModel(provider: provider)

        viewModel.refreshEmergencyCallLocation()
        await provider.waitForRequest()

        let replacement = LiveSessionViewModel.ToolDetail(
            type: LiveSessionViewModel.emergencyCallToolType,
            detail: .object(["replacement": .bool(true)]),
            briefing: .object(["script": .string("替换后的手动位置播报")])
        )
        viewModel.pendingToolDetail = replacement
        let uiBeforeLateResult = viewModel.ui

        provider.resolve(.success(sample))
        await provider.waitForRefreshProcessing()

        let active = try #require(viewModel.pendingToolDetail)
        #expect(active.id == replacement.id)
        #expect(active.detail == replacement.detail)
        #expect(active.briefing == replacement.briefing)
        #expect(viewModel.ui == uiBeforeLateResult)
    }

    private func makeS5ViewModel(provider: ControlledLocationProvider) -> LiveSessionViewModel {
        let clock = MutableClock(epochMs: 1_767_225_600_000)
        let viewModel = LiveSessionViewModel(
            dispatcher: GuidanceDispatcher.createDefault(),
            clock: clock,
            idGenerator: SequentialIDGenerator(),
            emergencyLocation: provider
        )
        viewModel.onEmergencyLocationRefreshFinished = {
            provider.markRefreshProcessed()
        }
        viewModel.start()
        clock.advance(ms: 10_000)
        viewModel.tap(.markSceneSafe)
        clock.advance(ms: 10_000)
        viewModel.tap(.markUnresponsive)
        clock.advance(ms: 10_000)
        viewModel.tap(.markNoNormalBreathing)
        // S4 and S5 are host-orchestrated automatic stages. The emergency-call
        // sheet stays active while the underlying coach is already ready for S6.
        #expect(viewModel.ui.stage == .s6CprReady)
        #expect(viewModel.pendingToolDetail?.type == LiveSessionViewModel.emergencyCallToolType)
        return viewModel
    }

    private var sample: EmergencyLocationSample {
        EmergencyLocationSample(
            addressLine: "人民大道 200 号",
            latitude: 31.2304,
            longitude: 121.4737,
            accuracyM: 8,
            capturedAt: "2026-08-11T10:00:00Z"
        )
    }
}

@MainActor
private final class ControlledLocationProvider: EmergencyLocationProviding {
    let authorization: EmergencyLocationAuthorization
    private(set) var requestCount = 0
    private var continuation: CheckedContinuation<EmergencyLocationFetchOutcome, Never>?
    private var refreshProcessingContinuation: CheckedContinuation<Void, Never>?
    private(set) var refreshProcessed = false

    init(authorization: EmergencyLocationAuthorization) {
        self.authorization = authorization
    }

    func requestInitialAuthorizationIfNeeded() {}

    func requestCurrentLocation() async -> EmergencyLocationFetchOutcome {
        requestCount += 1
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitForRequest() async {
        while requestCount == 0 {
            await Task.yield()
        }
    }

    func resolve(_ outcome: EmergencyLocationFetchOutcome) {
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    func waitForRefreshProcessing(onRegistered: () -> Void = {}) async {
        guard !refreshProcessed else { return }
        await withCheckedContinuation { continuation in
            precondition(refreshProcessingContinuation == nil)
            refreshProcessingContinuation = continuation
            onRegistered()
        }
    }

    func markRefreshProcessed() {
        guard !refreshProcessed else { return }
        refreshProcessed = true
        let continuation = refreshProcessingContinuation
        refreshProcessingContinuation = nil
        continuation?.resume()
    }
}
#endif
