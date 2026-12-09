# iOS Interrupted-Session Handoff Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Safely validate and complete the interrupted iOS Open Question, on-device NLU, and speech-recognition work without overwriting concurrent worktree changes.

**Architecture:** The review proceeds from deterministic package tests to the Gemma package and finally the signed device pipeline. `FirstAidLiveCore` owns policy/card state; `GemmaRunnerCore` owns guarded inference and scheduling; `FirstAidOpenQuestionBridge` only maps plans, rate-limits requests, and drops stale callbacks. Device validation remains opt-in because it requires a connected unlocked phone, a signing team, and a licensed `.litertlm` model.

**Tech Stack:** Swift 5.9, Swift Testing, SwiftPM, SwiftUI, Xcode/xcodebuild, `xcrun devicectl`.

## Global Constraints

- Do not stop or edit through the existing Claude Code terminals.
- Preserve all pre-existing worktree changes; do not reset, checkout, clean, or commit unrelated files.
- Treat a test/build claim as valid only with fresh command output and exit status 0.
- For any production fix, first add one test that fails for the observed root cause; only then make the smallest implementation change.
- Never run the real-device deploy command until `xcrun devicectl list devices` shows device `$DEVICE_ID` available and the required signing/model inputs are present.

---

### Task 1: Establish the Open Question package baseline

**Files:**
- Inspect: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/OpenQuestionPolicy.swift`
- Inspect: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/OpenQuestionCardState.swift`
- Inspect: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/OpenQuestionPolicyTests.swift`
- Inspect: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/OpenQuestionCardStateTests.swift`

**Interfaces:**
- Consumes: `OpenQuestionPolicy.plan(question:stage:resolved:questionID:nowMs:) -> OpenQuestionPlan?`.
- Produces: a recorded SwiftPM baseline, or a compiler/test failure with its exact source location and reproduction command.

- [x] **Step 1: Run the smallest complete FirstAidLive suite**

```bash
FIRSTAID_PACKAGE=FirstAidLive scripts/ios/swiftTest.sh
```

Expected success: `swift test` exits 0 and reports no failing `Testing` tests.

- [ ] **Step 2: If compilation fails, preserve the first diagnostic and identify its ownership**

```bash
FIRSTAID_PACKAGE=FirstAidLive scripts/ios/swiftTest.sh 2>&1 | tee /tmp/firstaid-live-test.log
rg -n 'error:|fatal error:|OpenQuestion' /tmp/firstaid-live-test.log
```

Expected outcome: one concrete compiler diagnostic, including the file and symbol that is missing or mismatched; no implementation change yet.

- [ ] **Step 3: Stop on a behavioural failure and create a separate root-cause plan from the captured test name and assertion**

Expected outcome: this validation plan never invents production behavior from an unknown failure. The new plan must name the failing Swift test, its owning source API, and its exact expected value before any source edit begins.

### Task 2: Validate the guarded Gemma Open Question stack

**Files:**
- Inspect: `ios/GemmaRunner/GemmaRunnerCore/OpenQuestionEngine.swift`
- Inspect: `ios/GemmaRunner/GemmaRunnerCore/OpenQuestionResponseGuard.swift`
- Inspect: `ios/GemmaRunner/FirstAidOpenQuestionBridge/FirstAidOpenQuestionBridge.swift`
- Test: `ios/GemmaRunner/GemmaRunnerCoreTests/OpenQuestionEngineTests.swift`
- Test: `ios/GemmaRunner/GemmaRunnerCoreTests/OpenQuestionResponseGuardTests.swift`
- Test: `ios/GemmaRunner/FirstAidOpenQuestionBridgeTests/FirstAidOpenQuestionBridgeTests.swift`

**Interfaces:**
- Consumes: `OpenQuestionRequest`, `OpenQuestionResponse`, and `OpenQuestionPlan` from Tasks 1 and existing packages.
- Produces: `OpenQuestionEngine.resolveOpenQuestion(_:)` returning guarded text or `nil`, and bridge callbacks scoped to their original question/stage.

- [x] **Step 1: Run the complete GemmaRunner suite**

```bash
FIRSTAID_PACKAGE=GemmaRunner scripts/ios/swiftTest.sh
```

Expected success: the complete suite, including `OpenQuestionEngineTests`, `OpenQuestionResponseGuardTests`, and bridge tests, exits 0.

- [ ] **Step 2: Classify any failure before changing code**

```bash
FIRSTAID_PACKAGE=GemmaRunner scripts/ios/swiftTest.sh 2>&1 | tee /tmp/gemma-runner-test.log
rg -n 'error:|Issue recorded|failed|OpenQuestion|PriorityScheduler' /tmp/gemma-runner-test.log
```

Expected outcome: distinguish compile/link configuration failures from a failed safety, timeout, priority, or stale-result assertion.

- [ ] **Step 3: Stop on a functional failure and create a separate root-cause plan**

Expected outcome: the next plan starts with a new Swift Testing assertion in the owning test file and specifies the one engine, guard, scheduler, or bridge invariant that the captured output disproved.

### Task 3: Compile the application target without signing

**Files:**
- Inspect: `ios/FirstAidCopilotApp/FirstAidCopilotApp/ContentView.swift`
- Inspect: `ios/FirstAidCopilotApp/FirstAidCopilotApp/GemmaNluSetup.swift`
- Inspect: `ios/FirstAidCopilotApp/FirstAidCopilotApp/SelfTestRunner.swift`
- Inspect: `ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: package product `FirstAidLive` and bridge products registered by the Xcode project.
- Produces: a full device-target compilation independent of code-signing availability.

- [x] **Step 1: Compile the app for a generic iOS device with code signing disabled**

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj \
  -scheme FirstAidCopilotApp -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Expected success: `** BUILD SUCCEEDED **` and process exit status 0.

- [ ] **Step 2: If it fails, collect the first compiler error and trace the imported module/file-list boundary**

```bash
rg -n 'error:|No such module|Cannot find|Multiple commands produce' /tmp/firstaid-app-build.log
```

Expected outcome: identify whether the root cause is source syntax, a Swift package product dependency, or an Xcode project file registration mismatch.

- [ ] **Step 3: Stop on a source-level compile failure and create a focused correction plan**

Expected outcome: if the build reports a project registration, package-product, or source diagnostic, the corrective plan names that exact diagnostic and adds a test at the closest package boundary before source is changed.

### Task 4: Re-establish device and service prerequisites before physical deployment

**Files:**
- Inspect: `scripts/ios/Run-FirstAidCopilotAppOnDevice.sh`
- Inspect: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/SpeechRecognizerService.swift`
- Inspect: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/AsrErrorPolicy.swift`
- Inspect: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/Coach/DiagnosticsSheet.swift`

**Interfaces:**
- Consumes: a connected unlocked iPhone, `DEVELOPMENT_TEAM`, and (for `NLU=1` or `OPEN_QUESTION=1`) a usable `.litertlm` model already copied to app data.
- Produces: either an evidence-backed device self-test log or a clear external prerequisite for the user.

- [x] **Step 1: Check, without changing the device, whether the named iPhone is available**

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcrun devicectl list devices
```

Expected success condition: UDID `$DEVICE_ID` is listed as connected and available.

- [x] **Step 2: Check local deployment prerequisites without printing secrets**

```bash
test -n "${DEVELOPMENT_TEAM:-}" && echo 'DEVELOPMENT_TEAM=set' || echo 'DEVELOPMENT_TEAM=unset'
find models -type f -name '*.litertlm' -maxdepth 6 2>/dev/null | head -n 5
```

Expected success condition: signing team is set and a licensed model path is available for the requested Gemma path.

- [ ] **Step 3: Run the deterministic physical self-test only when the two prerequisites are satisfied**

```bash
SELF_TEST=1 DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
scripts/ios/Run-FirstAidCopilotAppOnDevice.sh
```

Expected success: build, install, launch, and scripted self-test all exit 0.

- [ ] **Step 4: Run `NLU=1` and `OPEN_QUESTION=1` variants only after deterministic validation and model presence**

```bash
SELF_TEST=1 NLU=1 OPEN_QUESTION=1 DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
GEMMA_MODEL_FILE='models/gemma/gemma-4-E2B-it-litert-lm/gemma-4-E2B-it.litertlm' \
scripts/ios/Run-FirstAidCopilotAppOnDevice.sh
```

Expected success: device console records source `gemma_nlu` for the NLU turn and a guarded Open Question outcome without stale callback application.

## Plan self-review

- Coverage: Task 1 validates policy/UI-core, Task 2 validates scheduling/guard/bridge, Task 3 validates app integration, and Task 4 covers the two device-dependent interrupted sessions (NLU and ASR diagnostics).
- Placeholder scan: no implementation work is prescribed without first deriving its exact failing assertion from captured output; deployment values remain intentionally unavailable until the connected phone and user-owned signing/model assets are observed.
- Type consistency: `OpenQuestionPlan` flows FirstAidLiveCore → FirstAidOpenQuestionBridge → `OpenQuestionRequest` → `OpenQuestionEngine`, while results return as `OpenQuestionAnswerResult` to card state/UI.
