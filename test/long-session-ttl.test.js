// Long-session regression guard: crossing an event's `ttl_ms` boundary must not
// unwind the session.
//
// Why this exists: `src/voice/service.js` replays the WHOLE accumulated event
// history through `runAgentPipeline` on every turn, and
// `sessionReducer.isExpiredEvent` judges expiry against the real wall clock
// (`receivedAt = new Date()`), not against the replayed event's own turn. So once
// an event is older than its `ttl_ms`, it is dropped from EVERY subsequent
// replay -- permanently.
//
// The `session_started` event is the only carrier of `adult_likely: true`
// (service.js `createSessionStartedEvent`, default ttl 30 min). When it expires,
// `cprStartRule.decideCprStart` hits `if (!adult) return OUT_OF_SCOPE` and the
// whole session collapses to S0_INIT with an empty TTS -- i.e. the coach goes
// silent mid-CPR on any session that outlives the TTL (an EMS delay past 30
// minutes is entirely ordinary).
//
// These tests are deterministic and do not sleep: events are BACKDATED so that
// `now - timestamp > ttl_ms` holds at assert time, which exercises the exact
// same code path as real elapsed time.
import assert from "node:assert/strict";
import test from "node:test";

import { runAgentPipeline } from "../src/agent/runPipeline.js";
import { AgentStage, AgentStageOrder } from "../src/domain/stages.js";

const TTL_MS = 30 * 60 * 1000;
const SESSION_ID = "long_session_ttl";

// Build the funnel S0->S4: session_started (adult prior) + scene safe +
// unresponsive + no normal breathing. `ageMs` backdates the whole sequence.
function buildFunnelEvents(ageMs, { ttlMs = TTL_MS } = {}) {
  const base = Date.now() - ageMs;
  const at = (offsetMs) => new Date(base + offsetMs).toISOString();
  const event = (index, extra) => ({
    schema_version: "perception_event.v0.1",
    event_id: `${SESSION_ID}_evt_${index}`,
    session_id: SESSION_ID,
    timestamp: at(index * 1000),
    mode: "demo_assisted",
    ttl_ms: ttlMs,
    ...extra,
  });
  const utterance = (index, text, intent) =>
    event(index, {
      source: "stt",
      event_type: "user_utterance",
      user_input: { stt_text: text, intent, confidence: 0.9, source: "stt" },
    });

  return [
    event(0, {
      source: "voice_server",
      event_type: "session_started",
      metadata: { adult_likely: true, recording: true },
    }),
    utterance(1, "现场安全", "scene_safe"),
    utterance(2, "没反应", "patient_unresponsive"),
    utterance(3, "没有正常呼吸", "no_normal_breathing"),
  ];
}

function replay(events) {
  return runAgentPipeline({
    events,
    sessionId: SESSION_ID,
    mode: "demo_assisted",
    // Mirrors the live voice path, which opts out of Gemma (service.js:238-250).
    useGemma: false,
  });
}

function stageRank(stage) {
  return AgentStageOrder.indexOf(stage);
}

test("a fresh replay reaches the arrest funnel and retains the adult scope prior", () => {
  const result = replay(buildFunnelEvents(0));

  assert.equal(result.state.current_stage, AgentStage.S4_SUSPECTED_ARREST);
  assert.equal(result.state.scope.adult_likely, true);
  assert.equal(result.state.confirmed_facts.responsive, false);
  assert.equal(result.state.confirmed_facts.normal_breathing, false);
});

test("crossing the ttl boundary does not drop the adult scope prior", () => {
  const aged = replay(buildFunnelEvents(TTL_MS + 60 * 1000));

  // `adult_likely` gates `decideCprStart`; losing it means OUT_OF_SCOPE and no CPR.
  assert.equal(
    aged.state.scope.adult_likely,
    true,
    "adult_likely must survive past the event ttl; losing it forces decideCprStart to OUT_OF_SCOPE",
  );
});

test("crossing the ttl boundary does not regress the stage", () => {
  const fresh = replay(buildFunnelEvents(0));
  const aged = replay(buildFunnelEvents(TTL_MS + 60 * 1000));

  assert.ok(
    stageRank(aged.state.current_stage) >= stageRank(fresh.state.current_stage),
    `stage regressed across the ttl boundary: ${fresh.state.current_stage} -> ${aged.state.current_stage}`,
  );
  assert.notEqual(
    aged.state.current_stage,
    AgentStage.S0_INIT,
    "an established session must never fall back to S0_INIT just because its events aged out",
  );
});

test("crossing the ttl boundary does not erase confirmed patient facts", () => {
  const aged = replay(buildFunnelEvents(TTL_MS + 60 * 1000));

  assert.equal(aged.state.confirmed_facts.responsive, false);
  assert.equal(aged.state.confirmed_facts.normal_breathing, false);
});

test("an established session still produces real guidance after the ttl boundary", () => {
  const aged = replay(buildFunnelEvents(TTL_MS + 60 * 1000));
  const last = aged.actions.at(-1);
  const spoken = last?.tts?.text ?? "";

  assert.notEqual(spoken, "", "the coach must not go silent mid-session when events age out");
  // A non-empty string alone is not enough: on collapse the agent still emits the
  // generic `fallback_template` filler ("我会继续给你一步一步提示。"), which sounds
  // like coaching while carrying no actionable instruction. Assert the session is
  // still giving stage-appropriate guidance, not placebo.
  assert.notEqual(
    last?.intent,
    "fallback_template",
    "aged-out session degraded to generic filler instead of stage-appropriate guidance",
  );
});
