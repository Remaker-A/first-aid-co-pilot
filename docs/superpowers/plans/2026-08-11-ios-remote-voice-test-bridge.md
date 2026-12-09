# iOS Remote Voice Test Bridge Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a developer speak one Chinese utterance into the Mac microphone, send only its final transcript to the paired iPhone, run the existing production Function C policy/scheduler/LiteRT-Gemma/guard path on the iPhone, and display the incremental result in a Mac browser without using the iPhone microphone.

**Architecture:** A dependency-free Node relay serves a loopback-only browser console and accepts one outbound iPhone WebSocket. The iPhone Debug app validates transcript commands, injects them exclusively through `LiveSessionViewModel.submitTranscript(_:asrConfidence:)`, observes the existing UI-only open-question card plus structured bridge diagnostics, and sends a restricted projection back to the relay. Pure Node and Swift state machines own authentication, validation, correlation, and stale-result rules; the app controller owns only `URLSessionWebSocketTask`, lifecycle, and observation. Release builds compile an inert stub and cannot open the remote socket.

**Tech Stack:** Node.js 20 (`node:http`, `node:test`, existing minimal WebSocket framing), browser Web Speech API with typed fallback, Swift 5.9, Swift Testing, SwiftPM, Combine, `URLSessionWebSocketTask`, SwiftUI, Xcode/xcodebuild, `xcrun devicectl`, zsh.

## Global Constraints

- Preserve every pre-existing worktree change. Never use reset, checkout, clean, broad staging, or a formatting pass over unrelated files.
- The current NLU, ASR, proactive-cue, Function C, and UI changes are user-owned concurrent work. Do not rewrite their architecture while adding this debug bridge.
- In particular, make only the named minimal edits to `ContentView.swift`, `FirstAidOpenQuestionBridge.swift`, `FirstAidOpenQuestionBridgeTests.swift`, `project.pbxproj`, and `Run-FirstAidCopilotAppOnDevice.sh`; inspect their diff immediately before and after every edit.
- Do not modify `GemmaNluSetup.makeStack()`, `PriorityScheduler`, `GemmaNLUEngine`, `OpenQuestionEngine`, `LiveNluAugmenting`, `NluCoordinator`, `PerceptionEventFactory`, `IntentResolver`, `SessionReducer`, facts, handover, or tool actions for this feature.
- `LiveSessionViewModel.submitTranscript(_:asrConfidence:)` is the only permitted remote-input entry point. The remote protocol must expose no intent, fact, reducer event, button, stage mutation, handover, camera, microphone, or tool command.
- The Mac sends text JSON only. Do not stream, record, save, or relay PCM/audio. Gemma inference and `OpenQuestionResponseGuard` stay on the iPhone.
- The browser must stop recognition after the first final result. It must never continuously listen while iPhone TTS can be heard.
- Default and Release behavior must remain inert. Remote behavior requires all four valid Debug launch arguments: `--remote-voice-test`, `--open-question`, `--remote-voice-url=...`, and `--remote-voice-token=...`.
- Never expose the generated token in diagnostic logs, committed fixtures, browser event history, or process listings beyond the unavoidable Debug app launch argument. Redact it from all printed commands.
- Use TDD for every behavior: add the narrow failing test, run it and observe the expected RED failure, implement the minimum code, then rerun to GREEN before broadening scope.
- A task-level commit is allowed only when every staged path is isolated new work or a previously clean file. Do not stage an overlapping dirty file merely to make a task commit; record the checkpoint and leave it uncommitted.
- Before any commit, run `git diff --cached --name-only` and confirm it contains only the paths listed in that step. Never use `git add .`, `git add -A`, or `git commit -a`.
- Do not deploy until the selected phone is reported available, unlocked, in Developer Mode, and the Mac/iPhone can reach each other on the same local network. Wired CoreDevice transport covers build/install/console, not the app's WebSocket data path.
- Physical acceptance uses device `$DEVICE_ID`, signing team `$DEVELOPMENT_TEAM`, and model `models/gemma/gemma-4-E2B-it-litert-lm/gemma-4-E2B-it.litertlm`, unless a fresh read-only preflight proves one changed.

---

### Task 1: Build the pure Node relay protocol with authentication and fail-closed routing

**Files:**

- Create: `src/voice/iosRemoteTestRelay.js`
- Create: `test/ios-remote-test-relay.test.js`

**Public interface:**

```js
export const IOS_REMOTE_TEST_MAX_MESSAGE_BYTES = 16 * 1024;

export function createIosRemoteTestRelay({ token, maxMessageBytes } = {}) {
  return {
    attach(peer),
    receive(peer, text),
    detach(peer),
    snapshot(),
    close(),
  };
}

// A peer supplied by the transport has only this capability surface:
// { id: string, endpointRole: "control" | "device", sendJson(value), close(code, reason) }
```

The relay owns peer authentication state internally. It must not store transcripts, updates, or a replay queue.

- [ ] **Step 1: Write the failing tests for authentication and the one-device invariant**

Create fake peers that record `sendJson` and `close` calls. Cover:

- a first message other than `hello` closes with WebSocket policy code `1008`;
- wrong token, wrong role, or a role inconsistent with `endpointRole` closes without revealing whether another device exists;
- a valid control and a valid device receive `hello_ok`;
- the second valid device is refused and cannot replace the first;
- `snapshot()` reports counts and readiness only, never token or message content.

Run:

```bash
node --test test/ios-remote-test-relay.test.js
```

Expected RED: module-not-found for `src/voice/iosRemoteTestRelay.js`.

- [ ] **Step 2: Implement hello authentication and peer lifecycle only**

Use constant-time token comparison after checking equal byte length. Require a token matching `^[0-9a-fA-F]{32,256}$` when constructing the relay. Keep authenticated controls in a `Set`, one device in a single slot, and per-peer authentication in a `Map` or `WeakMap`.

Stable error/close codes for v1:

```text
bad_json
message_too_large
authentication_required
authentication_failed
role_mismatch
device_already_connected
unsupported_message
invalid_request_id
invalid_transcript
device_unavailable
invalid_device_update
```

Run the focused test and confirm the authentication subset turns GREEN.

- [ ] **Step 3: Add failing tests for transcript validation and no-device behavior**

Test all of these boundaries:

- UTF-8 control frame over 16 KiB is rejected before `JSON.parse`;
- malformed JSON and unknown `type` fail closed;
- `request_id` is a non-empty string of at most 64 characters;
- transcript is trimmed and must contain 1...120 JavaScript Unicode code points (`Array.from(text).length`), not UTF-16 units;
- finite confidence is clamped to `0...1`; omitted confidence remains omitted;
- a valid transcript with no device returns `device_unavailable` immediately and is never delivered after a later device connection;
- an authenticated control can send only `transcript`;
- the forwarded payload contains only `type`, `request_id`, trimmed `text`, and optional normalized `confidence`.

Run the focused test and observe RED assertions for missing routing.

- [ ] **Step 4: Implement control-to-device validation and forwarding**

Do not accept or forward fields named `intent`, `facts`, `state`, `stage`, `action`, `tool`, `handover`, or `button`; reconstruct the forwarded object from the four approved fields instead of mutating the caller's object.

Run:

```bash
node --test test/ios-remote-test-relay.test.js
```

Expected GREEN: every validation and no-replay assertion passes.

- [ ] **Step 5: Add failing tests for restricted device updates and disconnect notifications**

Allow the device to emit only:

- `device_ready`;
- `open_question_update`;
- `turn_result`;
- a protocol `error` associated with a request.

For `open_question_update`, reconstruct a whitelist projection containing only the design-spec fields. Reject nested objects and any key from the clinical deny-list. Confirm updates broadcast only to authenticated controls. Confirm device detach sends a `device_status` update and does not retain a prior transcript.

- [ ] **Step 6: Implement update projection, detach, and close, then run regression tests**

```bash
node --test test/ios-remote-test-relay.test.js test/ws-backpressure.test.js
git diff --check -- src/voice/iosRemoteTestRelay.js test/ios-remote-test-relay.test.js
```

Expected GREEN: relay tests pass and the existing WebSocket framing/backpressure tests remain unchanged.

- [ ] **Step 7: Commit only the two isolated new files**

```bash
git add src/voice/iosRemoteTestRelay.js test/ios-remote-test-relay.test.js
git diff --cached --name-only
git commit -m "feat: add authenticated iOS remote test relay"
```

Expected staged paths: exactly the two files above.

---

### Task 2: Add the loopback browser console and dependency-free HTTP/WebSocket server

**Files:**

- Modify: `src/voice/wsGateway.js`
- Create: `src/voice/iosRemoteTestConsole.js`
- Create: `src/voice/iosRemoteTestServer.js`
- Create: `scripts/ios/remoteVoiceBridge.mjs`
- Create: `test/ios-remote-test-server.test.js`
- Test: `test/ws-backpressure.test.js`

**Public interfaces:**

```js
// wsGateway.js: keep the existing default behavior for all current callers.
export function acceptWebSocket(req, socket, head, options = {})

// New option on MiniWebSocketConnection; existing default remains 16 MiB.
// { maxFrameBytes?: number, maxAudioBacklogBytes?: number }

export function createIosRemoteTestServer({
  token,
  host = "0.0.0.0",
  port = 8788,
  logger = console,
} = {}) {
  return { start(), close(), address(), relay };
}

export function renderIosRemoteTestConsole({ token, controlPath = "/ws/control" })
```

- [ ] **Step 1: Write failing server tests before changing WebSocket framing**

Tests must verify:

- `GET /` from `127.0.0.1`, `::1`, or IPv4-mapped loopback returns the console;
- the same request with a simulated non-loopback `remoteAddress` returns `403` and no token;
- `/healthz` returns readiness without a token or transcript;
- unknown routes return `404`;
- upgrades are accepted only for `/ws/control` and `/ws/device`;
- each transport peer gets the endpoint role from its URL, not from untrusted JSON;
- transport passes `maxFrameBytes: 16 * 1024` to the existing WebSocket parser.

Run:

```bash
node --test test/ios-remote-test-server.test.js
```

Expected RED: new server exports do not exist.

- [ ] **Step 2: Export and parameterize the existing WebSocket acceptor minimally**

Change only these details in `wsGateway.js`:

- export `acceptWebSocket`;
- add `this.maxFrameBytes`, defaulting to the existing `MAX_FRAME_BYTES`;
- compare parsed payload length against `this.maxFrameBytes`;
- preserve the existing 16 MiB default for `attachVoiceWsGateway` and all voice tests.

Run:

```bash
node --test test/ws-backpressure.test.js test/voice-live-streaming.test.js
```

Expected GREEN: no regression in the existing live voice gateway.

- [ ] **Step 3: Implement the HTTP/upgrade adapter and rerun focused tests**

`iosRemoteTestServer.js` must adapt each `MiniWebSocketConnection` into the Task 1 peer surface, feed text frames to `relay.receive`, call `relay.detach` on close, reject binary frames, and close all sockets on shutdown. It must never import `liveSession.js` or create the Node voice agent.

Run the focused server test. Expected GREEN for HTTP, role assignment, and lifecycle behavior.

- [ ] **Step 4: Write failing content tests for one-shot Mac speech and typed fallback**

Assert the generated HTML/JavaScript contains behavior, not just labels:

- selects `window.SpeechRecognition || window.webkitSpeechRecognition`;
- sets `lang = "zh-CN"`, `continuous = false`, and `interimResults = true`;
- sends only the first `event.results[index].isFinal` transcript;
- calls `recognition.stop()` before sending;
- disables the listen button while recognizing;
- keeps typed submit enabled when speech recognition is unavailable or microphone permission fails;
- both paths call the same `sendTranscript(text, confidence)` function;
- sends control `hello` after socket open;
- generates request IDs no longer than 64 characters;
- merges incremental updates by `request_id` and displays stage, category, rule answer, supplement, status, guard rejection, and latency;
- stores events in DOM memory only and contains no `localStorage`, `sessionStorage`, IndexedDB, fetch upload, or audio recording code.

- [ ] **Step 5: Implement the self-contained browser console**

Inject the run token as JSON-escaped data at render time. Never render it into the visible page or event log. Use `ws://127.0.0.1:<port>/ws/control` from the current page origin so the browser stays loopback-only.

Run the focused content tests and confirm GREEN.

- [ ] **Step 6: Add the Node CLI and test its safe configuration surface**

`remoteVoiceBridge.mjs` must:

- accept `--host`, `--port`, and `--mac-hostname`, but no token command-line option;
- read an optional `REMOTE_VOICE_TOKEN` environment variable, or generate
  `crypto.randomBytes(32).toString("hex")` when it is absent;
- print the browser URL, redacted device URL, and connection status, never the token;
- handle `SIGINT`/`SIGTERM` by awaiting `server.close()`;
- expose a `main(argv, dependencies)` function or pure argument parser so tests do not need to spawn a long-lived process.

Run:

```bash
node --test test/ios-remote-test-server.test.js
npm test
git diff --check -- src/voice/wsGateway.js src/voice/iosRemoteTestConsole.js src/voice/iosRemoteTestServer.js scripts/ios/remoteVoiceBridge.mjs test/ios-remote-test-server.test.js
```

Expected GREEN: all Node tests pass.

- [ ] **Step 7: Commit only files that were clean before this task**

```bash
git add src/voice/wsGateway.js src/voice/iosRemoteTestConsole.js src/voice/iosRemoteTestServer.js \
  scripts/ios/remoteVoiceBridge.mjs test/ios-remote-test-server.test.js
git diff --cached --name-only
git commit -m "feat: serve Mac console for iPhone Gemma testing"
```

Expected staged paths: exactly the five listed paths. If `wsGateway.js` acquired unrelated concurrent edits, do not commit it; leave the entire task checkpoint uncommitted rather than splitting a non-buildable commit.

---

### Task 3: Define the pure Swift wire contract, launch gate, and stale-request tracker

**Files:**

- Create: `ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/RemoteVoiceTestProtocol.swift`
- Create: `ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/RemoteVoiceTestProtocolTests.swift`

**Core contracts:**

```swift
public enum RemoteVoiceTestConfigurationResolution: Sendable, Equatable {
    case disabled
    case enabled(RemoteVoiceTestConfiguration)
    case invalid(RemoteVoiceTestError)
}

public struct RemoteVoiceTestConfiguration: Sendable, Equatable {
    public let url: URL
    public let token: String

    public static func resolve(arguments: [String])
        -> RemoteVoiceTestConfigurationResolution
}

public enum RemoteVoiceTestError: String, Error, Sendable, Equatable, Codable {
    case incompleteConfiguration = "incomplete_configuration"
    case openQuestionRequired = "open_question_required"
    case invalidURL = "invalid_url"
    case insecureRemoteHost = "insecure_remote_host"
    case invalidToken = "invalid_token"
    case badJSON = "bad_json"
    case unsupportedCommand = "unsupported_command"
    case invalidRequestID = "invalid_request_id"
    case invalidTranscript = "invalid_transcript"
}

public struct RemoteVoiceCommand: Decodable, Sendable, Equatable {
    public let type: String
    public let requestID: String?
    public let text: String?
    public let confidence: Double?

    public func validatedTranscript()
        -> Result<RemoteVoiceTranscript, RemoteVoiceTestError>
}

public struct RemoteVoiceTranscript: Sendable, Equatable {
    public let requestID: String
    public let text: String
    public let confidence: Double?
}

public struct RemoteVoiceUpdate: Encodable, Sendable, Equatable {
    // Private stored representation plus constrained static factories only.
    public static func deviceReady(stage: String) -> Self
    public static func openQuestion(
        requestID: String,
        card: OpenQuestionCardState,
        modelStatus: String?,
        guardRejection: String?,
        latencyMs: Int?
    ) -> Self
    public static func turnResult(
        requestID: String,
        stage: String,
        mainText: String,
        secondaryText: String
    ) -> Self
    public static func error(requestID: String?, error: RemoteVoiceTestError) -> Self
}

public struct RemoteVoiceRequestTracker: Sendable, Equatable {
    public mutating func begin(requestID: String)
    public mutating func bind(questionID: String) -> Bool
    public func requestID(for questionID: String) -> String?
    public mutating func finish(questionID: String)
    public mutating func clear()
}
```

- [ ] **Step 1: Write failing launch-configuration tests**

Cover:

- no remote-related arguments returns `.disabled`;
- any partial set returns `.invalid(.incompleteConfiguration)`;
- `--remote-voice-test` without `--open-question` returns `.invalid(.openQuestionRequired)`;
- only `ws://` is accepted for v1; path must be exactly `/ws/device`;
- loopback device URLs are rejected because an iPhone cannot reach the Mac through its own loopback;
- `.local`, private IPv4, and link-local IPv6 Mac hosts are accepted; public Internet hosts are rejected;
- token is 32...256 hexadecimal characters;
- duplicate URL or token arguments are invalid rather than last-one-wins;
- a complete set produces the exact URL/token without enabling NLU.

Run:

```bash
FIRSTAID_PACKAGE=FirstAidLive scripts/ios/swiftTest.sh --filter RemoteVoiceTestProtocolTests
```

Expected RED: the new types are not defined.

- [ ] **Step 2: Implement configuration parsing with no ProcessInfo dependency**

Keep parsing pure and injectable. The app target, not this type, decides whether `DEBUG` is compiled. Do not import Network, UIKit, Combine, or Gemma modules.

Run the focused tests. Expected GREEN for configuration only.

- [ ] **Step 3: Write failing command-decoding and transcript-validation tests**

Cover snake-case keys, unknown command types, malformed JSON at the decoding call site, request-ID length, whitespace-only text, exactly 120 and 121 extended grapheme clusters, confidence `-0.1`, `1.1`, `NaN`/infinity rejection during decoding or validation, and the absence of clinical command fields.

The normalized transcript must use Swift `String.count`, trim surrounding whitespace/newlines, preserve interior Chinese punctuation, and clamp only finite confidence.

- [ ] **Step 4: Implement command validation and constrained update encoding**

Encode with snake-case keys matching the approved protocol. Add a test that encodes every update factory and recursively asserts the JSON contains none of:

```text
session state facts confirmed_facts evidence handover intent action tool button
```

Also assert nil supplement/guard/latency keys are either omitted or encoded consistently with the browser merger.

- [ ] **Step 5: Write failing request-tracker tests for correlation and stale rejection**

Test:

- `begin("mac-q-1")` then `bind("phone-q-1")` maps both IDs;
- beginning `mac-q-2` supersedes and makes `phone-q-1` unresolvable;
- a second bind cannot replace the current bound question silently;
- finishing or clearing removes the mapping;
- a diagnostic/card for an old question ID cannot acquire the new request ID.

- [ ] **Step 6: Implement the tracker and run the complete FirstAidLive suite**

```bash
FIRSTAID_PACKAGE=FirstAidLive scripts/ios/swiftTest.sh
git diff --check -- \
  ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/RemoteVoiceTestProtocol.swift \
  ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/RemoteVoiceTestProtocolTests.swift
```

Expected GREEN: the complete FirstAidLive suite passes and no app/iOS framework is needed.

- [ ] **Step 7: Commit the two isolated new Swift files**

```bash
git add \
  ios/Packages/FirstAidLive/Sources/FirstAidLiveCore/RemoteVoiceTestProtocol.swift \
  ios/Packages/FirstAidLive/Tests/FirstAidLiveCoreTests/RemoteVoiceTestProtocolTests.swift
git diff --cached --name-only
git commit -m "feat: define iOS remote voice test protocol"
```

Expected staged paths: exactly the two files above.

---

### Task 4: Add question identity and accepted-result latency to Function C diagnostics

**Files:**

- Modify: `ios/GemmaRunner/FirstAidOpenQuestionBridge/FirstAidOpenQuestionBridge.swift`
- Modify: `ios/GemmaRunner/FirstAidOpenQuestionBridgeTests/FirstAidOpenQuestionBridgeTests.swift`
- Inspect only: `ios/GemmaRunner/GemmaRunnerCore/OpenQuestionEngine.swift`
- Inspect only: `ios/GemmaRunner/GemmaRunnerCore/OpenQuestionTypes.swift`

**Updated contract:**

```swift
public struct OpenQuestionBridgeDiagnostic: Sendable, Equatable {
    public let questionID: String
    public let category: String?
    public let ruleAnswerUsed: Bool
    public let modelStatus: ModelStatus
    public let guardRejection: String?
    public let latencyMs: Int?
}
```

- [ ] **Step 1: Capture the pre-edit diff for both overlapping files**

```bash
git diff -- ios/GemmaRunner/FirstAidOpenQuestionBridge/FirstAidOpenQuestionBridge.swift \
  ios/GemmaRunner/FirstAidOpenQuestionBridgeTests/FirstAidOpenQuestionBridgeTests.swift \
  > /tmp/open-question-bridge-before-remote-voice.diff
```

Expected outcome: a reviewable snapshot exists before adding fields to concurrent Function C work.

- [ ] **Step 2: Extend the existing diagnostics test first and observe RED**

Update the test to assert:

- `.started` includes the submitted `questionID` and nil latency;
- `.accepted` includes the same `questionID` and response latency;
- `.guardRejected`, `.invalidated`, and `.throttled` include their originating question ID;
- rejected/model-declined responses keep latency nil unless the production engine exposes a reviewed latency contract later.

Run:

```bash
FIRSTAID_PACKAGE=GemmaRunner scripts/ios/swiftTest.sh --filter FirstAidOpenQuestionBridgeTests
```

Expected RED: `OpenQuestionBridgeDiagnostic` has no `questionID`/`latencyMs` members.

- [ ] **Step 3: Make the smallest bridge change**

Pass `plan.questionID` in the single `diagnose` helper. Add `latencyMs` as an optional helper argument and provide `response.latencyMs` only on `.accepted`. Do not change throttling, duplicate windows, epochs, request construction, the resolver protocol, or guard behavior.

- [ ] **Step 4: Run focused and full GemmaRunner suites**

```bash
FIRSTAID_PACKAGE=GemmaRunner scripts/ios/swiftTest.sh --filter FirstAidOpenQuestionBridgeTests
FIRSTAID_PACKAGE=GemmaRunner scripts/ios/swiftTest.sh
git diff --check -- ios/GemmaRunner/FirstAidOpenQuestionBridge/FirstAidOpenQuestionBridge.swift \
  ios/GemmaRunner/FirstAidOpenQuestionBridgeTests/FirstAidOpenQuestionBridgeTests.swift
```

Expected GREEN: diagnostics correlate without changing any model or clinical output.

- [ ] **Step 5: Compare the post-edit delta against the captured baseline**

```bash
git diff -- ios/GemmaRunner/FirstAidOpenQuestionBridge/FirstAidOpenQuestionBridge.swift \
  ios/GemmaRunner/FirstAidOpenQuestionBridgeTests/FirstAidOpenQuestionBridgeTests.swift
```

Expected outcome: only the two new fields, initializer/helper wiring, and assertions are attributable to this task.

Do not commit these paths in this task: they are currently part of uncommitted Function C work and staging them would claim unrelated changes.

---

### Task 5: Implement the Debug-only iPhone WebSocket controller and minimally wire the app

**Files:**

- Create: `ios/FirstAidCopilotApp/FirstAidCopilotApp/RemoteVoiceTestController.swift`
- Modify: `ios/FirstAidCopilotApp/FirstAidCopilotApp/ContentView.swift`
- Modify: `ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj/project.pbxproj`
- Inspect only: `ios/FirstAidCopilotApp/FirstAidCopilotApp/GemmaNluSetup.swift`
- Inspect only: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/LiveSessionViewModel.swift`

**Controller surface:**

```swift
@MainActor
final class RemoteVoiceTestController {
    static func makeIfEnabled(
        arguments: [String],
        viewModel: LiveSessionViewModel
    ) -> RemoteVoiceTestController?

    func startAfterModelPrewarm()
    func setApplicationActive(_ active: Bool)
    func handle(_ diagnostic: OpenQuestionBridgeDiagnostic)
    func stop()
}
```

The full implementation and every `URLSessionWebSocketTask` reference live inside `#if DEBUG`. The `#else` implementation exposes the same no-op surface but `makeIfEnabled` always returns nil.

- [ ] **Step 1: Capture existing integration diffs before editing**

```bash
git diff -- ios/FirstAidCopilotApp/FirstAidCopilotApp/ContentView.swift \
  ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj/project.pbxproj \
  > /tmp/firstaid-app-before-remote-voice.diff
```

Also record the existing PBX source list and Debug/Release build-setting object IDs. Re-read the files immediately before applying the patch in case another terminal changed them.

- [ ] **Step 2: Add the controller skeleton and register it in the app target**

Before editing `project.pbxproj`, generate two unused 24-character uppercase hexadecimal IDs, one `PBXFileReference` and one `PBXBuildFile`. Add the file exactly once to:

- `PBXFileReference`;
- the `FirstAidCopilotApp` group;
- `PBXBuildFile`;
- the app target's `PBXSourcesBuildPhase`.

Run:

```bash
rg -n "RemoteVoiceTestController.swift" ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj/project.pbxproj
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj \
  -scheme FirstAidCopilotApp -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Expected first RED/then GREEN progression: build initially fails on skeleton dependencies until imports/stub signatures are present; after the minimal skeleton it succeeds with no socket behavior yet.

- [ ] **Step 3: Implement configuration gate and authenticated connection**

The Debug controller must:

- resolve `RemoteVoiceTestConfiguration` from injected arguments;
- refuse `.disabled` and log one non-clinical line for `.invalid` without including token/URL query data;
- create one `URLSessionWebSocketTask` to `/ws/device` only after `startAfterModelPrewarm()`;
- send `{"type":"hello","role":"device","token":"..."}` first;
- ignore transcript frames until `hello_ok` is received;
- after `hello_ok`, send `RemoteVoiceUpdate.deviceReady(stage:)` with the
  current public UI stage;
- accept text frames only and cap UTF-8 data at 16 KiB before decoding;
- never start `SpeechRecognizerService`, request microphone permission, or alter `ui.micState`;
- reconnect only while the app is active with delays of 1, 2, 4, and then 5 seconds; maintain a generation token so stopped/old tasks cannot reconnect;
- cancel the WebSocket and pending reconnect task on background/stop.

No transcript replay is permitted across connection loss.

- [ ] **Step 4: Implement transcript injection and immediate result projection**

For each validated command, on `MainActor`:

1. `tracker.begin(requestID:)` before submission;
2. remember the current `openQuestionCard?.questionID` only to detect a newly-created card;
3. call exactly `viewModel.submitTranscript(transcript.text, asrConfidence: transcript.confidence)`;
4. if a new card now exists, bind its `questionID` and send an `open_question_update` immediately with its rule answer/phase;
5. otherwise send `turn_result` with only `ui.stage.rawValue`, `ui.mainText`, and `ui.secondaryText`;
6. never serialize the view model, reducer/session, facts, log lines, tool detail, handover, or persistence state.

If another command arrives, its `begin` supersedes the prior mapping. A late card or diagnostic can be sent only when `tracker.requestID(for:)` still resolves that exact `questionID`.

- [ ] **Step 5: Observe card changes and merge bridge diagnostics**

Subscribe to `viewModel.$openQuestionCard` on `MainActor`. Send incremental `rule_answer`, `supplementing`, `supplemented`, or `degraded` projections for only the active mapped card. Cache at most the active question's latest diagnostic so output can include `model_status`, `guard_rejection`, and `latency_ms`; clear it when the tracker supersedes/finishes.

Fan out the existing diagnostic closure in `ContentView.makeViewModel()`:

```swift
nlu?.openQuestion?.onDiagnostic = { [weak viewModel, weak remoteVoice] diagnostic in
    // Preserve the existing UI diagnostic text exactly, adding only identity/
    // latency fields if useful for the UI log.
    viewModel?.appendDiagnostic(...)
    remoteVoice?.handle(diagnostic)
}
```

Because the controller is created after the view model, use a local optional/controller holder during assembly or assign the closure after controller construction; do not create a second view model, stack, runner, scheduler, or engine.

- [ ] **Step 6: Start only after the existing single shared prewarm**

Extend `ContentView.assembled` to retain the controller. In the existing `.task`:

```swift
await Self.prewarmGemma()
Self.assembled.remoteVoice?.startAfterModelPrewarm()
prewarming = false
```

Forward `scenePhase == .active` to `setApplicationActive(true)` and inactive/background to `false`. Keep the existing recovery/persistence calls intact. Do not change `GemmaNluSetup.makeStack()`; `--open-question` already creates exactly one scheduler and one prewarm task.

- [ ] **Step 7: Add Debug-only local-network plist settings**

Add only to target Debug build configuration `E7E08E35D8B59E442086D534` (reconfirm the ID before editing):

```text
INFOPLIST_KEY_NSLocalNetworkUsageDescription = "用于从本机 Mac 调试台接收急救问答测试文字；仅在开发调试模式启用。";
INFOPLIST_KEY_NSAppTransportSecurity_NSAllowsLocalNetworking = YES;
```

Do not add Bonjour browsing because the app connects to an explicit `.local` URL. Do not add either key to Release.

- [ ] **Step 8: Build both configurations and inspect generated plists**

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj \
  -scheme FirstAidCopilotApp -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj \
  -scheme FirstAidCopilotApp -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Use `xcodebuild -showBuildSettings` or the actual built `Info.plist` paths reported by these commands to assert:

- Debug contains local-network purpose and local ATS allowance;
- Release contains neither key;
- both builds succeed;
- no second Gemma/LiteRT runner appears in the diff.

- [ ] **Step 9: Review the integration delta and do not commit overlapping files**

```bash
git diff --check -- \
  ios/FirstAidCopilotApp/FirstAidCopilotApp/RemoteVoiceTestController.swift \
  ios/FirstAidCopilotApp/FirstAidCopilotApp/ContentView.swift \
  ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj/project.pbxproj
git diff -- ios/FirstAidCopilotApp/FirstAidCopilotApp/ContentView.swift \
  ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj/project.pbxproj
```

Expected outcome: ContentView changes are limited to retaining/starting/lifecycle/diagnostic fan-out; project changes are limited to one file registration and Debug-only settings. Leave these paths uncommitted because both integration files already contain concurrent work.

---

### Task 6: Add safe Mac-to-device launch orchestration

**Files:**

- Create: `scripts/ios/Run-RemoteVoiceTest.sh`
- Modify: `scripts/ios/Run-FirstAidCopilotAppOnDevice.sh`
- Create: `test/ios-remote-test-launch.test.js`

**Environment contract:**

```text
Required by orchestrator:
  DEVELOPMENT_TEAM

Defaults:
  DEVICE_ID="$DEVICE_ID"
  REMOTE_VOICE_PORT=8788
  GEMMA_MODEL_FILE=/absolute/repo/model/path

Optional:
  PUSH_GEMMA_MODEL=1  # pass GEMMA_MODEL_FILE to device runner; otherwise reuse seeded model
  REMOTE_VOICE_MAC_HOSTNAME=<override>.local
```

- [ ] **Step 1: Write failing launch-validation tests**

Use `node:test` plus `child_process.spawnSync` with temporary/fake commands where needed. Cover:

- the existing device runner rejects URL without token and token without URL before building;
- invalid scheme, path, token, or token-bearing URL is rejected;
- valid URL/token append all of `--remote-voice-test`, `--open-question`, `--remote-voice-url=...`, and `--remote-voice-token=...` after the bundle identifier;
- remote mode does not append `--nlu` unless `NLU=1` was independently requested;
- shell syntax passes `zsh -n`;
- printed diagnostics redact the token.

To keep tests from invoking Xcode, factor launch-argument construction into a sourceable function or add a documented `PRINT_APP_ARGS_ONLY=1` test hook that performs validation and prints redacted argument names without executing build/install/launch.

Run:

```bash
node --test test/ios-remote-test-launch.test.js
```

Expected RED: the paired remote variables and orchestrator are not implemented.

- [ ] **Step 2: Extend the existing device runner minimally**

Add optional documented variables `REMOTE_VOICE_URL` and `REMOTE_VOICE_TOKEN`. Supplying either one requires the other and requires `OPEN_QUESTION=1`. Append launch args only after validation. Do not alter current `SELF_TEST`, `NLU`, model push, signing, install, or console semantics.

Re-run focused tests and confirm the existing no-remote argument path remains byte-for-byte equivalent in the test projection.

- [ ] **Step 3: Implement the orchestrator preflight and lifecycle**

`Run-RemoteVoiceTest.sh` must:

1. resolve the repository root from its own location;
2. validate Node >=20, Xcode tools, signing team, model file, and port;
3. query `xcrun devicectl list devices` and require the selected device to be available;
4. derive `$(scutil --get LocalHostName).local` unless overridden;
5. generate a fresh 64-hex-character token using `openssl rand -hex 32`;
6. start `remoteVoiceBridge.mjs` with the token in `REMOTE_VOICE_TOKEN` (not a
   command-line argument) and without printing it;
7. wait for `/healthz`, then `open http://127.0.0.1:<port>/`;
8. invoke the device runner with `OPEN_QUESTION=1`, remote URL/token, selected device, and optional model push;
9. retain the relay in the foreground and clean up only its own PID on `EXIT`, `INT`, or `TERM`.

Do not use a broad `pkill`, do not kill other terminals, and do not save the token to the repository.

- [ ] **Step 4: Run launch tests and syntax/static checks**

```bash
node --test test/ios-remote-test-launch.test.js
zsh -n scripts/ios/Run-RemoteVoiceTest.sh
zsh -n scripts/ios/Run-FirstAidCopilotAppOnDevice.sh
rg -n "REMOTE_VOICE|remote-voice" scripts/ios/Run-RemoteVoiceTest.sh \
  scripts/ios/Run-FirstAidCopilotAppOnDevice.sh
git diff --check -- scripts/ios/Run-RemoteVoiceTest.sh \
  scripts/ios/Run-FirstAidCopilotAppOnDevice.sh test/ios-remote-test-launch.test.js
```

Expected GREEN: validation, redaction, exact launch placement, and shell syntax all pass.

- [ ] **Step 5: Commit only safely isolated paths**

`Run-FirstAidCopilotAppOnDevice.sh` already has concurrent Function C edits, so do not stage it. The new orchestrator depends on that uncommitted integration and should remain in the same uncommitted checkpoint unless the final staged diff can be proven coherent without claiming the earlier script changes.

At minimum, keep `test/ios-remote-test-launch.test.js` and `Run-RemoteVoiceTest.sh` reviewable as separate new-file diffs; do not force a partial commit merely to satisfy a commit cadence.

---

### Task 7: Run full regression, Release-boundary checks, and physical acceptance

**Files:**

- Verify: all files from Tasks 1–6
- Inspect: `ios/FirstAidCopilotApp/FirstAidCopilotApp/GemmaNluSetup.swift`
- Inspect: `ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/LiveSessionViewModel.swift`
- Inspect: `ios/GemmaRunner/GemmaRunnerCore/PriorityScheduler.swift`
- Inspect: generated Debug/Release app `Info.plist`

- [ ] **Step 1: Run every deterministic suite with fresh output**

```bash
npm test
scripts/ios/swiftTest.sh
FIRSTAID_PACKAGE=FirstAidLive scripts/ios/swiftTest.sh
FIRSTAID_PACKAGE=GemmaRunner scripts/ios/swiftTest.sh
```

Expected success: all four commands exit 0. Record actual test/suite counts; do not reuse counts from an earlier run.

- [ ] **Step 2: Build Debug and Release app targets from the final tree**

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj \
  -scheme FirstAidCopilotApp -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj \
  -scheme FirstAidCopilotApp -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Expected success: both print `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Audit the clinical and Release boundaries statically**

```bash
rg -n "URLSessionWebSocketTask|submitTranscript|submitIntent|PerceptionEvent|SessionReducer|handover|Tool" \
  ios/FirstAidCopilotApp/FirstAidCopilotApp/RemoteVoiceTestController.swift
rg -n "remoteVoice|RemoteVoice" \
  ios/FirstAidCopilotApp/FirstAidCopilotApp/GemmaNluSetup.swift \
  ios/GemmaRunner/GemmaRunnerCore/PriorityScheduler.swift
git diff --check
```

Expected audit:

- socket references occur only inside the Debug implementation;
- `submitTranscript` is the only mutating view-model entry invoked by remote input;
- zero remote references exist in scheduler or NLU assembly internals;
- no remote update type can encode session/fact/handover/tool payloads;
- whitespace check passes.

- [ ] **Step 4: Reconfirm real-device prerequisites read-only**

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun devicectl list devices
test -f models/gemma/gemma-4-E2B-it-litert-lm/gemma-4-E2B-it.litertlm
scutil --get LocalHostName
```

Expected success: device `$DEVICE_ID` is available, the model exists, and a `.local` host can be derived. Confirm Mac and iPhone local-network connectivity separately from wired CoreDevice availability.

- [ ] **Step 5: Start the real bridge**

If the model is already seeded in the app container:

```bash
DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
DEVICE_ID="$DEVICE_ID" \
scripts/ios/Run-RemoteVoiceTest.sh
```

If it is not seeded, add `PUSH_GEMMA_MODEL=1` for this run. Expected result: the browser opens on loopback, the iPhone Debug app launches with Function C enabled and NLU disabled by default, the one-time iOS local-network permission can be accepted, and the browser shows `device_ready` after the existing shared prewarm.

- [ ] **Step 6: Accept the Mac microphone → iPhone Gemma → Mac result path**

In a browser supporting Web Speech API:

1. allow the browser to use the MacBook Pro microphone;
2. speak `旁边的人还能做什么？` once;
3. confirm recognition stops after the final transcript;
4. confirm the browser first shows the iPhone rule answer;
5. confirm it then shows either a guarded supplement or a quiet degraded state within the engine's 1.8-second inference budget;
6. confirm the displayed `stage`, `category`, `model_status`, `guard_rejection`, and `latency_ms` match the iPhone Function C card/diagnostic state;
7. confirm no iPhone microphone permission or iPhone audio capture is required.

If browser STT is unavailable, type the exact same sentence and verify the same path; record that as transport/Gemma acceptance, not Mac microphone acceptance.

- [ ] **Step 7: Accept stale-result and deterministic-turn behavior**

- Submit a second question while the first supplement is pending; verify no first-question card or diagnostic is attached to the second request ID.
- Submit a deterministic fact or fixed `ask_*` question; verify the browser receives `turn_result` and Function C is not falsely reported.
- Disconnect the iPhone, submit from the browser, and verify immediate `device_unavailable`; reconnect and confirm the old transcript is never replayed.

- [ ] **Step 8: Accept the CPR safety/layout behavior on-device**

Advance through the iPhone UI to `S7_CPR_LOOP`, then ask a supported CPR open question from the Mac. Verify:

- the rule answer explicitly preserves `继续按压`;
- any supplement passed the existing guard;
- the Eyes-Off CPR body remains `主指令 + 节拍 + 按压指标` and is not displaced by a question card;
- stage, facts, tools, and handover do not change because of the answer;
- critical TTS, a 120 sheet, a new input, or a stage change still invalidates/overrides question speech as before.

- [ ] **Step 9: Review ownership and prepare the final handoff**

```bash
git status --short
git diff --stat
git diff --check
git log -5 --oneline
```

Report:

- fresh test counts and both build results;
- whether physical microphone acceptance was completed or which external prerequisite blocked it;
- files committed as isolated bridge work;
- overlapping integration files intentionally left uncommitted;
- exact command to rerun the bridge;
- confirmation that NLU remains independently controlled by `--nlu` and was not enabled by remote test mode.

Do not create a final integration commit until the user authorizes ownership of the pre-existing Function C/NLU/ASR changes or those changes have been independently committed by their original workers.

## Plan Self-Review Checklist

- [x] **Specification coverage:** Authentication, one device, 16 KiB frames, transcript/request bounds, no replay, loopback-only console, one-shot Mac speech, typed fallback, Debug-only socket, shared iPhone Gemma, `submitTranscript` entry, incremental answers, diagnostic identity/latency, bounded reconnect, launch orchestration, Debug/Release builds, and physical acceptance each have an owning task and test.
- [x] **Clinical isolation:** No task adds remote intent/fact/state/tool/handover APIs or changes reducer/NLU/model behavior. `RemoteVoiceUpdate` is a whitelist projection rather than a serialized app state.
- [x] **NLU coexistence:** The plan never edits shared scheduler assembly. Remote mode passes `--open-question` and does not pass `--nlu` unless independently requested.
- [x] **Concurrency safety:** Every overlapping dirty file has a before/after diff checkpoint and an explicit no-commit rule; isolated new files have exact staging lists.
- [x] **Type consistency:** `request_id` originates on Mac; `questionID` originates in `OpenQuestionPlan`; `RemoteVoiceRequestTracker` is the only correlation layer; `OpenQuestionBridgeDiagnostic.questionID` prevents human-log parsing and stale cross-association.
- [x] **Failure consistency:** Model timeout/drop/error/guard rejection remains a normal degraded Function C result; transport errors are stable protocol errors; neither retries a transcript nor replaces the rule answer.
- [x] **Placeholder scan:** No placeholder host, token, signing team, device ID, model path, or unsupported tool call remains in executable instructions. Runtime token/hostname are generated or validated at launch.
- [x] **Verification discipline:** Every implementation task contains a focused RED command, a GREEN command, and a broader regression command appropriate to its risk.
