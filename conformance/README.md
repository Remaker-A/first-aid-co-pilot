# Cross-language conformance corpus

**This directory is generated. Do not hand-edit it.**
Regenerate with `node scripts/ios/genConformance.mjs`; verify with `node scripts/ios/genConformance.mjs --check`.

## What this is and why it exists

The agent protocol has three hand-maintained implementations:

| Implementation | Location | Role |
| --- | --- | --- |
| Node / JavaScript | `src/` | **Reference.** The executable oracle for this corpus. |
| Kotlin | `android/app/` | Shipping Android app. |
| Swift | `ios/Packages/FirstAidCore/` | In progress. |

They drift, and the drift is not theoretical. Two live examples:

- Kotlin's `LiveFastIntentRouter` never emitted `signs_of_life` / `patient_recovered`,
  while its own state machine (`LocalAgentTransport.kt:942`) consumed exactly those
  intents to stop compressions on return of spontaneous circulation. On Android,
  saying *"他动了"* (he moved) or *"他有呼吸了"* (he's breathing again) did **not** stop CPR.
- *"要不要打120"* (should we call 120?) was recorded as a **completed** emergency call,
  advancing S5 → S6 on a question with nobody having dialled.

Neither failed a build. Someone had to notice.

This corpus makes Node an executable oracle: `scripts/ios/genConformance.mjs` runs the
real Node core over a hand-picked set of inputs and snapshots every intermediate state,
action, validation and dispatch result. Swift and Kotlin runners replay the same inputs
and diff against the snapshot. Drift becomes a red build.

`test/conformance.test.js` closes the loop from the other side: it replays the corpus
back through the JS core, so changing `src/` without regenerating fails immediately
instead of turning the corpus into a lie the other two runners are then measured against.

## Layout

```
conformance/
  README.md          this file
  manifest.json      every case: id, kind, file, description, tags + counts by kind
  cases/*.json       one self-contained case per file, named `<case_id>.json`
```

`case_id` is always `[a-z0-9_]+` and always equals the filename stem. That is deliberate:
the corpus is copied into SwiftPM and Gradle resource bundles, where a CJK filename
invites NFC/NFD normalisation mismatches between macOS and Linux CI. The Chinese
utterance a routing case is about lives in `input.transcript`, never in the filename.

`manifest.json` is the entry point. Read `manifest.cases[]` to enumerate; every entry
has `{ case_id, kind, file, description, tags }`. `manifest.kinds` documents each kind
in one line, and `manifest.counts` gives totals.

## Every case has this envelope

```json
{
  "schema_version": "firstaid_conformance.v1",
  "case_id": "ttl_expiry_at_exactly_5000ms_is_accepted",
  "kind": "reduce_and_act",
  "description": "Exactly at the TTL: the comparison is strictly greater-than, so it is accepted.",
  "tags": ["reducer", "ttl"],
  "volatile_fields": ["action_id", "log_event.log_event_id", "..."],
  "expected": { ... }
}
```

Kind-specific fields sit alongside. `expected` is always the assertion target.

## Read this before writing a runner

### 1. Strip the volatile fields

`volatile_fields` lists identity fields you must delete from **both** sides before
comparing. They are `action_id` and `log_event_id`, wherever they appear at any depth.

The generator pins `Date` and `Math.random` so these are stable *in Node*, but they
encode a JS timestamp-in-base36 plus a counter plus a random suffix. No other language
can or should reproduce that string. Recursively drop any property named `action_id`
or `log_event_id` before your deep-equal.

Everything else — including every `timestamp` — is load-bearing and must match exactly.

### 2. Normalise intents before comparing them

`src/voice/intentResolver.js:24` `INTENT_ALIASES` folds six granular intents into three:

| Raw (Kotlin emits these) | Normalised (compare on this) |
| --- | --- |
| `normal_breathing_present` | `normal_breathing` |
| `normal_breathing_absent` | `no_normal_breathing` |
| `breathing_absent` | `no_normal_breathing` |
| `unresponsive` | `patient_unresponsive` |
| `responsive` | `patient_responsive` |

Every `intent_routing` case records **both** `intent_raw` and `intent_normalized` at
every layer. **Compare `intent_normalized`.** Comparing raw names produces a flood of
false failures against a Kotlin runner that is behaving correctly.

The mapping is also published as data in `cases/intent_alias_table.json`
(`kind: "intent_alias"`) so you can load it rather than transcribe it. Normalisation is
idempotent: normalising a canonical name is the identity.

### 3. Install the clock before each turn

`clock.now_iso` is an array with **one ISO-8601 UTC timestamp per event**. Install it as
"now" before running turn *i*.

This is not decoration. TTL expiry is judged as `now - event.timestamp > event.ttl_ms`,
so `now` cannot be inferred from the event — that is the whole point of the
`ttl_expiry_at_*` cases. Several other paths also mint a timestamp from the ambient
clock. `clock.start_iso` is `now_iso[0]`; `clock.tick_ms` is advisory metadata.

### 4. Use a fresh dispatcher per `dispatch_only` case

The haptic sink latches `start` → `update` → `stop` across dispatches. Sharing one
dispatcher makes results order-dependent.

## The six kinds

### `kind: "reduce_and_act"` — 65 cases

The core kind. Replay `events` through the per-turn agent core, starting from
`initial_state`, asserting after **every single event**.

| Field | Meaning |
| --- | --- |
| `initial_state` | Full `SessionState` to start from. |
| `events` | Array of `PerceptionEvent`. |
| `clock.now_iso[i]` | Wall clock to install before turn `i`. |
| `expected[i]` | Snapshot after turn `i`. Same length as `events`. |
| `source_script` | *(replay cases only)* Path to the demo script the events came from. |
| `script_expected_agent` | *(replay cases only)* The script's own per-step design intent. **Advisory** — assert against `expected`, and use this only to explain a failure. |

Each `expected[i]`:

```json
{
  "state":  { ...full SessionState after this turn... },
  "action": { ...full GuidanceAction... } | null,
  "source": "state_machine" | "rule_feedback" | null,
  "validation": { "ok": true, "violations": [] } | null,
  "transition": {
    "current_stage": "S3_CHECK_BREATHING",
    "next_stage":    "S4_SUSPECTED_ARREST",
    "decision":      "START_CPR"
  }
}
```

`action` is `null` for turns that produce no guidance; `validation` is `null` when there
was no action to validate. `transition.decision` is the `decideCprStart` outcome, one of
`START_CPR` / `PREPARE_EMERGENCY_CALL` / `MONITOR_AND_CALL_HELP` / `OUT_OF_SCOPE` /
`RECHECK_ON_CONFLICT`.

The reference per-turn call in Node is `stepAgentTurn(state, event)` from
`src/agent/runPipeline.js`, which internally runs `sessionReducer` →
`advanceStateMachine` (including `selectRuleFeedback`) → `validateAction`.

**Suggested implementation order.** A runner that cannot yet produce a full state can
start by asserting only `transition` and `action.intent`, then widen to `action`, then to
`state`. Do not ship with `state` unasserted: the null-vs-absent cases below are
*entirely* about state.

### `kind: "dispatch_only"` — 8 cases

One already-validated `GuidanceAction` through a fresh dispatcher.

| Field | Meaning |
| --- | --- |
| `action` | The `GuidanceAction` to dispatch. |
| `source_fixture` | Path to the Android fixture it came from. |
| `expected.channels` | Channels that reported `status: "delivered"`, in sink order. |
| `expected.fallback` | Whether the UI fallback was injected. |
| `expected.unknown_intent` | Whether the intent was outside a supplied allowlist. |
| `expected.warnings` | Warning strings, in order. |
| `expected.deliveries` | Per-channel `{ channel, status, command?, payload }`. |
| `expected.expected_android_channels` | The Android adapter's own channel vocabulary, copied verbatim from the fixture manifest. |

**The two vocabularies differ.** `expected.channels` is what the JS dispatcher reports;
`expected_android_channels` is what the Android adapter is expected to light up. Map:

- Android's `log` channel has no JS equivalent — the JS dispatcher writes the log event
  into the action, not into a channel. It never appears in `channels`.
- Android's `tool_blocked` corresponds to a JS delivery of `{ channel: "tool", status: "blocked" }`.
  A blocked tool is **not** in `channels` (only `delivered` entries are), but it **is** in
  `deliveries`. See `dispatch_06_share_video_unconfirmed`.
- Android's `ui_fallback` corresponds to `channels: ["ui"]` with `fallback: true`.
  See `dispatch_08_unknown_intent_fallback`.

Assert against `expected.channels` / `expected.deliveries` if your dispatcher follows the
JS shape; use `expected_android_channels` if you are matching the Android adapter contract.

Two fixtures carry the safety invariants worth naming:

- `dispatch_06_share_video_unconfirmed` — an unconfirmed share must be **blocked, not
  swallowed**: the tool does not execute, but `ui` and `tts` still deliver.
- `dispatch_08_unknown_intent_fallback` — an action with no renderable content must be
  rescued by the UI fallback. The user never faces a blank screen.

### `kind: "validate_action"` — 42 cases

Run the ActionValidator over `candidate` in `state`.

| Field | Meaning |
| --- | --- |
| `candidate` | The raw candidate action (pre-normalisation). |
| `state` | The session state fragment the validator sees. |
| `expected.ok` | Whether validation passed. |
| `expected.violations` | Reason codes, **in order**. |
| `expected.action` | The resulting action — the normalised candidate when `ok`, or the **rewritten safe replacement** when not. |
| `expected.rejected_action` | The normalised candidate that was rejected, or `null` when `ok`. |

Note that a failed validation still yields an `action`: the validator downgrades rather
than dropping. There are three replacements, and which one you get depends on the
violations:

- any `tool_requires_user_confirmation:*` → intent `request_share_confirmation`
- `low_priority_interrupts_critical` → intent `defer_to_critical_action`, priority `silent`
- everything else → intent `fallback_template`

Reason codes appearing in this corpus: `forbidden_speech`, `intent_forbidden:<intent>`,
`intent_not_allowed:<intent>`, `low_priority_interrupts_critical`,
`gemma_cannot_change_stage`, `gemma_tool_action_forbidden:<type>`,
`tts_exceeds_max_chars`, `tool_not_allowed:<type>`, `tool_type_missing`,
`tool_requires_user_confirmation:<type>`, `tool_confirmation_flag_missing:<type>`.

### `kind: "intent_routing"` — 73 cases

Transcript in, intent out. **This is the kind that would have caught the ROSC bug.**

```json
{
  "input": { "transcript": "他动了", "stage": "S7_CPR_LOOP" },
  "expected": {
    "classify": {
      "intent_raw": "signs_of_life",
      "intent_normalized": "signs_of_life",
      "score": 0.9,
      "candidates": [
        { "intent_raw": "...", "intent_normalized": "...", "score": 0.9, "rule_index": 8 }
      ]
    },
    "is_response_check_question": false,
    "phonetic": null,
    "resolved": {
      "intent_raw": "signs_of_life",
      "intent_normalized": "signs_of_life",
      "source": "regex",
      "confidence": 0.9,
      "needs_clarification": false,
      "escalated": false,
      "escalation_reason": "nlu_disabled",
      "slots": {}
    }
  }
}
```

Three layers, each independently assertable:

- **`classify`** — the ordered regex table in `src/voice/stt.js` `classifyIntent`.
  `candidates` is the full ranked list; `rule_index` is the position in the rule table,
  which is how ties break (lower index wins at equal score). Assert candidate order:
  the ROSC rules sit *after* the explicit responsive/breathing rules precisely so shared
  substrings like *"醒了"* (inside *"醒过来了"*) still resolve to `patient_responsive`.
- **`is_response_check_question`** — a hard pre-filter. When true, `classify` returns no
  intent and **no candidates**: the agent's own question echoed back must never become a
  patient fact.
- **`phonetic`** — the pinyin fuzzy safety net (`src/voice/phoneticIntent.js`). `null`
  when it does not fire. It is stage-gated to S6/S7/S8, runs only on a regex miss, and
  never fabricates observation facts (`slots` stays empty).
- **`resolved`** — the full `resolveUserIntent` stack. `source` is one of `regex`,
  `rule_flow_fast_path` (stage-gated readiness words at S5–S8), `phonetic_fuzzy`, or
  `gemma_nlu`. **`gemma_nlu` never appears in this corpus**: every case is generated with
  `INTENT_NLU` off and no runtime, so only the deterministic paths are exercised. A runner
  needs no model.

`resolved.intent_raw` already has aliases applied, so it equals `intent_normalized` by
construction; both are emitted so every case has the same shape and you never branch.

`slots` is the structured observation the intent produces — e.g.
`{ "normal_breathing": { "value": false, "confidence": 0.9 } }`. An empty `slots` on a
CPR-live question is itself an assertion: closed-set questions must not invent facts.

### `kind: "intent_alias"` — 1 case

Data only, no execution. `cases/intent_alias_table.json` publishes the alias map, a list
of `{ intent_raw, intent_normalized, is_alias, note }` for both alias and canonical names,
and an `idempotent` flag. Load it as your normalisation table.

### `kind: "priority_ladder"` — 1 case

Data only. `GUIDANCE_CONFLICT_PRIORITY_ORDER` and its rank constants from
`src/engine/guidanceArbitration.js`, plus the `source → rank` map. Assert the order is
**strictly decreasing** and that an unknown source degrades to
`DETERMINISTIC_FALLBACK` — never to the top.

## What is deliberately *not* here

**`kind: "vision_frames"` is not generated by this script.** The CPR vision math has its
own generator over the same `src/vision/cprMetrics.js` oracle:

- Generator: `scripts/parity/genVisionMathFixtures.mjs`
- Output: `ios/Packages/FirstAidCore/Tests/FirstAidVisionMathTests/Resources/vision_fixtures.json`

That corpus covers rate estimation, hand position, arm angle, interruption accumulation,
visibility gating and readiness. Do not duplicate it here.

## Semantics this corpus pins, and why each matters

A runner that passes everything below is very unlikely to have the class of bug that
motivated this work.

**Conflict confidence floors (`src/engine/sessionReducer.js`).** Two thresholds, both
sides of each: `CONFLICT_CONFIDENCE_FLOOR = 0.6` decides whether a contradiction is
*recorded at all*, and `STRONG_CONFIDENCE_FLOOR = 0.75` decides whether an established
fact *survives* a weaker contradiction. Cases at 0.59 / 0.60 / 0.61 and 0.74 / 0.75 / 0.76
on both the existing and the incoming side. Also: a source contradicting *itself* is a
correction, never a conflict. Getting a floor wrong changes whether CPR starts.

**TTL expiry at exactly 5000 ms.** The comparison is `now - timestamp > ttl_ms`, so 5000
is still accepted and only 5001 expires. Cases at 4999 / 5000 / 5001, plus an event with
no `ttl_ms` arriving an hour late. An off-by-one flips the operator and silently drops a
whole class of events on one platform.

**`null` vs absent for `normal_breathing` and `responsive`
(`src/engine/sessionReducer.js:594-602`, `:628-645`).** Three distinct states, of which
JSON can only express two:

| Input | Behaviour |
| --- | --- |
| Key **absent** from `patient_state` | Skipped entirely (`hasOwn` gate). Fact untouched. |
| Key present, value **`null`** | Reaches the guard, then **refuses to overwrite a confirmed boolean**. |
| Key present, value **`true`/`false`** | Overwrites — and if it contradicts, records a conflict. |

The cases show the safety consequence directly: with `normal_breathing = false`
confirmed, an explicit `null` leaves the decision at `START_CPR`, while a real `true`
flips it to `RECHECK_ON_CONFLICT` and blocks the transition. A runner that treats a
missing key as `null`, or `null` as `false`, will pass a naive intent test and still get
this wrong. Both fields, all three states.

**All five `decideCprStart` outcomes.** `OUT_OF_SCOPE`, `RECHECK_ON_CONFLICT`,
`MONITOR_AND_CALL_HELP` (twice: responsive, and normal breathing), `PREPARE_EMERGENCY_CALL`,
`START_CPR` (twice: agonal, and explicit no-normal-breathing). Each records the decision
*and* the resulting action, so a runner that gets the decision right and the wording
wrong still fails.

**The full `selectRuleFeedback` priority ladder.** Interruption → hand position →
rate low → rate high → arm bent → fatigue → AED → encouragement, each rung shown winning
and shown yielding. The subtle part is the `hasActionableFreshRate` × `interruptionSeconds >= 2`
interaction:

- `interruptionSeconds >= 2` fires the interruption correction — *unless* the rescuer is
  demonstrably still compressing at an **out-of-range** rate, in which case the seconds
  are stale and the rate correction wins.
- A rate of **0** is "stopped", never fresh.
- `compressions_started === false` is "stopped", never fresh.
- A fresh but **in-range** rate is not "actionable", so the interruption still wins.

So a stopped rescuer always hears *"不要停，继续按压。"*. Boundaries at 1.99 / 2.0 seconds
and 99 / 100 / 120 / 121 bpm. Also covered: a `recording_only` vision event carries metrics
but must never drive a correction.

**`forbidden_speech`.** Eleven phrasings across both regex families (diagnosis, outcome
promises) plus the `knowledge/safety_phrases.json` list, in Chinese and English. The scan
covers `ui.main_text` / `secondary_text` / `status_tags`, not only the spoken line, and
applies to **every** source including `state_machine`.

**`tts_exceeds_max_chars` at exactly 30 / 60.** 30 zh characters normally, 60 in the
critical stages (S4–S8). Both limits, both sides (30/31, 60/61). The count is **zh
characters only** — digits, latin and punctuation do not count — and the cap applies
**only to `source: "gemma_agent"`**; curated state-machine wording is exempt.

**The per-stage tool allowlist.** The same tool accepted in one stage and rejected in
another: `emergency_call` legal at S5 and illegal at S7; the metronome legal at S6/S7 and
illegal at S5; S2 with no allowlist at all; the two MONITOR branches allowed to call for
help without a CPR diagnosis. Plus the share guard (unconfirmed blocked, confirmed
allowed, a prompt that drops its own confirmation flag rejected) and a tool with no type
surfaced rather than dropped.

**`GUIDANCE_CONFLICT_PRIORITY_ORDER` monotonicity.** See the `priority_ladder` kind.

**The two live drifts.** `routing_rosc_*` (12 ROSC utterances plus 3 rule-ordering
guards) and `routing_ask_emergency_call_*` / `routing_emergency_called_*` (4 questions
and 4 completions). Paired with the state-machine consequences:
`rosc_s7_exits_to_monitor_breathing_on_*` (four intents, all of which must leave S7 for
MONITOR_BREATHING), `rosc_monitor_breathing_restarts_cpr_when_patient_deteriorates` (ROSC
is reversible), `ask_emergency_call_does_not_advance_s5` and its contrast
`emergency_called_advances_s5_to_s6`.

## Determinism

Regenerating must produce a byte-identical tree. Verified by:

```sh
node scripts/ios/genConformance.mjs --out=/tmp/a
node scripts/ios/genConformance.mjs --out=/tmp/b
diff -r /tmp/a /tmp/b        # must be silent
```

How it is achieved:

- The generator swaps `Date`, `Math.random` and `crypto.randomUUID` for deterministic
  stand-ins **before** the first `src/` import, so module-level evaluation sees them too.
  The virtual clock starts at `2026-01-01T00:00:00.000Z` and is advanced explicitly per
  turn; `Math.random` is a seeded LCG.
- Environment variables that the dispatcher's emergency-call demo tool and the intent
  resolver branch on are cleared, so an ambient value on a developer machine cannot
  change a recorded payload.
- Identity fields are stripped from every snapshot (see `volatile_fields`) rather than
  merely pinned.
- JSON is emitted with **sorted object keys**, so a `diff -r` between two generations
  isolates real behaviour changes from property-insertion-order artifacts. Array order is
  preserved everywhere — it is semantically load-bearing throughout this protocol.
- `manifest.json` carries **no `generated_at`** stamp, for the obvious reason.

## Keeping the corpus honest

- `node --test` runs `test/conformance.test.js`, which replays the whole corpus against
  the JS core and shells out to `genConformance.mjs --check`. Changing `src/` without
  regenerating fails there.
- `scripts/ios/syncSharedAssets.sh` copies `conformance/cases/*.json` into
  `ios/Packages/FirstAidCore/Tests/FirstAidConformanceTests/Resources/conformance/cases/`.
  Run it (or `--check` it in CI) after regenerating.
