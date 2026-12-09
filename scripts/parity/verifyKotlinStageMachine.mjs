// Kotlin/JS parity guard for the medical flow state machine.
//
// Why this exists: `LocalAgentTransport.kt` (the Android offline path) is a SECOND,
// hand-maintained state machine, not the "受控执行壳" (controlled execution shell)
// the README describes. It has drifted from `src/engine/stateMachine.js` in ways
// that weaken the medical gates:
//
//   1. S4 is skipped. Kotlin's `nextStage` maps S3_CHECK_BREATHING directly to
//      S5_CALL_EMERGENCY; Node routes S3 -> S4_SUSPECTED_ARREST -> S5. The S4 case
//      exists in the Kotlin `when` but is unreachable from S3.
//   2. There is no adult-scope gate. `LocalSession` has no `adultLikely` field at
//      all, so `CprStartDecision.OUT_OF_SCOPE` -- the rule that keeps this
//      adult-only MVP from coaching CPR on a child -- has no equivalent offline.
//      Node enforces it in `cprStartRule.js:32`.
//
// Following the convention set by `verifyKotlinFastIntentRouter.mjs`, this parses
// the ACTUAL Kotlin source and evaluates its transition table in Node, so it runs
// with no JVM and no Android SDK. Set KOTLIN_TRANSPORT_PATH to check a different
// copy of the file.
//
// Usage: node scripts/parity/verifyKotlinStageMachine.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { runAgentPipeline } from "../../src/agent/runPipeline.js";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const TRANSPORT_PATH = process.env.KOTLIN_TRANSPORT_PATH
  ? path.resolve(process.env.KOTLIN_TRANSPORT_PATH)
  : path.join(
      REPO_ROOT,
      "android/app/src/main/java/com/firstaid/copilot/live/LocalAgentTransport.kt",
    );
const src = fs.readFileSync(TRANSPORT_PATH, "utf8");

// ---------------------------------------------------------------------------
// 1. Structural checks against the real Kotlin source.
// ---------------------------------------------------------------------------

// Isolate `fun nextStage(...)` so we read the transition table, not the whole file.
const nextStageBody = (() => {
  const start = src.indexOf("fun nextStage(");
  if (start < 0) throw new Error("could not find fun nextStage in " + TRANSPORT_PATH);
  const from = src.slice(start);
  const end = from.indexOf("\n    fun actionFor(");
  return end < 0 ? from : from.slice(0, end);
})();

// Extract `"SX" -> ...` arms, capturing the arm body up to the next arm.
function armFor(stage) {
  const re = new RegExp(`"${stage}"\\s*->([\\s\\S]*?)(?=\\n\\s{12}"|\\n\\s{12}else\\s*->)`);
  return nextStageBody.match(re)?.[1] ?? "";
}

const structural = [
  {
    name: "S3_CHECK_BREATHING routes through S4_SUSPECTED_ARREST (not straight to S5)",
    pass: /S4_SUSPECTED_ARREST/.test(armFor("S3_CHECK_BREATHING")),
    detail: () =>
      "Kotlin S3 arm targets: " +
      (armFor("S3_CHECK_BREATHING").match(/"(S\d[A-Z_]*|MONITOR_\w+)"/g) ?? []).join(", "),
  },
  {
    name: "LocalSession tracks the adult scope prior (adultLikely)",
    pass: /var\s+adultLikely/.test(src),
    detail: () => "no `adultLikely` field in LocalSession -> OUT_OF_SCOPE is unreachable offline",
  },
  {
    name: "the offline path can refuse out-of-scope (non-adult) patients",
    pass: /OUT_OF_SCOPE|outOfScope|out_of_scope/.test(src),
    detail: () => "no out-of-scope decision anywhere in the offline transport",
  },
  {
    name: "corrections carry throttle metadata (throttle_key / min_interval_ms)",
    pass: /throttle_key|throttleKey/.test(src) && /min_interval_ms|minIntervalMs/.test(src),
    detail: () => "offline actions omit throttle metadata, so no cooldown can be applied",
  },
  {
    name: "the offline path tracks conflicting facts / recheck",
    pass: /recheckRequired|recheck_required|conflicts/.test(src),
    detail: () => "no conflict/recheck state offline; contradictory observations are ignored",
  },
];

// ---------------------------------------------------------------------------
// 2. Behavioral trajectory parity: same events into both implementations.
// ---------------------------------------------------------------------------

// Kotlin `nextStage` + the `applyEvent` fields it depends on, transcribed from the
// same file. Kept deliberately literal so drift shows up as a diff here.
function kotlinTrajectory(events) {
  let currentStage = "S0_INIT";
  let sceneSafe = null;
  let responsive = null;
  let normalBreathing = null;
  let agonalBreathing = null;
  let emergencyCallStarted = false;
  let cprStarted = false;
  let aedAvailable = false;
  let fatigueLevel = null;
  const trajectory = [];

  const isCprStartStage = (stage) =>
    stage === "S6_CPR_READY" ||
    stage === "S7_CPR_LOOP" ||
    stage === "S8_ASSISTANCE" ||
    stage.startsWith("MONITOR");
  const isHandoverRequested = (e) =>
    e.type === "handover_requested" ||
    e.metadata?.ems_arrived === true ||
    e.intent === "paramedics_arrived" ||
    e.intent === "emergency_team_arrived";
  const isSignsOfLife = (e) =>
    ["signs_of_life", "patient_recovered", "patient_responsive", "responsive",
      "normal_breathing", "normal_breathing_present"].includes(e.intent) ||
    e.metadata?.signs_of_life === true ||
    e.patientState?.signs_of_life === true;
  const isCprRestart = (e) =>
    ["continue_cpr", "no_normal_breathing", "breathing_absent", "agonal_breathing",
      "patient_unresponsive", "unresponsive", "compressions_reported"].includes(e.intent) ||
    e.metadata?.cpr_restart === true ||
    Object.keys(e.cprQuality ?? {}).length > 0;
  const isFatigueHigh = () => fatigueLevel === "high" || fatigueLevel === "exhausted";

  for (const event of events) {
    // --- applyEvent ---
    if (event.metadata?.scene_safe !== undefined) sceneSafe = event.metadata.scene_safe;
    if (event.patientState?.scene_safe !== undefined) sceneSafe = event.patientState.scene_safe;
    if (event.patientState?.responsive !== undefined) responsive = event.patientState.responsive;
    if (event.patientState?.normal_breathing !== undefined) {
      normalBreathing = event.patientState.normal_breathing;
    }
    if (event.patientState?.agonal_breathing !== undefined) {
      agonalBreathing = event.patientState.agonal_breathing;
    }
    if (event.deviceState?.emergency_call_status === "started" ||
        event.deviceState?.emergency_call_status === "connected") {
      emergencyCallStarted = true;
    }
    if (event.rescuerState?.fatigue_level !== undefined) {
      fatigueLevel = event.rescuerState.fatigue_level;
    }
    if (event.metadata?.aed_available === true) aedAvailable = true;
    if (Object.keys(event.cprQuality ?? {}).length > 0) {
      if (event.cprQuality.compressions_started !== undefined) {
        cprStarted = event.cprQuality.compressions_started;
      }
    }
    switch (event.intent) {
      case "scene_safe": sceneSafe = true; break;
      case "scene_unsafe": sceneSafe = false; break;
      case "patient_responsive": case "responsive": responsive = true; break;
      case "patient_unresponsive": case "unresponsive": responsive = false; break;
      case "normal_breathing": case "normal_breathing_present": normalBreathing = true; break;
      case "no_normal_breathing": case "normal_breathing_absent": case "breathing_absent":
        normalBreathing = false; break;
      case "agonal_breathing": normalBreathing = false; agonalBreathing = true; break;
      case "emergency_called": emergencyCallStarted = true; break;
      case "continue_cpr": case "compressions_reported":
        if (currentStage === "S5_CALL_EMERGENCY") emergencyCallStarted = true;
        if (isCprStartStage(currentStage)) cprStarted = true;
        break;
      case "step_done": if (currentStage === "S6_CPR_READY") cprStarted = true; break;
      case "aed_available": aedAvailable = true; break;
      default: break;
    }

    // --- nextStage ---
    let next;
    if (isHandoverRequested(event)) next = "S9_HANDOVER";
    else if (isSignsOfLife(event)) next = "MONITOR_BREATHING";
    else {
      switch (currentStage) {
        case "S0_INIT": next = "S1_SCENE_SAFE"; break;
        case "S1_SCENE_SAFE": next = sceneSafe === true ? "S2_CHECK_RESPONSE" : "S1_SCENE_SAFE"; break;
        case "S2_CHECK_RESPONSE":
          next = responsive === true ? "MONITOR_RESPONSE"
            : responsive === false ? "S3_CHECK_BREATHING" : "S2_CHECK_RESPONSE";
          break;
        case "S3_CHECK_BREATHING":
          next = normalBreathing === true ? "MONITOR_BREATHING"
            : (normalBreathing === false || agonalBreathing === true) ? "S5_CALL_EMERGENCY"
            : "S3_CHECK_BREATHING";
          break;
        case "S4_SUSPECTED_ARREST": next = "S5_CALL_EMERGENCY"; break;
        case "S5_CALL_EMERGENCY": next = emergencyCallStarted ? "S6_CPR_READY" : "S5_CALL_EMERGENCY"; break;
        case "S6_CPR_READY":
          next = (cprStarted || Object.keys(event.cprQuality ?? {}).length > 0)
            ? "S7_CPR_LOOP" : "S6_CPR_READY";
          break;
        case "S7_CPR_LOOP": next = (aedAvailable || isFatigueHigh()) ? "S8_ASSISTANCE" : "S7_CPR_LOOP"; break;
        case "S8_ASSISTANCE":
          next = (event.intent === "continue_cpr" || Object.keys(event.cprQuality ?? {}).length > 0)
            ? "S7_CPR_LOOP" : "S8_ASSISTANCE";
          break;
        case "MONITOR_RESPONSE": case "MONITOR_BREATHING":
          next = isCprRestart(event) ? "S7_CPR_LOOP" : currentStage;
          break;
        case "S9_HANDOVER": next = "S9_HANDOVER"; break;
        default: next = "S1_SCENE_SAFE"; break;
      }
    }
    currentStage = next;
    trajectory.push(currentStage);
  }
  return trajectory;
}

// The same logical scenario in each implementation's own event shape.
//
// NOTE: timestamps must be relative to *now*, not hardcoded. A fixed past date
// plus a `ttl_ms` makes every event already-expired under
// `sessionReducer.isExpiredEvent` (which judges against the real wall clock), and
// the Node side then silently reports S0_INIT for the entire run -- masking the
// stage drift this script exists to detect. See test/long-session-ttl.test.js.
const T0 = Date.now();
const at = (i) => new Date(T0 + i * 1000).toISOString();

// Shared scenario: adult collapse -> unresponsive -> not breathing -> 120 -> CPR.
const SCENARIO = [
  { intent: null, type: "session_started", metadata: { adult_likely: true, recording: true } },
  { intent: "scene_safe", type: "user_utterance" },
  { intent: "patient_unresponsive", type: "user_utterance" },
  { intent: "no_normal_breathing", type: "user_utterance" },
  { intent: "emergency_called", type: "user_utterance" },
  { intent: "continue_cpr", type: "user_utterance" },
];

function toNodeEvents(scenario) {
  return scenario.map((step, index) => {
    const base = {
      schema_version: "perception_event.v0.1",
      event_id: `parity_evt_${index}`,
      session_id: "parity",
      timestamp: at(index),
      mode: "demo_assisted",
      ttl_ms: 30 * 60 * 1000,
      event_type: step.type,
      metadata: step.metadata ?? {},
    };
    if (!step.intent) return { ...base, source: "voice_server" };
    return {
      ...base,
      source: "stt",
      user_input: { stt_text: step.intent, intent: step.intent, confidence: 0.9, source: "stt" },
    };
  });
}

function toKotlinEvents(scenario) {
  return scenario.map((step) => ({
    transcript: step.intent ?? "",
    intent: step.intent,
    source: step.intent ? "stt" : "voice_server",
    type: step.type,
    patientState: {},
    cprQuality: {},
    rescuerState: {},
    deviceState: {},
    metadata: step.metadata ?? {},
    toolResult: {},
  }));
}

// Node trajectory: step the real pipeline one prefix at a time so we observe the
// stage after each event, matching how Kotlin reports `currentStage` per turn.
function nodeTrajectory(scenario) {
  const events = toNodeEvents(scenario);
  const trajectory = [];
  for (let n = 1; n <= events.length; n += 1) {
    const result = runAgentPipeline({
      events: events.slice(0, n),
      sessionId: "parity",
      mode: "demo_assisted",
      useGemma: false,
    });
    trajectory.push(result.state.current_stage);
  }
  return trajectory;
}

// ---------------------------------------------------------------------------
// Report
// ---------------------------------------------------------------------------
let fail = 0;

console.log("结构检查 (直接解析 LocalAgentTransport.kt):");
for (const check of structural) {
  if (!check.pass) fail += 1;
  console.log(`  ${check.pass ? "✅" : "❌"} ${check.name}`);
  if (!check.pass) console.log(`       ${check.detail()}`);
}

const nodeStages = nodeTrajectory(SCENARIO);
const kotlinStages = kotlinTrajectory(toKotlinEvents(SCENARIO));

console.log("\n阶段轨迹对比 (同一事件序列):");
console.log(`  ${"事件".padEnd(24)} ${"Node".padEnd(22)} Android(离线)`);
for (let i = 0; i < SCENARIO.length; i += 1) {
  const label = SCENARIO[i].intent ?? SCENARIO[i].type;
  const same = nodeStages[i] === kotlinStages[i];
  if (!same) fail += 1;
  console.log(
    `  ${same ? "✅" : "❌"} ${String(label).padEnd(22)} ${String(nodeStages[i]).padEnd(22)} ${kotlinStages[i]}`,
  );
}

// S4 must appear in the Node funnel; if Android never visits it, that is the drift.
const nodeVisitedS4 = nodeStages.includes("S4_SUSPECTED_ARREST");
const kotlinVisitedS4 = kotlinStages.includes("S4_SUSPECTED_ARREST");
console.log("\nS4_SUSPECTED_ARREST 是否经过:");
console.log(`  Node=${nodeVisitedS4}  Android=${kotlinVisitedS4}`);
if (nodeVisitedS4 !== kotlinVisitedS4) {
  fail += 1;
  console.log("  ❌ 两侧对 S4 的处理不一致");
}

console.log(`\n${fail === 0 ? "全部通过" : "失败 " + fail + " 条"}`);
process.exit(fail === 0 ? 0 : 1);
