# iOS Terminal Partial Recovery Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Recover a stable transcript from an empty Apple terminal result only when the current-stage deterministic resolver proves it is safe.

**Architecture:** `SpeechRecognizerService` marks an empty-terminal fallback as a distinct final origin. `LiveSessionViewModel` resolves it once and passes it through a pure `TerminalPartialRecoveryPolicy` before the existing ASR gate and reducer path; rejection acknowledges and clarifies without NLU or Function C.

**Tech Stack:** Swift 5.9, Swift Testing, Xcode iOS simulator tests, Speech.framework, FirstAidLiveCore and FirstAidLiveUI.

## Global Constraints

- iOS 17+, `zh-CN`, no new ASR or VAD dependency.
- Recovery requires an Apple terminal boundary and a partial stable for 1000ms.
- Recovery candidates never enter Gemma NLU, its cache/write-back, or Function C.
- Existing ASR gate, turnID dedupe, stage checks, reducer, handover, TTS, and tool policies remain authoritative.
- Empty partials and partials without a terminal boundary never become reducer input.
- Gemma `signal 9` remains a separate issue.

---

### Task 1: Recovery origin and deterministic policy

**Files:**
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/SpeechTurnLifecycle.swift`
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/TerminalPartialRecoveryPolicy.swift`
- Create: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/TerminalPartialRecoveryPolicyTests.swift`

**Interfaces:**
- Consumes: `ResolvedIntent`, `AgentStage`, `IntentSource`, `EscalationReason`.
- Produces: `SpeechRecognitionFinalOrigin`, `SpeechRecognitionFinal.origin`, `TerminalPartialRecoveryPolicy.evaluate(resolved:stage:)`.

- [ ] **Step 1: Write failing tests for origin defaults and policy acceptance/rejection**

```swift
#expect(SpeechRecognitionFinal(turnID: 1, text: "现场安全", confidence: nil).origin == .systemFinal)
#expect(TerminalPartialRecoveryPolicy.evaluate(
    resolved: resolved(intent: Intent("scene_safe"), source: .regex, reason: .nluDisabled),
    stage: .s1SceneSafe
) == .accept)
#expect(TerminalPartialRecoveryPolicy.evaluate(
    resolved: resolved(intent: nil, source: .stt, reason: .regexMiss, escalated: true),
    stage: .s1SceneSafe
) == .reject(.requiresModel))
#expect(TerminalPartialRecoveryPolicy.evaluate(
    resolved: resolved(intent: Intent("scene_safe"), source: .phoneticFuzzy,
                       reason: .phoneticFuzzyFastPath),
    stage: .s1SceneSafe
) == .reject(.unapprovedSource))
```

- [ ] **Step 2: Verify RED**

Run `swift test --package-path ios/Packages/FirstAidLive --filter TerminalPartialRecoveryPolicyTests`.
Expected: compile failure because the policy/origin types do not exist.

- [ ] **Step 3: Implement minimal types and pure policy**

```swift
public enum SpeechRecognitionFinalOrigin: String, Equatable, Sendable {
    case systemFinal = "system_final"
    case terminalPartialRecovery = "terminal_partial_recovery"
}

public enum TerminalPartialRecoveryRejection: String, Equatable, Sendable {
    case noIntent = "no_intent"
    case needsClarification = "needs_clarification"
    case requiresModel = "requires_model"
    case unapprovedSource = "unapproved_source"
    case unapprovedResolution = "unapproved_resolution"
    case offStageIntent = "off_stage_intent"
}
```

Accept only raw/normalized deterministic regex, stage-answer, and rule-flow fast paths with matching deterministic escalation reasons. Raw regex must include `.nluDisabled`, because that is the normal no-model result. The normalized intent must also be present in `StageAnswerScorer.shared.answerIntents(stage:)` after alias normalization, so an otherwise confident off-stage fact cannot advance the protocol. Reject in order: escalation/model, no intent, clarification, source/reason pair, off-stage intent.

- [ ] **Step 4: Verify GREEN and regression**

Run the focused command, then `swift test --package-path ios/Packages/FirstAidLive`. Expected: all pass.

- [ ] **Step 5: Commit Task 1 files only**

```bash
git add ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/SpeechTurnLifecycle.swift ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/TerminalPartialRecoveryPolicy.swift ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/TerminalPartialRecoveryPolicyTests.swift
git commit -m "feat(ios): define safe terminal partial recovery policy"
```

### Task 2: ViewModel safety gate

**Files:**
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/LiveSessionViewModel.swift`
- Modify: `ios/Packages/FirstAidLive/Tests/FirstAidLiveUITests/VoiceTurnViewModelIntegrationTests.swift`

**Interfaces:**
- Consumes: Task 1 origin and policy.
- Produces: guarded recovery branch in `handleRecognizedFinal(_:)`.

- [ ] **Step 1: Write failing integration tests**

Extend the fake final emitter with an origin defaulting to `.systemFinal`. Test recovered `现场安全` advances S1→S2 and acknowledges once. Test recovered `胸口那块我看不明白` leaves S1 unchanged, shows clarification, and keeps fake NLU/open-question invocation counts at zero. Deliver the accepted turnID twice and assert one acknowledgement/transition.

- [ ] **Step 2: Verify RED**

```bash
xcodebuild test -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj -scheme FirstAidLiveUITests -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:FirstAidLiveUITests/VoiceTurnViewModelIntegrationTests
```

Expected: assertions fail because no recovery gate exists.

- [ ] **Step 3: Implement the recovery gate before the ordinary ASR gate**

```swift
if final.origin == .terminalPartialRecovery {
    switch TerminalPartialRecoveryPolicy.evaluate(resolved: resolved, stage: ui.stage) {
    case .accept:
        appendLog("terminal_recovery_accepted: turn=\(final.turnID)")
    case .reject(let reason):
        appendLog("terminal_recovery_rejected: turn=\(final.turnID) reason=\(reason.rawValue)")
        rejectTerminalRecovery(turnID: final.turnID)
        return
    }
}
```

The rejection helper uses the existing L3 unresolved clarification and acknowledgement. It must never call `commitTranscriptTurn`, NLU, or Function C.

- [ ] **Step 4: Verify focused and full UI suites**

Run the focused command, then the same `xcodebuild test` without `-only-testing`. Expected: all pass.

- [ ] **Step 5: Commit Task 2 files only**

```bash
git add ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/LiveSessionViewModel.swift ios/Packages/FirstAidLive/Tests/FirstAidLiveUITests/VoiceTurnViewModelIntegrationTests.swift
git commit -m "fix(ios): gate terminal partials before clinical routing"
```

### Task 3: Empty-terminal candidate delivery

**Files:**
- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/TerminalPartialCandidate.swift`
- Modify: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/SpeechRecognizerService.swift`
- Create: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/TerminalPartialCandidateTests.swift`

**Interfaces:**
- Consumes: endpoint and partial-change monotonic timestamps plus Task 1 origin.
- Produces: `TerminalPartialCandidate.final(turnID:terminalText:lastPartial:lastPartialChangedAtMs:endpointAtMs:confidence:)`.

- [ ] **Step 1: Write failing 999ms/1000ms boundary tests**

```swift
#expect(candidate.final(
    turnID: 1, terminalText: "", lastPartial: "现场安全",
    lastPartialChangedAtMs: 1_000, endpointAtMs: 2_000, confidence: nil
)?.origin == .terminalPartialRecovery)
#expect(candidate.final(
    turnID: 2, terminalText: "", lastPartial: "现场",
    lastPartialChangedAtMs: 1_001, endpointAtMs: 2_000, confidence: nil
) == nil)
```

Also prove a nonempty terminal always wins with `.systemFinal` origin.

- [ ] **Step 2: Verify RED**

Run `swift test --package-path ios/Packages/FirstAidLive --filter TerminalPartialCandidateTests`. Expected: compile failure for the missing builder.

- [ ] **Step 3: Implement builder and service wiring**

The builder trims strings and requires `endpointAtMs - lastPartialChangedAtMs >= 1000`. The service stores `lastPartialChangedAtMs`, retains the endpoint timestamp, and invokes the builder when Apple returns terminal. For a recovered candidate log `terminal_empty` and `terminal_recovery_candidate`, retire the task, then deliver through the lifecycle so turnID dedupe remains authoritative. If no candidate, log `terminal_recovery_no_candidate` and use the existing recoverable failure.

- [ ] **Step 4: Verify candidate, lifecycle, package, and UI tests**

```bash
swift test --package-path ios/Packages/FirstAidLive --filter TerminalPartialCandidateTests
swift test --package-path ios/Packages/FirstAidLive --filter SpeechTurnLifecycleTests
swift test --package-path ios/Packages/FirstAidLive
xcodebuild test -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj -scheme FirstAidLiveUITests -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Expected: all commands exit 0.

- [ ] **Step 5: Commit Task 3 files only**

```bash
git add ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/TerminalPartialCandidate.swift ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/SpeechRecognizerService.swift ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/TerminalPartialCandidateTests.swift
git commit -m "fix(ios): recover deterministic turns from empty speech terminal"
```

### Task 4: Serial verification and iPhone acceptance

**Files:** Verify only; return failures to the task that owns them.

**Interfaces:** Consumes Tasks 1–3 and produces a signed installed debug app plus console evidence.

- [ ] **Step 1: Run complete automated verification serially**

```bash
swift test --package-path ios/Packages/FirstAidLive
xcodebuild test -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj -scheme FirstAidLiveUITests -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
xcodebuild build -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj -scheme FirstAidCopilotApp -configuration Debug -destination "platform=iOS,id=$DEVICE_ID"
```

Run Xcode commands serially to avoid the shared build database lock. Expected: zero failures and exit 0.

- [ ] **Step 2: Install and launch without Gemma flags**

```bash
# Set APP_PATH to the .app produced by the build above.
xcrun devicectl device install app --device "$DEVICE_ID" "$APP_PATH"
xcrun devicectl device process launch --console --device "$DEVICE_ID" --terminate-existing com.firstaidcopilot.app
```

- [ ] **Step 3: Capture canonical and rejection cases**

Verify `现场安全` advances to S2, `没有反应` to S3, and `没有正常呼吸` to the next deterministic stage with `terminal_recovery_candidate → terminal_recovery_accepted`. Verify `胸口那块我看不明白` produces rejection/clarification, no stage change, and no Gemma or Function C log. Each turn produces at most one reducer input.

- [ ] **Step 4: Record Gemma blocker separately**

Only after base acceptance, launch with `--nlu --open-question`. If iOS again terminates with `signal 9`, record it for the separate shared-model-memory issue; do not loosen this policy.

- [ ] **Step 5: Make no evidence-only commit**

If verification finds a defect, return to its owning task, add a failing test, fix it, and commit only those files. Otherwise do not create an empty commit.
