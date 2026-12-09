# iOS Emergency Location Briefing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Request foreground location access once at app launch, then silently refresh each simulated 120 call briefing with a current high-accuracy location.

**Architecture:** `FirstAidLiveCore` will provide a platform-free permission/location boundary and reducer-compatible GPS event. The app target will adapt Core Location and reverse geocoding. The UI view model will fetch only after the S5 sheet appears and replace its `call_brief`, never the tool detail or sheet itself.

**Tech Stack:** Swift 5.9, Swift Testing, SwiftUI, Core Location, CLGeocoder, FirstAidLive, FirstAidCore.

## Global Constraints

- Only request `when-in-use` permission, and only when the first launch observes `notDetermined`.
- S5 must only inspect existing authorization; it cannot cause an OS permission prompt.
- One sheet presentation starts at most one five-second foreground, high-accuracy request and never delays CPR, the sheet, countdown, or dial link.
- A success includes `address_line` where available, coordinate pair, `accuracy_m`, `provider: core_location`, and `captured_at`.
- Geocoder failure keeps coordinates. Denial, disabled services, unavailable location, and timeout retain the existing manual address/landmark fallback.
- No background location, upload, telemetry, Android work, real calling, or persisted recovery location.

---

### Task 1: Introduce a testable location contract and GPS result event

**Files:**
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/EmergencyLocation.swift`
- Create: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/EmergencyLocationTests.swift`
- Create: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/PerceptionEventFactoryTests.swift`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/PerceptionEventFactory.swift:228-248`

**Interfaces:**
- Consumes: `JSONValue`, `PerceptionEvent`, and `SessionReducer`’s `metadata["tool_result"]` contract.
- Produces: `EmergencyLocationAuthorization`, `EmergencyLocationSample`, `EmergencyLocationFetchOutcome`, `EmergencyLocationProviding`, and `PerceptionEventFactory.attachedGPSLocation(_:)`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test("only undetermined launch status requests authorization")
func authorizationPolicy() {
    #expect(EmergencyLocationAuthorization.notDetermined.shouldRequestAtLaunch)
    #expect(!EmergencyLocationAuthorization.authorized.shouldRequestAtLaunch)
    #expect(!EmergencyLocationAuthorization.denied.shouldRequestAtLaunch)
}

@Test("GPS event has the reducer tool-result envelope")
func attachedLocationEvent() {
    let sample = EmergencyLocationSample(addressLine: "上海市黄浦区人民大道 200 号",
        latitude: 31.2304, longitude: 121.4737, accuracyM: 8,
        capturedAt: "2026-08-11T10:00:00Z")
    let event = PerceptionEventFactory(sessionID: "test").attachedGPSLocation(sample)
    #expect(event.metadata["tool_result"]?["type"]?.stringValue == "attach_gps_location")
    #expect(event.metadata["tool_result"]?["location"]?["provider"]?.stringValue == "core_location")
}
```

- [ ] **Step 2: Verify red**

Run: `swift test --package-path ios/Packages/FirstAidLive --filter 'EmergencyLocationTests|PerceptionEventFactoryTests'`

Expected: compilation fails because the contract and event API do not exist.

- [ ] **Step 3: Implement minimal production code**

```swift
public enum EmergencyLocationAuthorization: Sendable, Equatable {
    case notDetermined, authorized, denied, restricted, servicesDisabled
    public var shouldRequestAtLaunch: Bool { self == .notDetermined }
    public var canReadLocation: Bool { self == .authorized }
}

public struct EmergencyLocationSample: Sendable, Equatable {
    public let addressLine: String?
    public let latitude, longitude, accuracyM: Double
    public let capturedAt: String
    public var jsonValue: JSONValue {
        .object([
            "address_line": addressLine.map(JSONValue.string) ?? .null,
            "latitude": .number(latitude), "longitude": .number(longitude),
            "accuracy_m": .number(accuracyM), "provider": .string("core_location"),
            "captured_at": .string(capturedAt)
        ])
    }
}

public protocol EmergencyLocationProviding: AnyObject {
    var authorization: EmergencyLocationAuthorization { get }
    func requestInitialAuthorizationIfNeeded()
    func requestCurrentLocation() async -> EmergencyLocationFetchOutcome
}
```

`attachedGPSLocation(_:)` must make an event whose metadata is exactly `["tool_result": .object(["type": .string("attach_gps_location"), "status": .string("attached"), "location": sample.jsonValue])]`. Do not reuse `toolResult(type:payload:)`: it lacks the nesting that `SessionReducer.reduceToolResult` reads.

- [ ] **Step 4: Verify green**

Run: `swift test --package-path ios/Packages/FirstAidLive --filter 'EmergencyLocationTests|PerceptionEventFactoryTests'`

Expected: PASS with no Apple framework imported into `FirstAidLiveCore`.

- [ ] **Step 5: Commit**

```bash
git add ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/EmergencyLocation.swift ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/PerceptionEventFactory.swift ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/EmergencyLocationTests.swift ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/PerceptionEventFactoryTests.swift
git commit -m "feat(ios): add emergency location event boundary"
```

### Task 2: Rebuild the S5 call brief after a location result

**Files:**
- Modify: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/LiveSessionWalkthroughTests.swift:68-84`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/LiveSessionViewModel.swift:20-55, 1173-1235, 1409-1435`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/Coach/CoachRootView.swift:133-136`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/EmergencyCallSheet.swift:33-47, 78-93`

**Interfaces:**
- Consumes: `EmergencyLocationProviding`, `attachedGPSLocation(_:)`, and current call-brief injection.
- Produces: `LiveSessionViewModel.refreshEmergencyCallLocation()` and `EmergencyCallSheet(onLocationRefresh:)`.

- [ ] **Step 1: Write a failing S5 regression test**

```swift
@Test("S5 call brief contains an attached GPS location")
func s5BriefingContainsGPSLocation() {
    _ = step(events.button(.confirmNoNormalBreathing, stage: .s4Breathing))
    let sample = EmergencyLocationSample(addressLine: "人民大道 200 号",
        latitude: 31.2304, longitude: 121.4737, accuracyM: 8,
        capturedAt: "2026-08-11T10:00:00Z")
    let result = step(events.attachedGPSLocation(sample))
    let script = result.actionJSON["call_brief"]?["script"]?.stringValue ?? ""
    #expect(script.contains("人民大道 200 号"))
    #expect(script.contains("定位精度约 8 米"))
}
```

- [ ] **Step 2: Verify red**

Run: `swift test --package-path ios/Packages/FirstAidLive --filter LiveSessionWalkthroughTests`

Expected: FAIL because S5 cannot yet receive the new location event and render an updated call brief.

- [ ] **Step 3: Implement minimal refresh behavior**

Add a provider dependency with an unavailable default to `LiveSessionViewModel`. `refreshEmergencyCallLocation()` guards an active emergency tool and `authorization.canReadLocation`, coalesces invocations with one stored task, and on success submits `events.attachedGPSLocation(sample)`. Regenerate a `call_brief` from updated `session.state` and replace only `pendingToolDetail.briefing`; retain `detail` and sheet identity. Non-success cases do nothing and never request authorization.

Add an async `onLocationRefresh` closure to `EmergencyCallSheet`; launch it with the existing countdown in `.task`. `CoachRootView` supplies `viewModel.refreshEmergencyCallLocation`. No state waits for this task.

- [ ] **Step 4: Verify green and regressions**

Run: `swift test --package-path ios/Packages/FirstAidLive --filter LiveSessionWalkthroughTests && swift test --package-path ios/Packages/FirstAidLive`

Expected: PASS; existing briefing coverage remains green and a location failure does not dismiss S5.

- [ ] **Step 5: Commit**

```bash
git add ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/LiveSessionViewModel.swift ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/Coach/CoachRootView.swift ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/EmergencyCallSheet.swift ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/LiveSessionWalkthroughTests.swift
git commit -m "feat(ios): refresh 120 brief with current location"
```

### Task 3: Implement first-launch authorization and one-shot iOS location

**Files:**
- Create: `ios/FirstAidCopilotApp/FirstAidCopilotApp/EmergencyLocationService.swift`
- Modify: `ios/FirstAidCopilotApp/FirstAidCopilotApp/ContentView.swift:1-145, 175-250`
- Modify: `ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj/project.pbxproj:274-280, 361-367`

**Interfaces:**
- Consumes: `EmergencyLocationProviding` and the view-model provider parameter.
- Produces: `EmergencyLocationService`, mapping authorized system states to `.authorized` and resolving exactly one success or unavailable outcome.

- [ ] **Step 1: Make the simulator build fail for the missing adapter**

Inject `EmergencyLocationService()` into `ContentView.makeViewModel()` before creating it.

Run: `xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj -scheme FirstAidCopilotApp -sdk iphonesimulator -configuration Debug build CODE_SIGNING_ALLOWED=NO`

Expected: FAIL with `cannot find 'EmergencyLocationService' in scope`.

- [ ] **Step 2: Implement and wire the adapter**

Create `@MainActor final class EmergencyLocationService: NSObject, EmergencyLocationProviding, CLLocationManagerDelegate`. It sets `desiredAccuracy = kCLLocationAccuracyBest`; `requestInitialAuthorizationIfNeeded()` calls `requestWhenInUseAuthorization()` only for `.notDetermined`; `requestCurrentLocation()` never prompts, invokes one `requestLocation()`, reverse-geocodes best effort, and races the delegate with a five-second timeout. Disabled, denied, failed, and timed-out states return a non-success outcome and resume continuation only once.

Retain the service next to `ContentView.assembled`, call `requestInitialAuthorizationIfNeeded()` inside the normal `CoachRootView.task` before Gemma prewarm, and add this generated Info.plist setting to Debug and Release:

```text
INFOPLIST_KEY_NSLocationWhenInUseUsageDescription = "用于在模拟拨打120时自动填充现场位置到急救播报稿。位置信息仅在本机用于本次急救。";
```

- [ ] **Step 3: Verify green**

Run: `xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj -scheme FirstAidCopilotApp -sdk iphonesimulator -configuration Debug build CODE_SIGNING_ALLOWED=NO`

Expected: BUILD SUCCEEDED. If unrelated existing changes break first, capture the exact first error and still run the package suite.

- [ ] **Step 4: On-device acceptance**

1. Clean install: launch, verify a single permission prompt before any rescue.
2. Grant: reach simulated 120, verify no prompt there and that the script updates with a fresh location.
3. Relaunch: verify no prompt repeats.
4. Deny on a clean install and disable Location Services: in both cases confirm S5 opens immediately with the manual address/landmark fallback.

- [ ] **Step 5: Commit**

```bash
git add ios/FirstAidCopilotApp/FirstAidCopilotApp/EmergencyLocationService.swift ios/FirstAidCopilotApp/FirstAidCopilotApp/ContentView.swift ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj/project.pbxproj
git commit -m "feat(ios): preauthorize emergency location at launch"
```

### Task 4: Verify the recovery privacy boundary

**Files:**
- Test: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/EmergencySessionSnapshotTests.swift`

**Interfaces:**
- Consumes: an S5 state with `location` set and `EmergencySessionSnapshot.capture`.
- Produces: proof that recovery data excludes a populated call location.

- [ ] **Step 1: Run the existing populated-location privacy test**

`snapshotSanitizesSensitiveInput` already assigns a location, captures the snapshot, and asserts that the restored state has no location and the encoded data includes neither the address nor the `location` key. Retain this direct test; no new test is needed unless the implementation changes snapshot behavior.

Run: `swift test --package-path ios/Packages/FirstAidLive --filter EmergencySessionSnapshotTests.snapshotSanitizesSensitiveInput`

Expected: PASS; the new `address_line` payload follows the same sanitization boundary.

- [ ] **Step 2: Run final verification**

```bash
swift test --package-path ios/Packages/FirstAidLive --filter EmergencySessionSnapshotTests
swift test --package-path ios/Packages/FirstAidLive
swift test --package-path ios/Packages/FirstAidCore
xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj -scheme FirstAidCopilotApp -sdk iphonesimulator -configuration Debug build CODE_SIGNING_ALLOWED=NO
```

Expected: snapshots stay location-free, packages pass, and simulator build succeeds or a specific unrelated failure is reported.

## Plan self-review

- Spec coverage: Tasks 1–3 cover preauthorization, no emergency prompt, one high-accuracy request, address/coordinates, brief refresh, timeout, and fallbacks. Task 4 covers non-persistence.
- Completeness scan: every deliverable, failure condition, and verification command is explicit.
- Type consistency: `EmergencyLocationSample` is the shared payload and `attachedGPSLocation(_:)` creates the reducer’s nested tool-result contract.
