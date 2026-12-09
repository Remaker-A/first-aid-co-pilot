# iOS CPR Camera Guidance Modes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在当前最新版 iOS 测试应用中加入“手机支架/第二人手持”拍摄方式与“平面/空间实验”指导方式，并把验证通过的版本安装到新连接的 iPhone 15 Pro Max。

**Architecture:** 2D 多人姿态、施救者选择和手持相对坐标构成唯一医疗反馈主路径；空间管线只在支架模式下旁路消费同步 LiDAR 深度和 Vision 3D 结果。模式配置由 ViewModel 单点持有，摄像头使用 generation 作废旧回调，SwiftUI 只渲染限频快照。

**Tech Stack:** Swift 5.9、Swift Testing、Swift Package Manager、SwiftUI、AVFoundation、Vision、iOS 17+、Xcode 真机构建工具。

## Global Constraints

- 应用最低版本保持 iOS 17.0，只使用后置相机。
- 默认配置固定为 `fixedStand + planar`；`bystanderHandheld + spatial` 必须归一化为 `bystanderHandheld + planar`。
- 2D 平面管线是医疗状态机、评分和语音纠正的唯一视觉输入。
- 空间输出必须标记实验性，不修改医疗状态机、评分、语音或交接报告。
- 不上传或持久化视频、深度图、人体图像或人体身份。
- 未锁定施救者、帧过期、身份不匹配或深度不可信时，清除旧结果且不得猜测。
- 相机开关、重配、模式切换和前后台恢复不得重置急救会话或重复触发“急救员已到达”。
- 保护当前工作区未提交改动；不得整体合并或用旧分支版本覆盖当前 ViewModel、VoiceDock、CoachRootView。
- 所有生产行为遵循 RED→GREEN→REFACTOR；每次只暂存本任务文件。

---

## File Structure

| 文件 | 职责 |
|---|---|
| `FirstAidLiveCore/CprCameraConfiguration.swift` | 拍摄/指导枚举、合法组合归一化、显示标签。 |
| `FirstAidLiveCore/CprCameraMode.swift` | 2D 候选与选择结果值对象，兼容成熟分支的命名边界。 |
| `FirstAidLiveCore/RescuerTargetSelector.swift` | 多人候选关联、锁定、遮挡宽限和安全重选。 |
| `FirstAidVisionMath/RescuerRelativeFrameNormalizer.swift` | 手持模式躯干相对坐标。 |
| `FirstAidVisionMath/RescuerRelativePoseStabilityTracker.swift` | 手持相对姿态稳定度。 |
| `FirstAidLiveCore/CprPosePipeline.swift` | 选择、归一化、指标、节流、过期拒绝和诊断。 |
| `FirstAidLiveCore/SpatialGuidanceGate.swift` | 空间状态、失败原因与连续稳定/失效迟滞。 |
| `FirstAidLiveUI/CprPoseCamera.swift` | 相机授权、多人体 Vision、最新帧邮箱、同步深度与 3D 旁路。 |
| `FirstAidLiveUI/CprPoseOverlaySource.swift` | 2D/空间叠层与空间状态的轻量发布源。 |
| `FirstAidLiveUI/LiveSessionViewModel.swift` | 配置单点持有、generation 守卫和当前会话生命周期。 |
| `FirstAidLiveUI/Coach/CameraGuidanceSetupSheet.swift` | 首次/运行中模式选择面板。 |
| `FirstAidLiveUI/Coach/CameraStageLayer.swift` | 预览、骨架、模式标签和空间状态。 |
| `FirstAidLiveUI/Coach/VoiceDock.swift` | 打开模式面板和关闭相机。 |
| `FirstAidLiveUI/Coach/CoachRootView.swift` | 模式面板与预览层装配。 |

### Task 1: Camera configuration contract

**Files:**
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/CprCameraConfiguration.swift`
- Create: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/CprCameraConfigurationTests.swift`

**Interfaces:**
- Produces: `CprCaptureMode`, `CprGuidanceMode`, `CprCameraConfiguration.normalized`, `modeLabel`, `spatialSelectionEnabled`.

- [ ] **Step 1: Write failing behavior tests**

```swift
@Test func handheldSpatialFallsBackToPlanar() {
    let raw = CprCameraConfiguration(captureMode: .bystanderHandheld, guidanceMode: .spatial)
    #expect(raw.normalized == .init(captureMode: .bystanderHandheld, guidanceMode: .planar))
}

@Test func newSessionDefaultIsStandPlanar() {
    #expect(CprCameraConfiguration.default == .init(captureMode: .fixedStand, guidanceMode: .planar))
    #expect(CprCameraConfiguration.default.modeLabel == "支架 · 平面")
}
```

- [ ] **Step 2: Verify RED**

Run: `cd ios/Packages/FirstAidLive && swift test --filter CprCameraConfigurationTests`

Expected: compilation fails because the configuration types do not exist.

- [ ] **Step 3: Add the minimal pure implementation**

```swift
public enum CprCaptureMode: String, Codable, CaseIterable, Sendable { case fixedStand, bystanderHandheld }
public enum CprGuidanceMode: String, Codable, CaseIterable, Sendable { case planar, spatial }

public struct CprCameraConfiguration: Codable, Equatable, Sendable {
    public static let `default` = Self(captureMode: .fixedStand, guidanceMode: .planar)
    public var captureMode: CprCaptureMode
    public var guidanceMode: CprGuidanceMode
    public var normalized: Self {
        captureMode == .bystanderHandheld
            ? Self(captureMode: captureMode, guidanceMode: .planar)
            : self
    }
}
```

- [ ] **Step 4: Verify GREEN and regression**

Run: `cd ios/Packages/FirstAidLive && swift test --filter CprCameraConfigurationTests && swift test`

- [ ] **Step 5: Commit only Task 1 files**

### Task 2: Selectively port the proven planar multi-person pipeline

**Files:**
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/CprCameraMode.swift`
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/RescuerTargetSelector.swift`
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/CprPosePipeline.swift`
- Create: `ios/Packages/FirstAidCore/Sources/FirstAidVisionMath/RescuerRelativeFrameNormalizer.swift`
- Create: `ios/Packages/FirstAidCore/Sources/FirstAidVisionMath/RescuerRelativePoseStabilityTracker.swift`
- Test: corresponding selector, normalizer, stability and pipeline test files from commit `8fab702e`.

**Interfaces:**
- Consumes: Task 1 `CprCaptureMode`; bridge `typealias CprCameraMode = CprCaptureMode` only if required by the proven implementation.
- Produces: `PoseCandidate`, `RescuerSelection`, `CprPosePipelineUpdate`, `CprPosePipelineDiagnostics`, `CprPoseOverlaySnapshot`.

- [ ] **Step 1: Add the proven tests before production files**
- [ ] **Step 2: Verify RED with `swift test --filter RescuerTargetSelectorTests` and `swift test --filter CprPosePipelineTests`**
- [ ] **Step 3: Add the pure production files from `8fab702e`, changing only the camera-mode type boundary to Task 1**
- [ ] **Step 4: Run selector, normalizer, pipeline, all FirstAidLive, and all FirstAidCore tests**
- [ ] **Step 5: Commit only the pure pipeline and test files**

The port must preserve these literal behaviors already covered by the reference tests: 300 ms stable lock, 500 ms loss grace, 400 ms sustained takeover, array-order independence, frame age at most 250 ms, display at most 5 Hz, reducer at most 2 Hz, latest-frame diagnostics, and no stale overlay after loss.

### Task 3: Integrate the planar pipeline with the current camera and ViewModel

**Files:**
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/CprPoseCamera.swift`
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/CprPoseOverlaySource.swift`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/LiveSessionViewModel.swift`
- Create: `ios/Packages/FirstAidLive/Tests/FirstAidLiveUITests/CprPosePipelineIntegrationTests.swift`

**Interfaces:**
- Produces: `CprPoseCameraControlling.start(configuration:) -> Bool`, `onPipelineUpdate`, `cprPoseOverlay`, `cameraConfiguration`, and generation-guarded callbacks.

- [ ] **Step 1: Add failing fake-camera integration tests**

Tests must assert: selected configuration reaches the camera; losing a target clears metrics and overlay; disabling or replacing a stream ignores its late callback; camera cannot start outside a CPR stage; authorization completion cannot restart after handover; visual metrics never auto-start CPR; leaving CPR stages stops the camera.

- [ ] **Step 2: Verify RED with `swift test --filter CprPosePipelineIntegrationTests`**
- [ ] **Step 3: Convert Vision output from `results.first` to all `results`, map each to `PoseCandidate`, and feed one serial `CprPosePipeline`**
- [ ] **Step 4: Integrate current ViewModel by narrow patches around camera properties, initializer callbacks, enable/disable, pose handling and stage exit; preserve all current Gemma/voice/open-question/handover code**
- [ ] **Step 5: Verify focused and full package tests, then commit only Task 3 files**

### Task 4: Mode selection UI and aligned overlays

**Files:**
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/Coach/CameraGuidanceSetupSheet.swift`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/Coach/VoiceDock.swift`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/Coach/CoachRootView.swift`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/Coach/CameraStageLayer.swift`
- Test: `ios/Packages/FirstAidLive/Tests/FirstAidLiveUITests/CameraGuidancePresentationTests.swift`

**Interfaces:**
- Consumes: Task 1 configuration and Task 3 ViewModel/overlay source.
- Produces: setup sheet, mode chip, running settings button, 2D skeleton and actionable status copy.

- [ ] **Step 1: Write failing pure presentation tests for titles, disabled spatial reason, mode labels and automatic fallback notice**
- [ ] **Step 2: Verify RED**
- [ ] **Step 3: Implement setup sheet with default stand/planar, handheld spatial disabled, and explicit Start action**
- [ ] **Step 4: Render only the selected rescuer skeleton through aspect-fill coordinates and remove stale layers on unavailable updates**
- [ ] **Step 5: Build the iOS app for simulator/device SDK and run all package tests; commit Task 4 files**

### Task 5: Pure spatial availability and trust gate

**Files:**
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/SpatialGuidanceGate.swift`
- Create: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/SpatialGuidanceGateTests.swift`

**Interfaces:**
- Produces: `SpatialGuidanceStatus`, `SpatialLimitation`, `SpatialUnavailableReason`, `SpatialEvidence`, and `SpatialGuidanceGate.evaluate(_:)`.

- [ ] **Step 1: Write failing tests for no-LiDAR, Vision-only limited, stale depth, 2D/3D mismatch, immediate invalidation, and stable recovery hysteresis**
- [ ] **Step 2: Verify RED**
- [ ] **Step 3: Implement a pure gate where invalid critical evidence clears active immediately and recovery requires consecutive stable evidence**
- [ ] **Step 4: Run focused and full package tests**
- [ ] **Step 5: Commit Task 5 files**

### Task 6: LiDAR/Vision 3D experimental side pipeline

**Files:**
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/CprPoseCamera.swift`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/CprPoseOverlaySource.swift`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/Coach/CameraStageLayer.swift`
- Test: `ios/Packages/FirstAidLive/Tests/FirstAidLiveUITests/SpatialGuidanceIntegrationTests.swift`

**Interfaces:**
- Consumes: synchronized `CMSampleBuffer` and `AVDepthData`, 2D locked candidate, Task 5 gate.
- Produces: experimental spatial snapshot containing source quality, projected joints, relative displacement trend, timestamp and status; never a `CprQuality`.

- [ ] **Step 1: Add failing seam tests proving Vision-only evidence is limited, identity mismatch clears overlay, old generation callbacks are ignored, and planar updates continue during spatial failure**
- [ ] **Step 2: Verify RED**
- [ ] **Step 3: Discover `.builtInLiDARDepthCamera`, choose a compatible depth format, add `AVCaptureDepthDataOutput` and synchronize it with video through `AVCaptureDataOutputSynchronizer`**
- [ ] **Step 4: Run `VNDetectHumanBodyPose3DRequest`, project observations, match against the locked 2D target, sample valid depth near required joints, and send evidence through the pure gate**
- [ ] **Step 5: Render only experimental labels/trends; build, run all tests, and commit Task 6 files**

### Task 7: Arrival regression, complete verification, and device installation

**Files:**
- Modify only if the failing regression proves necessary: `LiveSessionViewModel.swift`, `LiveSessionWalkthroughTests.swift`, or the nearest existing arrival tests.
- Use: `scripts/ios/Run-FirstAidCopilotAppOnDevice.sh`.

- [ ] **Step 1: Add a failing regression that submits/requests paramedic arrival, then simulates camera start, mode replacement, stop and app lifecycle callbacks; assert one reducer transition, one handover generation and no repeated arrival speech**
- [ ] **Step 2: Verify RED only if the bug still exists; trace the repeated side effect to its owner before changing production**
- [ ] **Step 3: Implement the smallest idempotency fix at the event-consumption boundary if required**
- [ ] **Step 4: Run FirstAidCore, FirstAidLive, GemmaRunner, Node state-machine tests and an Xcode device build; inspect warnings/errors**
- [ ] **Step 5: Install on the newly connected iPhone 15 Pro Max, launch, and execute the 13-point true-device checklist from the approved spec**

## Plan Self-Review

- Spec coverage: product combinations, safe fallback, multi-person selection, handheld normalization, UI, lifecycle, performance, LiDAR/3D trust, arrival regression and device deployment each map to a task.
- Type consistency: UI and camera consume `CprCameraConfiguration`; the mature 2D pipeline consumes only `CprCaptureMode`; spatial output never enters `CprQuality`.
- Mutation coverage: wrong mode normalization, use of `results.first`, stale callback acceptance, stale overlay retention, Vision-only mislabelled as LiDAR, identity mismatch acceptance and repeated arrival side effects each have an explicit test.
- No task authorizes replacement of current orchestration/UI files with their old-branch versions.
