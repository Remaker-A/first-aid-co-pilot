# iOS Remote Voice Test Bridge Design

**Date:** 2026-08-11<br>
**Status:** Approved in conversation; awaiting written-spec review<br>
**Scope:** Debug-only development tooling for exercising the iPhone production Function C path from a Mac microphone

## Outcome

Build a local development bridge in which the Mac captures one Chinese utterance, converts it to a final transcript, and sends only that transcript to the FirstAidCopilotApp running on the paired iPhone. The iPhone must process the text through `LiveSessionViewModel.submitTranscript`, the deterministic resolver, `OpenQuestionPolicy`, the shared `PriorityScheduler`, the real LiteRT/Gemma runner, and `OpenQuestionResponseGuard`. The iPhone then sends UI-only answer updates back to a browser on the Mac.

The phone microphone is never opened by this bridge. Gemma inference remains on the iPhone. The bridge is not a second agent path and has no API for constructing intents, facts, reducer events, stage changes, handover content, or tool actions.

## Approaches Considered

### Selected: Mac WebSocket relay, iPhone as outbound client

The Mac runs a small Node HTTP/WebSocket relay and serves a loopback-only browser console. The iPhone initiates the device WebSocket connection to the Mac. This direction works with iOS networking constraints and avoids exposing a listener inside the app.

Advantages:

- The existing iPhone app and real Gemma runtime remain authoritative.
- Only short JSON text crosses the network; no PCM streaming or duplicate STT implementation is needed on iOS.
- The Mac browser can use the Mac microphone and show incremental rule/model states.
- The relay can be unit-tested independently of AVFoundation and LiteRT.

Trade-offs:

- The Mac and iPhone must be able to reach each other on the local network even though build/install/console traffic uses the current wired CoreDevice connection.
- The first Debug launch may show the iOS local-network permission prompt.
- Browser speech recognition availability depends on the browser; typed input remains a diagnostic fallback.

### Rejected for the interactive goal: `devicectl --console` only

`devicectl` already provides a reliable iPhone-to-Mac log stream over the current wired connection, but it has no live stdin channel into an already-running app. Re-launching once per question would reload the model and would not exercise stale-result or same-session behavior.

### Rejected for v1: raw Mac audio streamed to iPhone

Function C consumes a final transcript, not audio. Streaming PCM would add codecs, buffering, VAD, audio-session behavior and latency without improving coverage of the Gemma/policy/guard path. It would also make a broken phone microphone irrelevant in a more complicated way than necessary.

## Security and Build Boundary

- The network implementation is compiled only under `#if DEBUG`; Release receives an inert stub whose factory always returns `nil`.
- The bridge starts only when all of these launch arguments are valid:
  - `--remote-voice-test`
  - `--open-question`
  - `--remote-voice-url=ws://<mac-host>:<port>/ws/device`
  - `--remote-voice-token=<32-or-more-hex-characters>`
- The relay generates a fresh random token per run. Every WebSocket must authenticate with a `hello` message before any other frame is accepted.
- The browser console page is served only to loopback clients. The iPhone can reach `/ws/device`, but another LAN device cannot download the token-bearing page.
- At most one authenticated iPhone device connection is accepted. Additional device connections are refused instead of replacing the active device silently.
- Control messages are capped at 16 KiB; request identifiers are capped at 64 characters; transcript text is trimmed, must contain 1...120 Swift characters, and confidence is clamped to `0...1`.
- The only control command in v1 is `transcript`. There are no remote tap, intent, stage, state, persistence, handover or tool commands.
- Neither the transcript nor answer diagnostics are persisted by the relay. The browser retains only its in-memory view until refresh.

## Wire Protocol

Every frame is UTF-8 JSON text. Unknown fields are ignored, but unknown message types and invalid required fields are rejected.

### Authentication

Browser to relay:

```json
{"type":"hello","role":"control","token":"<run-token>"}
```

iPhone to relay:

```json
{"type":"hello","role":"device","token":"<run-token>"}
```

Relay acknowledgement:

```json
{"type":"hello_ok","role":"device","device_connected":true}
```

### Mac transcript command

```json
{
  "type":"transcript",
  "request_id":"mac-q-001",
  "text":"旁边的人还能做什么？",
  "confidence":0.95
}
```

The relay forwards this command only to the authenticated iPhone. If no device is connected, it returns a `device_unavailable` error to the originating browser and does not queue the transcript for later replay.

### iPhone answer update

```json
{
  "type":"open_question_update",
  "request_id":"mac-q-001",
  "question_id":"open_question_123",
  "stage":"S7_CPR_LOOP",
  "category":"bystander_roles",
  "phase":"supplemented",
  "question":"旁边的人还能做什么？",
  "rule_answer":"继续按压，让旁人拨打120并取AED。",
  "supplement":"让旁人准备轮换",
  "model_status":"accepted",
  "guard_rejection":null,
  "latency_ms":420,
  "visible_expires_at_ms":1786380000000
}
```

Updates are incremental. A request normally emits `rule_answer`, then `supplementing`, then either `supplemented` or `degraded`. The browser merges updates by `request_id`. A deterministic non-open-question transcript emits a `turn_result` containing only stage and public UI text, making it clear that Function C did not trigger.

The result does not contain `SessionState`, confirmed facts, raw session logs, handover data, evidence rows or tool payloads.

## Mac Components

### `src/voice/iosRemoteTestRelay.js`

A dependency-free relay state machine around authenticated peer objects. It owns role authentication, the single-device invariant, control-to-device validation, device-to-control broadcasting and disconnect notifications. It performs no speech recognition and never imports the voice agent service.

### `scripts/ios/remoteVoiceBridge.mjs`

A Node 20 entry point using the repository's minimal WebSocket framing implementation. It:

- binds the device WebSocket endpoint on `0.0.0.0` at a configurable port, default `8788`;
- serves the browser console only to loopback HTTP clients;
- generates or accepts the per-run token;
- prints the browser URL, device URL and connection state without printing clinical session data;
- shuts down all peers cleanly on `SIGINT` or `SIGTERM`.

### Browser console

The relay serves a small self-contained page with:

- device/control connection indicators;
- one-shot `SpeechRecognition`/`webkitSpeechRecognition` using `zh-CN` and the Mac's selected input device;
- a typed-text fallback using the exact same transcript command;
- the recognised transcript;
- current iPhone stage;
- category, rule answer, optional supplement, model state, latency and guard rejection;
- an in-memory chronological event log.

Recognition is deliberately not continuous. It stops after one final transcript before the iPhone can speak, preventing phone TTS from being captured and replayed as another user command.

### `scripts/ios/Run-RemoteVoiceTest.sh`

An orchestrator that:

- checks Node, Xcode, the selected paired iPhone, signing team and model path without printing secret material;
- derives the Mac `.local` hostname and a fresh token;
- starts `remoteVoiceBridge.mjs` and opens the loopback browser console;
- launches `Run-FirstAidCopilotAppOnDevice.sh` with the current device identifier, `OPEN_QUESTION=1`, and the remote URL/token arguments;
- leaves the relay in the foreground until the user presses Control-C and then cleans up only the relay process it started.

The existing device script gains optional `REMOTE_VOICE_URL` and `REMOTE_VOICE_TOKEN` environment variables. Supplying one without the other is an error.

## iPhone Components

### Protocol and configuration in `FirstAidLiveCore`

Pure, macOS-testable types define:

- `RemoteVoiceTestConfiguration.parse(arguments:)`;
- `RemoteVoiceCommand` decoding and `validatedTranscript()`;
- `RemoteVoiceUpdate` encoding;
- exact bounds and stable error codes.

These types contain no networking and expose no reducer/event constructors.

### `RemoteVoiceTestController` in the app target

The Debug implementation uses `URLSessionWebSocketTask` and:

- connects to the configured Mac URL;
- sends the authenticated device `hello`;
- receives one command at a time and invokes `LiveSessionViewModel.submitTranscript(_:asrConfidence:)` on the main actor;
- observes `openQuestionCard` and public UI state to send incremental UI-only updates;
- associates the Mac `request_id` with the generated `questionID` before model results can arrive;
- accepts bridge diagnostics carrying that `questionID`, model status, guard rejection and latency;
- sends no answer after a newer request supersedes the mapping;
- retries connection with bounded 1, 2, 4, then 5 second delays while the Debug app remains active;
- never queues a transcript received while the app is disconnected or not authenticated.

The Release stub cannot create a controller and contains no socket behavior.

### Existing integration points

- `ContentView` creates the controller only from a valid Debug configuration, starts it after the shared Gemma prewarm completes, and fans open-question diagnostics to both the existing UI diagnostic log and the controller.
- `FirstAidOpenQuestionBridge` diagnostics gain `questionID` and optional `latencyMs` so diagnostics are correlated without parsing human-readable log strings.
- `LiveSessionViewModel` remains the only app entry for submitted text. No direct call from the controller to `OpenQuestionPolicy`, `OpenQuestionEngine`, the reducer or the session is allowed.
- The Xcode Debug configuration adds `NSLocalNetworkUsageDescription` and allows local `.local` networking for the WebSocket. Release does not receive these debug descriptions/exceptions.

## Failure Behavior

- Browser STT unavailable or permission denied: show the problem and keep typed input enabled.
- No iPhone connection: reject the command immediately with `device_unavailable`; never replay it after reconnection.
- Invalid token or first frame: close with a policy error and do not reveal peer state.
- Invalid transcript: return a stable validation error and do not forward it.
- Mac relay restart: iPhone reconnects with bounded backoff; the browser shows disconnected state.
- iPhone model not ready, timeout, queue drop, guard rejection or model failure: return `degraded` while preserving and displaying the rule answer.
- New transcript, tap or stage change: existing Function C invalidation remains authoritative; the controller reports the resulting card removal/update and cannot revive the stale supplement.
- Connection loss after sending a transcript: no retry is attempted because replaying a user statement could duplicate a clinical turn.

## Test Strategy

### Node unit tests

- authentication is required before commands;
- bad role/token/oversized or malformed frames are rejected;
- exactly one device is accepted;
- only a validated transcript can flow control to device;
- device updates broadcast to authenticated controls only;
- no-device commands fail immediately and are never queued;
- disconnect state reaches controls;
- the browser page is loopback-only and includes one-shot speech plus typed fallback.

### Swift package tests

- launch configuration is inert by default and rejects partial, non-WebSocket or weak-token configurations;
- a complete Debug argument set parses exactly;
- transcript validation trims, bounds length and clamps confidence;
- unknown commands fail closed;
- updates encode without any session/fact/handover/tool fields;
- open-question bridge diagnostics preserve question identity, latency and guard reason.

### Build verification

- all `FirstAidCore`, `FirstAidLive`, `GemmaRunner` and Node tests pass;
- Debug generic iOS build succeeds with the real controller;
- Release generic iOS build succeeds with the inert stub and no enabled remote path;
- shared assets and `git diff --check` pass.

### Physical acceptance on the currently paired iPhone

1. Confirm device `$DEVICE_ID` is wired, available, unlocked and in Developer Mode.
2. Start the orchestrator with the existing `.litertlm` model and signing team.
3. Accept the one-time local-network permission on the iPhone.
4. Wait for the browser to show `device_ready` after the one shared model prewarm.
5. Speak `旁边的人还能做什么？` into the MacBook microphone.
6. Confirm the browser receives the rule answer immediately and then a guarded model supplement or quiet degraded state within the iPhone engine's 1.8 second budget.
7. Ask a second question while a first result is pending and confirm the old result cannot overwrite it.
8. Advance the iPhone UI to S7, ask a CPR question, and confirm the rule answer preserves `继续按压` and the Eyes-Off body remains unchanged.
9. Confirm no iPhone microphone permission or capture is required by the remote bridge.

## Non-goals

- Testing the broken iPhone microphone, iOS `AVAudioEngine`, `SFSpeechRecognizer` or ASR self-hearing gate.
- Streaming or storing Mac microphone audio.
- Providing a remote-control surface for buttons, tools, handover, camera or clinical facts.
- Running Gemma on the Mac.
- Adding a production network API, cloud service, persistent transcript log or multi-device service.
- Replacing the existing on-device typed/voice UI.

## Success Criteria

The feature is complete when a user can speak a Chinese open question into the MacBook microphone, see that final transcript sent to the paired iPhone, and receive the iPhone production Function C rule/model/guard result in the Mac browser, with the phone microphone unused and Release builds unable to activate the bridge.
