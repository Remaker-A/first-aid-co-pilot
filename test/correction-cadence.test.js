// Correction-cadence guard: repeated corrections must respect the cooldown the
// action itself declares.
//
// Why this exists: the throttle metadata is fully plumbed but never enforced.
// `stateMachine.js` emits `min_interval_ms: 8000` with
// `throttle_key: "correction.rate_low"`, `actionValidator.normalizeAction`
// faithfully carries both onto every action, and `SessionState.cooldowns` is
// initialized in `types.js` / `sessionReducer.js` -- but NOTHING ever reads
// `cooldowns`, and no dispatcher consults `min_interval_ms`. There is no
// consumer anywhere in `src/dispatch/`, `src/voice/liveSession.js`, or Android.
//
// The result at the real emit cadence (Android's
// `LiveSessionViewModel.VISION_EMIT_INTERVAL_MS = 1_000L`) is the same correction
// spoken once per second: 11-12 repetitions of "再快一点，跟着节拍按。" inside 12
// seconds, against a declared 8s cooldown. Mid-compression that noise competes
// with the rescuer's own rhythm, which is exactly what the cooldown was for.
//
// README documents this cooldown as if it were in force ("correction.rate_low 8s
// cooldown"), so these tests hold the code to the documented contract.
import assert from "node:assert/strict";
import test from "node:test";

import { stepAgentTurn } from "../src/agent/runPipeline.js";
import { AgentStage } from "../src/domain/stages.js";
import { createInitialSessionState } from "../src/engine/sessionReducer.js";

const T0 = Date.parse("2026-06-04T13:30:00.000Z");
const at = (offsetMs) => new Date(T0 + offsetMs).toISOString();

// Matches Android's vision emit cadence (LiveSessionViewModel.kt:1246).
const EMIT_INTERVAL_MS = 1000;
const TICKS = 12;

function createCprLoopState(sessionId) {
  return createInitialSessionState({
    session_id: sessionId,
    timestamp: at(0),
    current_stage: AgentStage.S7_CPR_LOOP,
    scope: { scene_safe: true, adult_likely: true },
    confirmed_facts: {
      responsive: false,
      normal_breathing: false,
      agonal_breathing: true,
      suspected_cardiac_arrest: true,
      conflicts: [],
      evidence: [],
    },
    tool_state: { emergency_call_status: "started" },
    cpr_state: {
      started: true,
      started_at: at(0),
      total_compressions: 20,
      current_rate: 85,
      average_rate: 85,
      quality_score: 60,
      last_interruption_seconds: 0,
      last_correction: null,
      hand_position: "center",
      arm_straight: true,
      quality_source: "vision_cpr",
      quality_confidence: 0.9,
    },
  });
}

// A persistently-too-slow rate: the underlying fault never clears, so the rule
// layer wants to correct on every single tick. That is correct rule behavior --
// the cooldown is what should collapse it into a humane cadence.
function createSlowRateEvent(index, sessionId) {
  return {
    event_id: `${sessionId}_evt_${index}`,
    session_id: sessionId,
    timestamp: at(index * EMIT_INTERVAL_MS),
    source: "vision_cpr",
    event_type: "cpr_quality_update",
    metadata: {},
    cpr_quality: {
      compressions_started: true,
      compression_rate: 85,
      hand_position: "center",
      arm_straight: true,
      vision_ready: true,
      pose_coverage: 0.9,
      frame_stability: 0.9,
      observed_window_ms: 1200,
      interruption_seconds: 0,
    },
  };
}

// Drive `TICKS` seconds of steady 1Hz vision events through the agent.
function runCadence(sessionId) {
  let state = createCprLoopState(sessionId);
  const emitted = [];

  for (let index = 0; index < TICKS; index += 1) {
    const timestamp = at(index * EMIT_INTERVAL_MS);
    const turn = stepAgentTurn(state, createSlowRateEvent(index, sessionId), {
      now: () => timestamp,
    });
    state = turn.state;
    if (turn.action) {
      emitted.push({ atMs: index * EMIT_INTERVAL_MS, action: turn.action });
    }
  }

  return { state, emitted };
}

test("the rate correction declares a throttle key and a minimum interval", () => {
  const { emitted } = runCadence("cadence_metadata");
  const correction = emitted.find((entry) => entry.action.intent === "correct_compression_rate");

  assert.ok(correction, "expected at least one rate correction from a persistently slow rate");
  assert.equal(correction.action.throttle_key, "correction.rate_low");
  assert.equal(correction.action.min_interval_ms, 8000);
});

test("repeated corrections are throttled to the declared min_interval_ms", () => {
  const { emitted } = runCadence("cadence_count");
  const corrections = emitted.filter(
    (entry) => entry.action.intent === "correct_compression_rate",
  );
  const minIntervalMs = corrections[0]?.action.min_interval_ms ?? 8000;
  const windowMs = (TICKS - 1) * EMIT_INTERVAL_MS;
  // Over an 11s span with an 8s floor, at most 2 may be spoken (t=0 and t>=8s).
  const allowed = Math.floor(windowMs / minIntervalMs) + 1;

  assert.ok(
    corrections.length <= allowed,
    `emitted ${corrections.length} "${corrections[0]?.tts?.text ?? "correct_compression_rate"}" ` +
      `corrections in ${windowMs}ms; min_interval_ms=${minIntervalMs} allows at most ${allowed}`,
  );
});

test("consecutive corrections sharing a throttle key are spaced by min_interval_ms", () => {
  const { emitted } = runCadence("cadence_spacing");
  const corrections = emitted.filter(
    (entry) => entry.action.intent === "correct_compression_rate",
  );

  for (let index = 1; index < corrections.length; index += 1) {
    const previous = corrections[index - 1];
    const current = corrections[index];
    if (previous.action.throttle_key !== current.action.throttle_key) {
      continue;
    }
    const gap = current.atMs - previous.atMs;
    assert.ok(
      gap >= current.action.min_interval_ms,
      `corrections on "${current.action.throttle_key}" were ${gap}ms apart, ` +
        `below the declared ${current.action.min_interval_ms}ms floor`,
    );
  }
});

test("the same correction text is not repeated on back-to-back seconds", () => {
  const { emitted } = runCadence("cadence_repeat");
  const spokenTexts = emitted
    .map((entry) => entry.action.tts?.text ?? "")
    .filter((text) => text !== "");

  for (let index = 1; index < spokenTexts.length; index += 1) {
    assert.notEqual(
      spokenTexts[index],
      spokenTexts[index - 1],
      `"${spokenTexts[index]}" was spoken on consecutive ${EMIT_INTERVAL_MS}ms ticks`,
    );
  }
});

test("dispatching a throttled action records its cooldown on the session state", () => {
  const { state, emitted } = runCadence("cadence_cooldowns");
  const throttleKeys = new Set(
    emitted.map((entry) => entry.action.throttle_key).filter(Boolean),
  );

  assert.ok(throttleKeys.size > 0, "expected at least one throttle_key to be emitted");
  // `cooldowns` exists on SessionState but is currently write-only: nothing ever
  // populates or reads it, which is why the floor above is never applied.
  assert.ok(state.cooldowns, "SessionState.cooldowns must be present to enforce throttling");
  for (const key of throttleKeys) {
    assert.ok(
      Object.hasOwn(state.cooldowns, key),
      `cooldowns has no entry for "${key}", so the ${key} floor can never be enforced`,
    );
  }
});
