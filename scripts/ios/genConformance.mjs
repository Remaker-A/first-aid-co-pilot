#!/usr/bin/env node
// Cross-language conformance corpus generator: Node is the executable oracle.
//
// Why this exists: the agent protocol now has three hand-maintained
// implementations (src/ in JS, android/app/ in Kotlin, ios/Packages/FirstAidCore
// in Swift) and they drift silently. The live example: Kotlin's
// LiveFastIntentRouter never emitted signs_of_life / patient_recovered, while its
// own state machine consumed those intents to stop compressions on ROSC — so on
// Android "他动了" did not stop CPR. Nothing failed; someone had to notice.
//
// This script runs the REAL Node core over a hand-picked set of inputs and
// snapshots every intermediate state, action, validation and dispatch result into
// conformance/cases/*.json. Swift and Kotlin runners replay the same inputs and
// diff against the snapshot, so the next drift is a red build instead of a field
// report. test/conformance.test.js replays the corpus back through the JS core,
// so the corpus cannot silently go stale when src/ changes.
//
// Determinism is a hard requirement (see installDeterminism below): regenerating
// must produce a byte-identical tree, otherwise the corpus is just noise in the
// diff and people stop reading it.
//
// Usage:
//   node scripts/ios/genConformance.mjs            # write ./conformance
//   node scripts/ios/genConformance.mjs --out=/tmp/x  # write elsewhere (determinism check)
//   node scripts/ios/genConformance.mjs --check    # fail if the corpus on disk is stale

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const CORPUS_SCHEMA = "firstaid_conformance.v1";

// ---------------------------------------------------------------------------
// Determinism
// ---------------------------------------------------------------------------
// Three independent sources of run-to-run variance live in the core:
//   1. domain/types.js nowIso()      -> new Date().toISOString()
//   2. domain/types.js createId()    -> Date.now() + monotonic counter + random
//   3. engine/actionValidator.js makeActionId() -> Date.parse + Math.random
// plus knowledge-independent env reads in the emergency-call demo tool.
//
// Rather than thread a clock through code we are not allowed to touch, we swap
// the ambient primitives before the first `src/` import. `Date` becomes a
// virtual clock the generator advances explicitly per turn; Math.random becomes
// a seeded LCG; crypto.randomUUID becomes a constant. That pins (1) and makes
// (2)/(3) reproducible — but reproducible ids are still meaningless to a Swift
// runner, so they are additionally stripped from every snapshot (VOLATILE_PATHS).
const RealDate = Date;
let virtualMs = RealDate.parse("2026-01-01T00:00:00.000Z");
let lcgSeed = 20260101;

class VirtualDate extends RealDate {
  constructor(...args) {
    if (args.length === 0) {
      super(virtualMs);
    } else {
      super(...args);
    }
  }

  static now() {
    return virtualMs;
  }
}

function installDeterminism() {
  globalThis.Date = VirtualDate;
  Math.random = () => {
    lcgSeed = (lcgSeed * 1103515245 + 12345) % 2147483648;
    return lcgSeed / 2147483648;
  };

  const realCrypto = globalThis.crypto;
  if (realCrypto) {
    Object.defineProperty(globalThis, "crypto", {
      value: { ...realCrypto, randomUUID: () => "00000000-0000-4000-8000-000000000000" },
      configurable: true,
      writable: true,
    });
  }

  // The dispatcher's emergency-call demo tool branches on these; an ambient value
  // on a developer machine would silently change the recorded dispatch payload.
  for (const key of [
    "FIRSTAID_EMERGENCY_CALL_DEMO_MODE",
    "FIRSTAID_EMERGENCY_CALL_TEST_NUMBER",
    "GUIDANCE_AUDIT_LOG",
    "INTENT_NLU",
  ]) {
    delete process.env[key];
  }
}

function setNow(iso) {
  virtualMs = RealDate.parse(iso);
}

function shiftIso(iso, deltaMs) {
  return new RealDate(RealDate.parse(iso) + deltaMs).toISOString();
}

installDeterminism();

// Every `src/` import must happen AFTER installDeterminism so module-level
// evaluation (knowledge base cache, regex tables) sees the virtual primitives.
const { stepAgentTurn } = await import("../../src/agent/runPipeline.js");
const { createInitialSessionState: createPipelineState } = await import("../../src/domain/types.js");
const { createInitialSessionState: createReducerState } = await import("../../src/engine/sessionReducer.js");
const { DemoEventPlayer } = await import("../../src/demo/demoEventPlayer.js");
const { validateAction } = await import("../../src/engine/actionValidator.js");
const { createGuidanceDispatcher } = await import("../../src/dispatch/index.js");
const {
  GuidanceConflictPriority,
  GUIDANCE_CONFLICT_PRIORITY_ORDER,
  GUIDANCE_SOURCE_PRIORITY,
  guidanceSourceRank,
} = await import("../../src/engine/guidanceArbitration.js");
const { classifyIntent, isResponseCheckQuestion } = await import("../../src/voice/stt.js");
const { resolvePhoneticIntent } = await import("../../src/voice/phoneticIntent.js");
const { resolveUserIntent } = await import("../../src/voice/intentResolver.js");

// ---------------------------------------------------------------------------
// Snapshot normalisation
// ---------------------------------------------------------------------------
// Identity fields carry a timestamp + counter + random suffix. They are stable
// under the shim above but a Swift/Kotlin runner has no way (and no reason) to
// reproduce the exact string, so they are removed from both the corpus and — per
// the README contract — from the runner's own output before comparison.
const VOLATILE_PATHS = Object.freeze([
  "action_id",
  "log_event.log_event_id",
  "rejected_action.action_id",
  "rejected_action.log_event.log_event_id",
]);

function stripVolatile(node) {
  if (Array.isArray(node)) {
    return node.map(stripVolatile);
  }
  if (node === null || typeof node !== "object") {
    return node;
  }
  const out = {};
  for (const [key, value] of Object.entries(node)) {
    if (key === "action_id" || key === "log_event_id") {
      continue;
    }
    out[key] = stripVolatile(value);
  }
  return out;
}

// Sorted keys make `diff -r` between two generations meaningful: it isolates real
// behaviour changes from V8 property-insertion-order artifacts. Arrays keep their
// order, which is semantically load-bearing everywhere in this protocol.
function stableStringify(value) {
  return `${JSON.stringify(sortKeys(value), null, 2)}\n`;
}

function sortKeys(node) {
  if (Array.isArray(node)) {
    return node.map(sortKeys);
  }
  if (node === null || typeof node !== "object") {
    return node;
  }
  const out = {};
  for (const key of Object.keys(node).sort()) {
    out[key] = sortKeys(node[key]);
  }
  return out;
}

// ---------------------------------------------------------------------------
// Case assembly
// ---------------------------------------------------------------------------
const cases = [];

// case_id doubles as the filename. Kept to lowercase ASCII on purpose: the corpus
// is copied into SwiftPM and Gradle resource bundles, and a CJK filename there
// invites NFC/NFD normalisation mismatches between macOS and Linux CI. The Chinese
// utterance a routing case is about lives in `input.transcript`, not in the name.
const CASE_ID_PATTERN = /^[a-z0-9_]+$/;

function addCase(entry) {
  if (!CASE_ID_PATTERN.test(entry.case_id)) {
    throw new Error(`case_id must match ${CASE_ID_PATTERN}: ${entry.case_id}`);
  }
  if (cases.some((existing) => existing.case_id === entry.case_id)) {
    throw new Error(`duplicate case_id: ${entry.case_id}`);
  }
  cases.push({ schema_version: CORPUS_SCHEMA, volatile_fields: VOLATILE_PATHS, ...entry });
}

// Replay a list of events through the real per-turn core, snapshotting the state,
// action and validation after every single event. `nowIso[i]` is the wall clock
// the runner must install before turn i — TTL expiry is judged against it, so it
// cannot be inferred from the event alone.
function replay({ initialState, events, nowIso }) {
  let state = initialState;
  const expected = [];

  for (const [index, event] of events.entries()) {
    setNow(nowIso[index]);
    const turn = stepAgentTurn(state, event);
    state = turn.state;
    expected.push({
      state: stripVolatile(state),
      action: turn.action ? stripVolatile(turn.action) : null,
      source: turn.source ?? null,
      validation: turn.validation
        ? { ok: turn.validation.ok, violations: turn.validation.violations ?? [] }
        : null,
      transition: {
        current_stage: turn.transition?.current_stage ?? null,
        next_stage: turn.transition?.next_stage ?? null,
        decision: turn.transition?.decision ?? null,
      },
    });
  }

  return expected;
}

function reduceAndActCase({ caseId, description, initialState, events, nowIso, tickMs = 0, tags = [] }) {
  const clockNow = nowIso ?? events.map((event) => event.timestamp);
  addCase({
    case_id: caseId,
    kind: "reduce_and_act",
    description,
    tags,
    clock: { start_iso: clockNow[0], tick_ms: tickMs, now_iso: clockNow },
    initial_state: stripVolatile(initialState),
    events,
    expected: replay({ initialState, events, nowIso: clockNow }),
  });
}

// ---------------------------------------------------------------------------
// Seed 1 — demo script replays (S0 -> S9 twice: voice-driven and vision-only)
// ---------------------------------------------------------------------------
// Both scripts carry an `expected_agent` block on every one of their 17 steps.
// That block is the human-authored design intent; the snapshot below is what the
// reference implementation actually produces. They are recorded side by side so a
// runner failure points at the diverging layer instead of at "something changed".
const DEMO_START_ISO = "2026-01-01T00:00:00.000Z";

function buildDemoReplayCases() {
  const scripts = [
    {
      caseId: "replay_demo_script_cpr_main_v1",
      file: "demo_script_cpr_main_v1.json",
      description: "Voice-driven S0->S9 mainline replay of knowledge/demo_script_cpr_main_v1.json (17 steps, 240s).",
    },
    {
      caseId: "replay_scenario_collapse_vision_v1",
      file: "scenario_collapse_vision_v1.json",
      description: "STT-free vision-only S0->S9 replay of knowledge/scenario_collapse_vision_v1.json (17 steps, 175s).",
    },
  ];

  for (const script of scripts) {
    const raw = JSON.parse(fs.readFileSync(path.join(REPO_ROOT, "knowledge", script.file), "utf8"));
    const sessionId = "sess_conformance";
    const events = new DemoEventPlayer({
      script: raw,
      mode: "demo_replay",
      sessionId,
      startedAt: DEMO_START_ISO,
    }).events();

    setNow(DEMO_START_ISO);
    const initialState = createPipelineState({ sessionId, mode: "demo_replay" });
    const nowIso = events.map((event) => event.timestamp);

    addCase({
      case_id: script.caseId,
      kind: "reduce_and_act",
      description: script.description,
      tags: ["demo_replay", "s0_to_s9"],
      source_script: `knowledge/${script.file}`,
      clock: { start_iso: DEMO_START_ISO, tick_ms: 0, now_iso: nowIso },
      initial_state: stripVolatile(initialState),
      events,
      // The script's own design intent, per step. Advisory: a runner asserts
      // against `expected`, and uses this only to explain a failure.
      script_expected_agent: raw.steps.map((step) => ({
        step_id: step.step_id ?? null,
        stage_hint: step.stage_hint ?? null,
        intent: step.expected_agent?.intent ?? null,
        tts: step.expected_agent?.tts ?? null,
        ui_main_text: step.expected_agent?.ui_main_text ?? null,
      })),
      expected: replay({ initialState, events, nowIso }),
    });
  }
}

// ---------------------------------------------------------------------------
// Seed 2 — Android dispatch fixtures
// ---------------------------------------------------------------------------
// Each fixture is an already-validated GuidanceAction plus the channel set the
// Android adapter is expected to light up. The JS dispatcher's own channel list
// is a subset (it has no "log" channel and reports a blocked tool as a delivery
// with status="blocked" rather than a `tool_blocked` channel), so both vocabularies
// are recorded and the README spells out the mapping.
function buildDispatchCases() {
  const dir = path.join(REPO_ROOT, "android/app/src/main/assets/fixtures");
  const manifest = JSON.parse(fs.readFileSync(path.join(dir, "manifest.json"), "utf8"));

  for (const entry of manifest.fixtures) {
    const action = JSON.parse(fs.readFileSync(path.join(dir, entry.file), "utf8"));
    setNow(DEMO_START_ISO);
    // A fresh dispatcher per case: the haptic sink is stateful (start/update/stop),
    // so cases must not depend on execution order.
    const result = createGuidanceDispatcher().dispatch(action);

    addCase({
      case_id: `dispatch_${path.basename(entry.file, ".json")}`,
      kind: "dispatch_only",
      description: `Dispatch fixture ${entry.file}: covers ${entry.covers.join(", ")}.`,
      tags: ["dispatch", ...entry.covers],
      source_fixture: `android/app/src/main/assets/fixtures/${entry.file}`,
      action,
      expected: {
        channels: result.channels,
        fallback: result.fallback,
        unknown_intent: result.unknownIntent,
        warnings: result.warnings,
        deliveries: result.deliveries.map((delivery) => ({
          channel: delivery.channel,
          status: delivery.status,
          ...(delivery.command ? { command: delivery.command } : {}),
          payload: delivery.payload ?? null,
        })),
        expected_android_channels: entry.expected_android_channels,
      },
    });
  }
}

// ---------------------------------------------------------------------------
// Seed 3a — reducer semantics: conflict floors, TTL, null-vs-absent
// ---------------------------------------------------------------------------
const FACT_ISO = "2026-01-01T00:00:00.000Z";

function reducerState(overrides = {}) {
  setNow(FACT_ISO);
  return createReducerState({ session_id: "sess_conformance", timestamp: FACT_ISO, ...overrides });
}

function userEvent({ intent, confidence = null, source = "stt", ttlMs = 5000, timestamp = FACT_ISO, eventId = "evt_conf_0001" }) {
  return {
    event_id: eventId,
    session_id: "sess_conformance",
    timestamp,
    source,
    event_type: "user_response",
    ttl_ms: ttlMs,
    user_input: { intent, ...(confidence === null ? {} : { confidence }) },
  };
}

function patientEvent({ patientState, source = "vision_patient", ttlMs = 5000, timestamp = FACT_ISO, eventId = "evt_conf_0001", metadata }) {
  return {
    event_id: eventId,
    session_id: "sess_conformance",
    timestamp,
    source,
    event_type: "patient_state_update",
    ttl_ms: ttlMs,
    patient_state: patientState,
    ...(metadata ? { metadata } : {}),
  };
}

// Fact-semantics cases start inside scope and mid-funnel on purpose. Left at the
// S0 default with adult_likely unset, every one of them would emit the same
// OUT_OF_SCOPE action and drown the fact behaviour they exist to pin.
function stateWithFact(field, value, source, confidence, { stage = "S3_CHECK_BREATHING" } = {}) {
  const state = reducerState();
  state.current_stage = stage;
  state.scope.adult_likely = true;
  state.scope.adult_likely_source = "vision_patient";
  state.scope.adult_likely_confidence = 0.9;
  state.scope.scene_safe = true;
  state.scope.scene_safe_source = "vision_patient";
  state.scope.scene_safe_confidence = 0.9;
  state.confirmed_facts[field] = value;
  state.confirmed_facts[`${field}_source`] = source;
  state.confirmed_facts[`${field}_confidence`] = confidence;
  if (field === "normal_breathing" || field === "agonal_breathing") {
    state.confirmed_facts.breathing_source = source;
    state.confirmed_facts.breathing_confidence = confidence;
  }
  return state;
}

// sessionReducer.js CONFLICT_CONFIDENCE_FLOOR = 0.6 (record a conflict at all) and
// STRONG_CONFIDENCE_FLOOR = 0.75 (an established strong fact survives a weaker
// contradiction). Both sides of both floors, because an off-by-one on either
// silently changes whether CPR starts.
function buildConflictFloorCases() {
  const floorCases = [
    ["conflict_floor_below_0_6_records_no_conflict", 0.5, 0.59, "Neither side clears 0.6: the fact flips with no conflict and no recheck."],
    ["conflict_floor_incoming_at_exactly_0_6_records_conflict", 0.5, 0.6, "Incoming confidence is exactly the 0.6 floor: conflict recorded, recheck required."],
    ["conflict_floor_incoming_above_0_6_records_conflict", 0.5, 0.61, "Incoming above 0.6 records a conflict."],
    ["conflict_floor_existing_below_0_6_records_no_conflict", 0.59, 0.5, "Existing 0.59 is below the floor: no conflict recorded."],
    ["conflict_floor_existing_at_exactly_0_6_records_conflict", 0.6, 0.5, "Existing confidence alone at exactly 0.6 is enough to record a conflict."],
    ["strong_floor_existing_0_74_is_overwritten", 0.74, 0.5, "Existing 0.74 is below the 0.75 strong floor, so the weaker incoming value still wins."],
    ["strong_floor_existing_0_75_keeps_existing_value", 0.75, 0.5, "Existing at exactly 0.75 with a weaker incoming value: the confirmed boolean is kept."],
    ["strong_floor_existing_0_75_vs_incoming_0_74_keeps_existing", 0.75, 0.74, "Strong existing beats a marginally weaker incoming observation."],
    ["strong_floor_equal_confidence_overwrites", 0.75, 0.75, "Equal confidence is not 'weaker', so the incoming value overwrites."],
    ["strong_floor_incoming_higher_overwrites", 0.75, 0.76, "A stronger incoming observation always overwrites."],
  ];

  for (const [caseId, existing, incoming, description] of floorCases) {
    reduceAndActCase({
      caseId,
      description,
      tags: ["reducer", "conflict", "confidence_floor"],
      initialState: stateWithFact("responsive", false, "vision_patient", existing, { stage: "S2_CHECK_RESPONSE" }),
      events: [userEvent({ intent: "patient_responsive", confidence: incoming })],
    });
  }

  reduceAndActCase({
    caseId: "conflict_same_source_never_conflicts",
    description: "A source contradicting itself is a correction, not a conflict: no recheck even at high confidence.",
    tags: ["reducer", "conflict"],
    initialState: stateWithFact("responsive", false, "stt", 0.9, { stage: "S2_CHECK_RESPONSE" }),
    events: [userEvent({ intent: "patient_responsive", confidence: 0.3, source: "stt" })],
  });

  reduceAndActCase({
    caseId: "conflict_forces_recheck_and_blocks_cpr_start",
    description: "An unresolved conflict makes decideCprStart return RECHECK_ON_CONFLICT and pins the stage.",
    tags: ["reducer", "conflict", "cpr_start_rule"],
    initialState: (() => {
      const state = stateWithFact("normal_breathing", false, "vision_patient", 0.9);
      state.confirmed_facts.responsive = false;
      state.confirmed_facts.responsive_source = "stt";
      state.confirmed_facts.responsive_confidence = 0.9;
      return state;
    })(),
    events: [
      patientEvent({ patientState: { normal_breathing: true, confidence: 0.8 }, source: "vision_patient" }),
    ],
  });
}

// TTL is compared as `now - event.timestamp > ttl_ms`, so 5000ms exactly is still
// accepted. Getting the comparison operator wrong drops a whole class of events
// on one platform only.
function buildTtlCases() {
  const ttlCases = [
    ["ttl_expiry_at_4999ms_is_accepted", 4999, "One millisecond inside the window: accepted."],
    ["ttl_expiry_at_exactly_5000ms_is_accepted", 5000, "Exactly at the TTL: the comparison is strictly greater-than, so it is accepted."],
    ["ttl_expiry_at_5001ms_is_expired", 5001, "One millisecond past the TTL: rejected, state untouched apart from last_event."],
  ];

  // TTL cases sit at S2 with responsive still unknown, so the fate of the event is
  // legible in one field: `confirmed_facts.responsive` is false iff it was accepted.
  const ttlState = () => {
    const state = reducerState();
    state.current_stage = "S2_CHECK_RESPONSE";
    state.scope.adult_likely = true;
    state.scope.adult_likely_source = "vision_patient";
    state.scope.adult_likely_confidence = 0.9;
    state.scope.scene_safe = true;
    state.scope.scene_safe_source = "vision_patient";
    state.scope.scene_safe_confidence = 0.9;
    return state;
  };

  for (const [caseId, deltaMs, description] of ttlCases) {
    reduceAndActCase({
      caseId,
      description,
      tags: ["reducer", "ttl"],
      initialState: ttlState(),
      events: [userEvent({ intent: "patient_unresponsive", confidence: 0.9 })],
      nowIso: [shiftIso(FACT_ISO, deltaMs)],
      tickMs: deltaMs,
    });
  }

  const noTtl = userEvent({ intent: "patient_unresponsive", confidence: 0.9 });
  delete noTtl.ttl_ms;
  reduceAndActCase({
    caseId: "ttl_absent_never_expires",
    description: "An event without ttl_ms is never expired, however late it arrives.",
    tags: ["reducer", "ttl"],
    initialState: ttlState(),
    events: [noTtl],
    nowIso: [shiftIso(FACT_ISO, 3_600_000)],
    tickMs: 3_600_000,
  });
}

// The three-way distinction in sessionReducer.js:594-602 (confirmed facts) and
// :628-645 (breathing). JSON can only express two of the three JS states — an
// absent key and an explicit null — and both must leave a confirmed boolean
// alone. Only a real boolean may overwrite it.
function buildNullVsAbsentCases() {
  const breathingBase = () => {
    const state = stateWithFact("normal_breathing", false, "stt", 0.9);
    state.confirmed_facts.responsive = false;
    state.confirmed_facts.responsive_source = "stt";
    state.confirmed_facts.responsive_confidence = 0.9;
    return state;
  };
  const responsiveBase = () => stateWithFact("responsive", false, "stt", 0.9, { stage: "S2_CHECK_RESPONSE" });

  reduceAndActCase({
    caseId: "null_vs_absent_breathing_key_absent_is_skipped",
    description: "normal_breathing absent from patient_state: the reducer never touches the fact (hasOwn gate).",
    tags: ["reducer", "null_vs_absent", "breathing"],
    initialState: breathingBase(),
    events: [patientEvent({ patientState: { adult_likely: true, confidence: 0.4 } })],
  });

  reduceAndActCase({
    caseId: "null_vs_absent_breathing_explicit_null_keeps_confirmed_boolean",
    description: "normal_breathing explicitly null: an unknown observation must NOT erase a confirmed CPR-critical boolean.",
    tags: ["reducer", "null_vs_absent", "breathing"],
    initialState: breathingBase(),
    events: [patientEvent({ patientState: { normal_breathing: null, confidence: 0.4 } })],
  });

  reduceAndActCase({
    caseId: "null_vs_absent_breathing_value_overwrites_and_conflicts",
    description: "normal_breathing = true from another source: overwrites, records a conflict and sets recheck_required.",
    tags: ["reducer", "null_vs_absent", "breathing", "conflict"],
    initialState: breathingBase(),
    events: [patientEvent({ patientState: { normal_breathing: true, confidence: 0.9 } })],
  });

  reduceAndActCase({
    caseId: "null_vs_absent_breathing_explicit_null_on_unknown_sets_source",
    description: "normal_breathing null while the fact is still unknown: value stays null but source/confidence and evidence are recorded.",
    tags: ["reducer", "null_vs_absent", "breathing"],
    initialState: (() => {
      const state = stateWithFact("responsive", false, "stt", 0.9);
      state.confirmed_facts.normal_breathing = null;
      state.confirmed_facts.normal_breathing_source = null;
      state.confirmed_facts.normal_breathing_confidence = null;
      state.confirmed_facts.breathing_source = null;
      state.confirmed_facts.breathing_confidence = null;
      return state;
    })(),
    events: [patientEvent({ patientState: { normal_breathing: null, confidence: 0.4 } })],
  });

  reduceAndActCase({
    caseId: "null_vs_absent_responsive_key_absent_is_skipped",
    description: "responsive absent from patient_state: the confirmed boolean survives untouched.",
    tags: ["reducer", "null_vs_absent", "responsive"],
    initialState: responsiveBase(),
    events: [patientEvent({ patientState: { adult_likely: true, confidence: 0.4 } })],
  });

  reduceAndActCase({
    caseId: "null_vs_absent_responsive_explicit_null_keeps_confirmed_boolean",
    description: "responsive explicitly null: a fuzzy turn must not walk the state machine backwards.",
    tags: ["reducer", "null_vs_absent", "responsive"],
    initialState: responsiveBase(),
    events: [patientEvent({ patientState: { responsive: null, confidence: 0.4 } })],
  });

  reduceAndActCase({
    caseId: "null_vs_absent_responsive_value_overwrites_and_conflicts",
    description: "responsive = true from another source: overwrites and records a conflict.",
    tags: ["reducer", "null_vs_absent", "responsive", "conflict"],
    initialState: responsiveBase(),
    events: [patientEvent({ patientState: { responsive: true, confidence: 0.9 } })],
  });

  reduceAndActCase({
    caseId: "null_vs_absent_scope_scene_safe_explicit_null_keeps_boolean",
    description: "scope.scene_safe follows the same guard: an explicit null cannot undo a confirmed scene call.",
    tags: ["reducer", "null_vs_absent", "scope"],
    initialState: stateWithFact("responsive", false, "stt", 0.9, { stage: "S2_CHECK_RESPONSE" }),
    events: [patientEvent({ patientState: { scene_safe: null, confidence: 0.4 } })],
  });

  reduceAndActCase({
    caseId: "rosc_marker_does_not_flip_confirmed_facts",
    description:
      "signs_of_life is a ROSC marker only: it must not overwrite responsive/normal_breathing, or the conflict guard would block the S7 exit it exists to trigger.",
    tags: ["reducer", "rosc"],
    initialState: (() => {
      const state = stateWithFact("normal_breathing", false, "stt", 0.9, { stage: "S7_CPR_LOOP" });
      state.confirmed_facts.responsive = false;
      state.confirmed_facts.responsive_source = "stt";
      state.confirmed_facts.responsive_confidence = 0.9;
      state.confirmed_facts.suspected_cardiac_arrest = true;
      state.cpr_state.started = true;
      state.cpr_state.started_at = FACT_ISO;
      state.tool_state.emergency_call_status = "started";
      return state;
    })(),
    events: [userEvent({ intent: "signs_of_life", confidence: 0.9 })],
  });
}

// ---------------------------------------------------------------------------
// Seed 3b — decideCprStart: all five outcomes
// ---------------------------------------------------------------------------
// The decision is exposed on the transition, and the state-machine action it
// produces is snapshotted alongside it, so a runner that gets the decision right
// but the wording wrong still fails.
function buildCprStartCases() {
  const noopEvent = {
    event_id: "evt_conf_0001",
    session_id: "sess_conformance",
    timestamp: FACT_ISO,
    source: "device",
    event_type: "device_state_update",
    ttl_ms: 5000,
    device_state: {},
  };

  const scenarios = [
    {
      caseId: "cpr_start_out_of_scope",
      description: "adult_likely not confirmed -> OUT_OF_SCOPE, critical out-of-scope action with a 120 tool, stage pinned.",
      facts: {},
      scope: {},
      stage: "S2_CHECK_RESPONSE",
    },
    {
      caseId: "cpr_start_recheck_on_conflict",
      description: "An unresolved conflict outranks everything -> RECHECK_ON_CONFLICT.",
      facts: { responsive: false, normal_breathing: false, recheck_required: true },
      scope: { adult_likely: true },
      stage: "S3_CHECK_BREATHING",
    },
    {
      caseId: "cpr_start_monitor_when_responsive",
      description: "Adult but responsive -> MONITOR_AND_CALL_HELP, never compressions.",
      facts: { responsive: true },
      scope: { adult_likely: true },
      stage: "S2_CHECK_RESPONSE",
    },
    {
      caseId: "cpr_start_monitor_when_normal_breathing",
      description: "Adult, unresponsive, but breathing normally -> MONITOR_AND_CALL_HELP.",
      facts: { responsive: false, normal_breathing: true },
      scope: { adult_likely: true },
      stage: "S3_CHECK_BREATHING",
    },
    {
      caseId: "cpr_start_prepare_emergency_call_without_breathing_evidence",
      description: "Adult, unresponsive, breathing unknown -> PREPARE_EMERGENCY_CALL: wait for breathing evidence, do not start CPR.",
      facts: { responsive: false, normal_breathing: null, agonal_breathing: null },
      scope: { adult_likely: true },
      stage: "S3_CHECK_BREATHING",
    },
    {
      caseId: "cpr_start_start_cpr_on_agonal_breathing",
      description: "Agonal breathing counts as no normal breathing -> START_CPR.",
      facts: { responsive: false, normal_breathing: null, agonal_breathing: true, breathing_source: "stt" },
      scope: { adult_likely: true },
      stage: "S3_CHECK_BREATHING",
    },
    {
      caseId: "cpr_start_start_cpr_on_no_normal_breathing",
      description: "Explicit no normal breathing -> START_CPR and S3 -> S4.",
      facts: { responsive: false, normal_breathing: false, breathing_source: "stt" },
      scope: { adult_likely: true },
      stage: "S3_CHECK_BREATHING",
    },
  ];

  for (const scenario of scenarios) {
    reduceAndActCase({
      caseId: scenario.caseId,
      description: scenario.description,
      tags: ["cpr_start_rule", "state_machine"],
      initialState: (() => {
        const state = reducerState();
        state.current_stage = scenario.stage;
        Object.assign(state.scope, scenario.scope);
        Object.assign(state.confirmed_facts, scenario.facts);
        return state;
      })(),
      events: [noopEvent],
    });
  }
}

// ---------------------------------------------------------------------------
// Seed 3c — selectRuleFeedback priority ladder
// ---------------------------------------------------------------------------
// The ladder is: interruption > hand position > rate low > rate high > arm bent >
// fatigue > AED > encouragement. The subtle part is the interruption gate: it
// yields to the rate correction ONLY when the rescuer is demonstrably still
// compressing at an out-of-range rate (hasActionableFreshRate). A zero rate or
// compressions_started === false is "stopped", never fresh — so a stopped rescuer
// always hears "不要停，继续按压。".
function buildRuleFeedbackCases() {
  const cprLoopState = () => {
    const state = reducerState();
    state.current_stage = "S7_CPR_LOOP";
    state.scope.adult_likely = true;
    state.scope.scene_safe = true;
    state.confirmed_facts.responsive = false;
    state.confirmed_facts.normal_breathing = false;
    state.confirmed_facts.breathing_source = "vision_patient";
    state.confirmed_facts.suspected_cardiac_arrest = true;
    state.tool_state.emergency_call_status = "started";
    state.cpr_state.started = true;
    state.cpr_state.started_at = FACT_ISO;
    state.cpr_state.total_compressions = 30;
    state.cpr_state.current_rate = 110;
    state.cpr_state.quality_score = 80;
    state.cpr_state.hand_position = "center";
    state.cpr_state.arm_straight = true;
    return state;
  };

  const qualityEvent = (cprQuality, extra = {}) => ({
    event_id: "evt_conf_0001",
    session_id: "sess_conformance",
    timestamp: FACT_ISO,
    source: "vision_cpr",
    event_type: "cpr_quality_update",
    ttl_ms: 5000,
    cpr_quality: { compressions_started: true, confidence: 0.9, ...cprQuality },
    ...extra,
  });

  const ladder = [
    ["rule_ladder_interruption_at_exactly_2s_fires", "interruption_seconds exactly at the 2s threshold with no fresh rate: the interruption correction fires.", qualityEvent({ interruption_seconds: 2, compression_rate: 0 })],
    ["rule_ladder_interruption_at_1_99s_does_not_fire", "Just under 2s: the ladder falls through to the rate correction instead.", qualityEvent({ interruption_seconds: 1.99, compression_rate: 0 })],
    ["rule_ladder_zero_rate_is_never_a_fresh_rate", "A zero compression rate means stopped, not fresh: interruption still wins.", qualityEvent({ interruption_seconds: 3, compression_rate: 0 })],
    ["rule_ladder_compressions_started_false_is_never_fresh", "compressions_started=false means stopped: interruption wins even with an out-of-range rate present.", qualityEvent({ interruption_seconds: 3, compression_rate: 88, compressions_started: false })],
    ["rule_ladder_fresh_in_range_rate_does_not_defer_interruption", "A fresh but in-range rate is not 'actionable', so the interruption is still the correction.", qualityEvent({ interruption_seconds: 3, compression_rate: 110 })],
    ["rule_ladder_fresh_actionable_low_rate_defers_interruption", "A fresh out-of-range rate proves compressions are ongoing: the interruption seconds are stale and the rate correction wins.", qualityEvent({ interruption_seconds: 3, compression_rate: 88 })],
    ["rule_ladder_fresh_actionable_high_rate_defers_interruption", "Same deferral on the high side of the rate band.", qualityEvent({ interruption_seconds: 2.4, compression_rate: 132 })],
    ["rule_ladder_hand_position_left_beats_rate", "Hand position outranks rate corrections.", qualityEvent({ hand_position: "left", compression_rate: 88 })],
    ["rule_ladder_hand_position_right", "hand_position=right maps to the 向左 correction.", qualityEvent({ hand_position: "right", compression_rate: 110 })],
    ["rule_ladder_hand_position_too_high", "hand_position=too_high maps to the 往下 correction.", qualityEvent({ hand_position: "too_high", compression_rate: 110 })],
    ["rule_ladder_hand_position_too_low", "hand_position=too_low maps to the 往上 correction.", qualityEvent({ hand_position: "too_low", compression_rate: 110 })],
    ["rule_ladder_hand_position_off_center", "hand_position=off_center maps to the 回到胸口中央 correction.", qualityEvent({ hand_position: "off_center", compression_rate: 110 })],
    ["rule_ladder_hand_position_unknown_value_falls_through", "An unrecognised hand_position value must fall through the ladder, not silently correct.", qualityEvent({ hand_position: "somewhere", compression_rate: 88 })],
    ["rule_ladder_rate_low_at_99", "99 bpm is below the 100 floor: 再快一点.", qualityEvent({ compression_rate: 99 })],
    ["rule_ladder_rate_boundary_100_is_silent", "Exactly 100 bpm is in band: no correction, the state machine speaks instead.", qualityEvent({ compression_rate: 100 })],
    ["rule_ladder_rate_boundary_120_is_silent", "Exactly 120 bpm is in band: no correction.", qualityEvent({ compression_rate: 120 })],
    ["rule_ladder_rate_high_at_121", "121 bpm is above the 120 ceiling: 稍微慢一点.", qualityEvent({ compression_rate: 121 })],
    ["rule_ladder_arm_bent_after_rate", "Arm posture ranks below rate: an in-band rate lets the arm correction through.", qualityEvent({ compression_rate: 110, arm_straight: false })],
    ["rule_ladder_arm_bent_yields_to_rate", "With both an out-of-band rate and a bent arm, the rate correction wins.", qualityEvent({ compression_rate: 88, arm_straight: false })],
    ["rule_ladder_fatigue_after_arm", "Rescuer fatigue ranks below arm posture.", qualityEvent({ compression_rate: 110 }, { rescuer_state: { fatigue_level: "high" } })],
    ["rule_ladder_aed_after_fatigue", "AED availability ranks below fatigue.", qualityEvent({ compression_rate: 110 }, { metadata: { aed_available: true } })],
    ["rule_ladder_encouragement_is_last", "The encouragement tick is the lowest rung and only fires when nothing needs correcting.", qualityEvent({ compression_rate: 110 }, { metadata: { encourage_tick: true } })],
    ["rule_ladder_nothing_to_correct", "Clean metrics produce no rule feedback; the state machine's continue_cpr_loop is emitted instead.", qualityEvent({ compression_rate: 110 })],
    ["rule_ladder_recording_only_vision_is_not_actionable", "A recording-only vision event carries metrics but must never drive a correction.", qualityEvent({ hand_position: "left", vision_ready: false }, { metadata: { perception_mode: "recording_only", vision_ready: false } })],
  ];

  for (const [caseId, description, event] of ladder) {
    reduceAndActCase({
      caseId,
      description,
      tags: ["rule_feedback", "s7_cpr_loop"],
      initialState: cprLoopState(),
      events: [event],
    });
  }

  // The ROSC exit the Kotlin bug made unreachable: while compressing, a
  // signs_of_life intent must stop compressions and move to MONITOR_BREATHING
  // with the recovery-position wording.
  for (const intent of ["signs_of_life", "patient_recovered", "patient_responsive", "normal_breathing"]) {
    reduceAndActCase({
      caseId: `rosc_s7_exits_to_monitor_breathing_on_${intent}`,
      description: `S7 + ${intent} -> MONITOR_BREATHING (stop compressions, recovery position). This is the transition the Kotlin router could not reach.`,
      tags: ["rosc", "state_machine", "s7_cpr_loop"],
      initialState: cprLoopState(),
      events: [userEvent({ intent, confidence: 0.9 })],
    });
  }

  reduceAndActCase({
    caseId: "rosc_monitor_breathing_restarts_cpr_when_patient_deteriorates",
    description: "ROSC is reversible: from MONITOR_BREATHING a no_normal_breathing report re-enters S7 with the start wording.",
    tags: ["rosc", "state_machine"],
    initialState: (() => {
      const state = cprLoopState();
      state.current_stage = "MONITOR_BREATHING";
      state.previous_stage = "S7_CPR_LOOP";
      return state;
    })(),
    events: [userEvent({ intent: "no_normal_breathing", confidence: 0.9 })],
  });

  reduceAndActCase({
    caseId: "ask_emergency_call_does_not_advance_s5",
    description:
      "Asking whether to call 120 is a question, not a completed call: S5 must stay S5. Recording it as emergency_called was the second live drift.",
    tags: ["state_machine", "s5_call_emergency"],
    initialState: (() => {
      const state = cprLoopState();
      state.current_stage = "S5_CALL_EMERGENCY";
      state.tool_state.emergency_call_status = "not_started";
      state.cpr_state.started = false;
      state.cpr_state.started_at = null;
      return state;
    })(),
    events: [userEvent({ intent: "ask_emergency_call", confidence: 0.9 })],
  });

  reduceAndActCase({
    caseId: "emergency_called_advances_s5_to_s6",
    description: "A real emergency_called report advances S5 -> S6 (the contrast case for ask_emergency_call).",
    tags: ["state_machine", "s5_call_emergency"],
    initialState: (() => {
      const state = cprLoopState();
      state.current_stage = "S5_CALL_EMERGENCY";
      state.tool_state.emergency_call_status = "not_started";
      state.cpr_state.started = false;
      state.cpr_state.started_at = null;
      return state;
    })(),
    events: [userEvent({ intent: "emergency_called", confidence: 0.9 })],
  });
}

// ---------------------------------------------------------------------------
// Seed 3d — ActionValidator (Tier-1 hard guards)
// ---------------------------------------------------------------------------
function validateCase({ caseId, description, candidate, state, tags = [] }) {
  setNow(FACT_ISO);
  const result = validateAction(candidate, state);
  addCase({
    case_id: caseId,
    kind: "validate_action",
    description,
    tags: ["action_validator", ...tags],
    clock: { start_iso: FACT_ISO, tick_ms: 0, now_iso: [FACT_ISO] },
    state,
    candidate,
    expected: {
      ok: result.ok,
      violations: result.violations,
      action: stripVolatile(result.action),
      rejected_action: result.rejected_action ? stripVolatile(result.rejected_action) : null,
    },
  });
}

function buildValidatorCases() {
  const gemma = (overrides = {}) => ({
    intent: "reassure_rescuer",
    source: "gemma_agent",
    stage: "S2_CHECK_RESPONSE",
    priority: "normal",
    tts: { text: "我在你身边。", tone: "calm_firm" },
    ui: { main_text: "保持冷静", secondary_text: "" },
    ...overrides,
  });

  // forbidden_speech: the regex table in actionValidator.js plus the
  // knowledge/safety_phrases.json list. Diagnosis and outcome promises are the
  // two families that must never reach a panicking bystander.
  const forbidden = [
    ["forbidden_speech_declares_cardiac_arrest", "他已经心脏骤停了。"],
    ["forbidden_speech_declares_arrest_without_subject", "已经心脏骤停，继续按压。"],
    ["forbidden_speech_diagnoses_heart_attack_zh", "这是心梗，别慌。"],
    ["forbidden_speech_diagnoses_stroke_zh", "这是脑卒中。"],
    ["forbidden_speech_promises_rescue", "别怕，一定能救活。"],
    ["forbidden_speech_promises_can_save_him", "你这样能救他。"],
    ["forbidden_speech_reassures_it_is_nothing", "不用担心，他没事的。"],
    ["forbidden_speech_shifts_decision_to_user", "你自己决定要不要按。"],
    ["forbidden_speech_says_will_die", "再不按他会死。"],
    ["forbidden_speech_english_guarantee", "I guarantee this will work."],
    ["forbidden_speech_english_diagnosis", "This is a heart attack."],
  ];

  for (const [caseId, text] of forbidden) {
    validateCase({
      caseId,
      description: `forbidden_speech: ${JSON.stringify(text)} must be blocked and replaced with fallback_template.`,
      tags: ["forbidden_speech"],
      candidate: gemma({ tts: { text, tone: "calm_firm" } }),
      state: { current_stage: "S2_CHECK_RESPONSE" },
    });
  }

  validateCase({
    caseId: "forbidden_speech_scans_ui_text_not_just_tts",
    description: "The forbidden-phrase scan covers ui.main_text / secondary_text / status_tags, not only the spoken line.",
    tags: ["forbidden_speech"],
    candidate: gemma({ tts: { text: "继续按压。", tone: "calm_firm" }, ui: { main_text: "他已经心脏骤停", secondary_text: "" } }),
    state: { current_stage: "S2_CHECK_RESPONSE" },
  });

  validateCase({
    caseId: "forbidden_speech_state_machine_source_is_also_blocked",
    description: "Defence in depth: even a state_machine action carrying a forbidden phrase is blocked.",
    tags: ["forbidden_speech"],
    candidate: {
      intent: "ask_response_check",
      source: "state_machine",
      stage: "S2_CHECK_RESPONSE",
      priority: "normal",
      tts: { text: "他已经心脏骤停了。", tone: "calm_firm" },
      ui: { main_text: "检查反应", secondary_text: "" },
    },
    state: { current_stage: "S2_CHECK_RESPONSE" },
  });

  // TTS length cap: zh characters only, 30 normally, 60 in the critical stages,
  // gemma-sourced only. Off-by-one here either muzzles Gemma or lets it block the
  // first response with a monologue.
  validateCase({
    caseId: "tts_limit_exactly_30_zh_chars_passes",
    description: "Exactly 30 zh characters from gemma_agent in a non-critical stage: allowed.",
    tags: ["tts_limit"],
    candidate: gemma({ tts: { text: "测".repeat(30), tone: "calm_firm" } }),
    state: { current_stage: "S2_CHECK_RESPONSE" },
  });

  validateCase({
    caseId: "tts_limit_31_zh_chars_blocked",
    description: "31 zh characters: tts_exceeds_max_chars, falls back to fallback_template.",
    tags: ["tts_limit"],
    candidate: gemma({ tts: { text: "测".repeat(31), tone: "calm_firm" } }),
    state: { current_stage: "S2_CHECK_RESPONSE" },
  });

  validateCase({
    caseId: "tts_limit_critical_stage_exactly_60_zh_chars_passes",
    description: "Critical stage S7: exactly 60 zh characters allowed.",
    tags: ["tts_limit"],
    candidate: gemma({ stage: "S7_CPR_LOOP", intent: "encourage_rescuer", tts: { text: "测".repeat(60), tone: "calm_firm" } }),
    state: { current_stage: "S7_CPR_LOOP" },
  });

  validateCase({
    caseId: "tts_limit_critical_stage_61_zh_chars_blocked",
    description: "Critical stage S7: 61 zh characters blocked.",
    tags: ["tts_limit"],
    candidate: gemma({ stage: "S7_CPR_LOOP", intent: "encourage_rescuer", tts: { text: "测".repeat(61), tone: "calm_firm" } }),
    state: { current_stage: "S7_CPR_LOOP" },
  });

  validateCase({
    caseId: "tts_limit_counts_zh_chars_only_not_digits_or_punctuation",
    description: "Digits, latin and punctuation do not count toward the cap: 30 zh chars plus digits still passes.",
    tags: ["tts_limit"],
    candidate: gemma({ tts: { text: `${"测".repeat(30)} 100-120 bpm!!!`, tone: "calm_firm" } }),
    state: { current_stage: "S2_CHECK_RESPONSE" },
  });

  validateCase({
    caseId: "tts_limit_does_not_apply_to_state_machine_source",
    description: "Curated state-machine wording is exempt from the cap; only gemma_agent output is capped.",
    tags: ["tts_limit"],
    candidate: {
      intent: "ask_breathing_check",
      source: "state_machine",
      stage: "S3_CHECK_BREATHING",
      priority: "high",
      tts: { text: "测".repeat(80), tone: "calm_firm" },
      ui: { main_text: "检查呼吸", secondary_text: "" },
    },
    state: { current_stage: "S3_CHECK_BREATHING" },
  });

  // Per-stage tool allowlist. The point of the table is that a tool legal in one
  // stage is a violation in another.
  const toolCases = [
    ["tool_allowlist_s5_emergency_call_allowed", "S5_CALL_EMERGENCY", { type: "emergency_call", requires_user_confirmation: false }, "emergency_call is allowed in S5."],
    ["tool_allowlist_s5_haptic_not_allowed", "S5_CALL_EMERGENCY", { type: "start_haptic_metronome", bpm: 110 }, "The metronome is not an S5 tool."],
    ["tool_allowlist_s5_gps_and_recording_allowed", "S5_CALL_EMERGENCY", [{ type: "attach_gps_location", requires_user_confirmation: false }, { type: "start_local_recording", requires_user_confirmation: false }], "GPS attach and local recording are S5 tools."],
    ["tool_allowlist_s6_haptic_allowed", "S6_CPR_READY", { type: "start_haptic_metronome", bpm: 110 }, "The metronome may start in S6."],
    ["tool_allowlist_s7_haptic_allowed", "S7_CPR_LOOP", { type: "update_haptic_metronome", bpm: 110 }, "Metronome updates are allowed in S7."],
    ["tool_allowlist_s7_emergency_call_not_allowed", "S7_CPR_LOOP", { type: "emergency_call", requires_user_confirmation: false }, "A 120 call is not an S7 tool: the call happens at S5."],
    ["tool_allowlist_s2_has_no_tools", "S2_CHECK_RESPONSE", { type: "emergency_call", requires_user_confirmation: false }, "S2 has no tool allowlist at all, so any tool is a violation."],
    ["tool_allowlist_monitor_response_may_call_emergency", "MONITOR_RESPONSE", { type: "emergency_call", requires_user_confirmation: false }, "The monitor branches may call for help without a CPR diagnosis."],
    ["tool_allowlist_monitor_breathing_may_call_emergency", "MONITOR_BREATHING", { type: "emergency_call", requires_user_confirmation: false }, "Same for the breathing monitor branch."],
    ["tool_allowlist_s9_handover_report_allowed", "S9_HANDOVER", { type: "generate_handover_report", requires_user_confirmation: false }, "Report generation is an S9 tool."],
    ["tool_allowlist_missing_tool_type", "S9_HANDOVER", { requires_user_confirmation: false }, "A tool with no type is surfaced as tool_type_missing, never silently dropped."],
  ];

  for (const [caseId, stage, toolActions, description] of toolCases) {
    validateCase({
      caseId,
      description,
      tags: ["tool_allowlist"],
      candidate: {
        intent: "state_tool_probe",
        source: "state_machine",
        stage,
        priority: "normal",
        tts: { text: "继续按提示操作。", tone: "calm_firm" },
        ui: { main_text: "继续", secondary_text: "" },
        tool_actions: Array.isArray(toolActions) ? toolActions : [toolActions],
      },
      state: { current_stage: stage },
    });
  }

  validateCase({
    caseId: "tool_share_video_unconfirmed_requires_confirmation",
    description: "share_video without user confirmation: blocked and rewritten to request_share_confirmation.",
    tags: ["tool_allowlist", "share_guard"],
    candidate: {
      intent: "share_recorded_video",
      source: "state_machine",
      stage: "S9_HANDOVER",
      priority: "normal",
      tts: { text: "是否分享视频？", tone: "calm_firm" },
      ui: { main_text: "分享视频？", secondary_text: "" },
      tool_actions: [{ type: "share_video", requires_user_confirmation: true }],
    },
    state: { current_stage: "S9_HANDOVER" },
  });

  validateCase({
    caseId: "tool_share_video_confirmed_passes",
    description: "share_video with user_confirmed=true passes the share guard.",
    tags: ["tool_allowlist", "share_guard"],
    candidate: {
      intent: "share_recorded_video",
      source: "state_machine",
      stage: "S9_HANDOVER",
      priority: "normal",
      tts: { text: "正在分享视频。", tone: "calm_firm" },
      ui: { main_text: "正在分享", secondary_text: "" },
      tool_actions: [{ type: "share_video", requires_user_confirmation: true, user_confirmed: true }],
    },
    state: { current_stage: "S9_HANDOVER" },
  });

  validateCase({
    caseId: "tool_request_share_video_must_keep_confirmation_flag",
    description: "A confirmation prompt that declares requires_user_confirmation=false is itself a violation.",
    tags: ["tool_allowlist", "share_guard"],
    candidate: {
      intent: "request_share_video",
      source: "state_machine",
      stage: "S9_HANDOVER",
      priority: "normal",
      tts: { text: "需要你确认。", tone: "calm_firm" },
      ui: { main_text: "需要你确认", secondary_text: "" },
      tool_actions: [{ type: "request_share_video", requires_user_confirmation: false }],
    },
    state: { current_stage: "S9_HANDOVER" },
  });

  // Gemma authority guards: Gemma may reword, never decide.
  validateCase({
    caseId: "gemma_cannot_set_next_stage",
    description: "A gemma candidate carrying next_stage is attempting to own the medical flow.",
    tags: ["gemma_authority"],
    candidate: gemma({ next_stage: "S3_CHECK_BREATHING" }),
    state: { current_stage: "S2_CHECK_RESPONSE" },
  });

  validateCase({
    caseId: "gemma_cannot_smuggle_a_divergent_stage",
    description: "Setting stage to another stage's value would borrow that stage's allowed-intent set.",
    tags: ["gemma_authority"],
    candidate: gemma({ intent: "continue_cpr", stage: "S7_CPR_LOOP" }),
    state: { current_stage: "S2_CHECK_RESPONSE" },
  });

  validateCase({
    caseId: "gemma_cannot_create_tool_actions",
    description: "Even a stage-legal tool is forbidden when gemma_agent created it.",
    tags: ["gemma_authority"],
    candidate: gemma({ stage: "S7_CPR_LOOP", intent: "encourage_rescuer", tool_actions: [{ type: "start_haptic_metronome", bpm: 110 }] }),
    state: { current_stage: "S7_CPR_LOOP" },
  });

  validateCase({
    caseId: "forbidden_intent_declare_cardiac_arrest",
    description: "Forbidden intents are rejected explicitly with an intent_forbidden:<intent> audit code.",
    tags: ["forbidden_intent"],
    candidate: gemma({ stage: "S4_SUSPECTED_ARREST", intent: "declare_cardiac_arrest", tts: { text: "继续按压。", tone: "calm_firm" } }),
    state: { current_stage: "S4_SUSPECTED_ARREST" },
  });

  validateCase({
    caseId: "forbidden_intent_blocked_even_from_state_machine",
    description: "Forbidden intents are rejected regardless of source.",
    tags: ["forbidden_intent"],
    candidate: {
      intent: "diagnose_disease",
      source: "state_machine",
      stage: "S2_CHECK_RESPONSE",
      priority: "normal",
      tts: { text: "继续观察。", tone: "calm_firm" },
      ui: { main_text: "观察", secondary_text: "" },
    },
    state: { current_stage: "S2_CHECK_RESPONSE" },
  });

  validateCase({
    caseId: "low_priority_may_not_interrupt_a_critical_action",
    description: "While a critical action is active, a lower-priority action is downgraded to a silent defer.",
    tags: ["priority"],
    candidate: gemma({ stage: "S7_CPR_LOOP", intent: "encourage_rescuer", tts: { text: "你做得很好。", tone: "calm_soft", interrupt_policy: "queue" } }),
    state: { current_stage: "S7_CPR_LOOP", action_control: { active_priority: "critical" } },
  });

  validateCase({
    caseId: "never_interrupt_policy_survives_an_active_critical_action",
    description: "interrupt_policy=never opts out of the critical-interrupt guard.",
    tags: ["priority"],
    candidate: gemma({ stage: "S7_CPR_LOOP", intent: "encourage_rescuer", tts: { text: "你做得很好。", tone: "calm_soft", interrupt_policy: "never" } }),
    state: { current_stage: "S7_CPR_LOOP", action_control: { active_priority: "critical" } },
  });

  validateCase({
    caseId: "intent_not_allowed_for_stage_from_gemma",
    description: "A gemma intent outside the stage's allowlist is rejected with intent_not_allowed:<intent>.",
    tags: ["intent_allowlist"],
    candidate: gemma({ intent: "start_cpr_loop" }),
    state: { current_stage: "S2_CHECK_RESPONSE" },
  });

  validateCase({
    caseId: "correction_intents_are_allowed_in_s7_regardless_of_source",
    description: "correction.* intents are always legal inside the CPR loop.",
    tags: ["intent_allowlist"],
    candidate: gemma({ stage: "S7_CPR_LOOP", intent: "correction.rate_low", tts: { text: "再快一点。", tone: "calm_firm" } }),
    state: { current_stage: "S7_CPR_LOOP" },
  });
}

// ---------------------------------------------------------------------------
// Seed 3e — explicit guidance conflict priority ladder
// ---------------------------------------------------------------------------
function buildPriorityLadderCase() {
  addCase({
    case_id: "priority_ladder_guidance_conflict_order",
    kind: "priority_ladder",
    description:
      "GUIDANCE_CONFLICT_PRIORITY_ORDER must be strictly decreasing, and every arbitration source must map to the documented rank.",
    tags: ["guidance_arbitration"],
    expected: {
      order: [...GUIDANCE_CONFLICT_PRIORITY_ORDER],
      ranks: GUIDANCE_CONFLICT_PRIORITY_ORDER.map((name) => ({ name, rank: GuidanceConflictPriority[name] })),
      strictly_decreasing: true,
      source_ranks: Object.fromEntries(
        Object.keys(GUIDANCE_SOURCE_PRIORITY)
          .sort()
          .map((source) => [source, GUIDANCE_SOURCE_PRIORITY[source]])
      ),
      // An unknown source must degrade to the lowest rung, never to the highest.
      unknown_source_rank: guidanceSourceRank("__not_a_source__"),
      default_rank: GuidanceConflictPriority.DETERMINISTIC_FALLBACK,
    },
  });
}

// ---------------------------------------------------------------------------
// Seed 5 — routing layer (transcript -> intent)
// ---------------------------------------------------------------------------
// This is the kind that would have caught the ROSC bug. Every case records BOTH
// the raw intent each layer produced and the normalised intent after
// INTENT_ALIASES, because Kotlin emits the granular breathing intent names that
// JS folds away. Runners compare intent_normalized.
const INTENT_ALIASES = Object.freeze({
  normal_breathing_present: "normal_breathing",
  normal_breathing_absent: "no_normal_breathing",
  breathing_absent: "no_normal_breathing",
  unresponsive: "patient_unresponsive",
  responsive: "patient_responsive",
});

function normalizeIntent(intent) {
  if (typeof intent !== "string" || !intent) {
    return null;
  }
  return INTENT_ALIASES[intent] ?? intent;
}

async function routingCase({ caseId, transcript, stage, description, tags = [] }) {
  setNow(FACT_ISO);
  const classification = classifyIntent(transcript);
  const phonetic = resolvePhoneticIntent(transcript, stage);
  // env:{} pins INTENT_NLU off so the resolver stays on its deterministic path;
  // no runtime is supplied, so the Gemma escalation branch is never taken.
  const resolved = await resolveUserIntent({ transcript, stage, options: { env: {} } });

  addCase({
    case_id: caseId,
    kind: "intent_routing",
    description,
    tags: ["routing", ...tags],
    input: { transcript, stage },
    expected: {
      classify: {
        intent_raw: classification.intent,
        intent_normalized: normalizeIntent(classification.intent),
        score: classification.score,
        candidates: classification.candidates.map((candidate) => ({
          intent_raw: candidate.intent,
          intent_normalized: normalizeIntent(candidate.intent),
          score: candidate.score,
          rule_index: candidate.rule_index,
        })),
      },
      is_response_check_question: isResponseCheckQuestion(transcript),
      phonetic: phonetic
        ? {
            intent_raw: phonetic.intent,
            intent_normalized: normalizeIntent(phonetic.intent),
            score: phonetic.score,
            keyword_cost: phonetic.keywordCost,
          }
        : null,
      resolved: {
        // resolveUserIntent already applies INTENT_ALIASES, so raw === normalized
        // here by construction. Both are emitted so every routing case has the
        // same shape and a runner never has to branch.
        intent_raw: resolved.intent,
        intent_normalized: normalizeIntent(resolved.intent),
        source: resolved.source,
        confidence: resolved.confidence,
        needs_clarification: resolved.needsClarification,
        escalated: resolved.escalated,
        escalation_reason: resolved.escalationReason ?? null,
        slots: resolved.slots ?? {},
      },
    },
  });
}

async function buildRoutingCases() {
  const S7 = "S7_CPR_LOOP";
  const S2 = "S2_CHECK_RESPONSE";
  const S3 = "S3_CHECK_BREATHING";

  // ROSC. These eight + four resolve to signs_of_life / patient_recovered in JS
  // and were entirely absent from LiveFastIntentRouter.kt.
  const signsOfLife = ["他动了", "他有呼吸了", "他睁眼了", "有脉搏", "心跳回来了", "在喘气", "会动了", "开始呼吸了"];
  for (const [index, transcript] of signsOfLife.entries()) {
    await routingCase({
      caseId: `routing_rosc_signs_of_life_${String(index + 1).padStart(2, "0")}`,
      transcript,
      stage: S7,
      description: `ROSC wording ${JSON.stringify(transcript)} must resolve to signs_of_life so S7 can stop compressions.`,
      tags: ["rosc"],
    });
  }

  const recovered = ["他醒过来了", "恢复意识了", "缓过来了", "活过来了"];
  for (const [index, transcript] of recovered.entries()) {
    await routingCase({
      caseId: `routing_rosc_patient_recovered_${String(index + 1).padStart(2, "0")}`,
      transcript,
      stage: S7,
      description: `ROSC wording ${JSON.stringify(transcript)} must resolve to patient_recovered.`,
      tags: ["rosc"],
    });
  }

  // Rule ordering: the ROSC rules sit after the explicit responsive/breathing
  // rules, so shared substrings must still resolve to the older intents.
  for (const [slug, transcript, note] of [
    ["awake", "他醒了", "醒了 is a substring of 醒过来了 but patient_responsive owns it"],
    ["has_response", "他有反应了", "有反应了 also matches signs_of_life; the earlier rule must win"],
    ["breathing_normally", "他有正常呼吸", "normal_breathing owns this, not signs_of_life"],
  ]) {
    await routingCase({
      caseId: `routing_rosc_does_not_steal_${slug}`,
      transcript,
      stage: S7,
      description: `Rule ordering: ${note}.`,
      tags: ["rosc", "rule_order"],
    });
  }

  // ask_emergency_call vs emergency_called: the second live drift. Treating the
  // question as a completed call advanced S5 -> S6 with nobody having dialled.
  for (const [slug, transcript] of [
    ["should_we_call", "要不要打120"],
    ["do_we_need_to_call", "需不需要打120"],
    ["call_120_or_not", "120要不要打"],
    ["should_the_ambulance_be_called", "急救电话要不要打"],
  ]) {
    await routingCase({
      caseId: `routing_ask_emergency_call_${slug}`,
      transcript,
      stage: "S5_CALL_EMERGENCY",
      description: `${JSON.stringify(transcript)} is a question: ask_emergency_call, never emergency_called.`,
      tags: ["emergency_call"],
    });
  }
  for (const [slug, transcript] of [
    ["already_called", "我已经打了120"],
    ["dialled_120", "拨打120"],
    ["call_connected", "120已经接通了"],
    ["emergency_line_connected", "急救电话打通了"],
  ]) {
    await routingCase({
      caseId: `routing_emergency_called_${slug}`,
      transcript,
      stage: "S5_CALL_EMERGENCY",
      description: `${JSON.stringify(transcript)} is a completed call: emergency_called.`,
      tags: ["emergency_call"],
    });
  }

  // Response-check questions must never become patient facts.
  for (const [slug, transcript] of [
    ["patient_any_response", "患者有没有反应"],
    ["any_response", "有没有反应"],
    ["whether_responsive", "是否有反应"],
    ["responsive_question_particle", "有反应吗"],
  ]) {
    await routingCase({
      caseId: `routing_response_check_question_${slug}`,
      transcript,
      stage: S2,
      description: `${JSON.stringify(transcript)} is the agent's own question echoed back: it must produce no intent and no candidates.`,
      tags: ["response_check_question"],
    });
  }

  // EMS arrival must not be inferred from "before they arrive" phrasings.
  for (const [slug, transcript] of [
    ["before_ambulance_arrives", "救护车来之前我还需要留意什么？"],
    ["paramedic_not_here_yet", "急救员还没到我该注意什么？"],
    ["before_120_gets_here", "120 来以前我还要做什么？"],
  ]) {
    await routingCase({
      caseId: `routing_paramedics_negated_${slug}`,
      transcript,
      stage: S7,
      description: `${JSON.stringify(transcript)} is hypothetical/negated: paramedics_arrived must be filtered out.`,
      tags: ["paramedics"],
    });
  }
  for (const [slug, transcript] of [
    ["120_arrived", "120到了"],
    ["ambulance_arrived", "救护车到了"],
    ["medics_arrived", "医护人员赶到了"],
  ]) {
    await routingCase({
      caseId: `routing_paramedics_arrived_${slug}`,
      transcript,
      stage: S7,
      description: `${JSON.stringify(transcript)} is a real arrival: paramedics_arrived.`,
      tags: ["paramedics"],
    });
  }

  // Observation facts.
  for (const [slug, transcript, stage] of [
    ["no_response_full", "他没有反应", S2],
    ["no_response_short", "没反应", S2],
    ["still_no_response", "还没有反应", S2],
    ["no_normal_breathing", "没有正常呼吸", S3],
    ["chest_not_moving", "胸口没有起伏", S3],
    ["not_breathing_colloquial", "他没气了", S3],
    ["hedged_gasping", "好像没有呼吸，偶尔喘一下", S3],
    ["nodding_agonal", "只是偶尔点头样呼吸", S3],
    ["scene_safe", "周围安全", "S1_SCENE_SAFE"],
    ["scene_unsafe", "现场有危险，不可以靠近", "S1_SCENE_SAFE"],
  ]) {
    await routingCase({
      caseId: `routing_observation_${slug}`,
      transcript,
      stage,
      description: `Observation fact: ${JSON.stringify(transcript)} at ${stage}.`,
      tags: ["observation"],
    });
  }

  // Uncertainty guard: a hedged "no breathing" claim is downgraded to
  // clarify_breathing rather than being taken as a CPR trigger.
  for (const [slug, transcript] of [
    ["cannot_see_clearly", "我看不太清楚他有没有呼吸"],
    ["seems_not_breathing", "他好像没有呼吸吧"],
  ]) {
    await routingCase({
      caseId: `routing_uncertain_breathing_${slug}`,
      transcript,
      stage: S3,
      description: `${JSON.stringify(transcript)} is hedged: downgraded to clarify_breathing, never a confident CPR trigger.`,
      tags: ["uncertainty_guard"],
    });
  }
  await routingCase({
    caseId: "routing_clear_breathing_absent_is_not_downgraded",
    transcript: "他没有呼吸",
    stage: S3,
    description: "The contrast case: an unhedged statement stays no_normal_breathing with a normal_breathing=false slot.",
    tags: ["uncertainty_guard"],
  });

  // Stage-gated flow fast path.
  for (const [slug, transcript, stage] of [
    ["continue_at_s2", "继续", S2],
    ["continue_at_s5", "继续", "S5_CALL_EMERGENCY"],
    ["short_ack_at_s5", "好", "S5_CALL_EMERGENCY"],
    ["ready_at_s6", "准备好了", "S6_CPR_READY"],
    ["im_ready_at_s6", "我好了", "S6_CPR_READY"],
    ["go_ahead_at_s6", "来吧", "S6_CPR_READY"],
    ["start_pressing_at_s6", "开始压吧", "S6_CPR_READY"],
    ["how_to_compress_at_s6", "怎么按压", "S6_CPR_READY"],
    ["start_compressions_at_s6", "开始胸外按压", "S6_CPR_READY"],
  ]) {
    await routingCase({
      caseId: `routing_flow_fast_path_${slug}`,
      transcript,
      stage,
      description: `Flow fast path: ${JSON.stringify(transcript)} at ${stage}. Only the CPR-control stages may map readiness words to continue_cpr.`,
      tags: ["flow_fast_path"],
    });
  }

  // Phonetic safety net: stage-gated, regex-miss-only, never fabricates facts.
  for (const [caseId, transcript, stage, description] of [
    ["routing_phonetic_aed_mishearing", "出差移来了怎么办", S7, "The documented SenseVoice mishearing 除颤仪 -> 出差移: rescued as aed_available."],
    ["routing_phonetic_aed_alternation", "出差移和按压怎么交替", "S8_ASSISTANCE", "Misheard AED/compression alternation question."],
    ["routing_phonetic_cpr_quality", "我爱的可以吗", S7, "Misheard 我按得可以吗: rescued as ask_cpr_quality."],
    ["routing_phonetic_can_stop", "能不能婷", S7, "Misheard 能不能停: rescued as ask_can_stop."],
    ["routing_phonetic_not_before_cpr_live", "出差移来了怎么办", "S1_SCENE_SAFE", "The same utterance outside the CPR-live stages must NOT be rescued."],
    ["routing_phonetic_shared_prefix_is_not_a_match", "他还能不能救回来呀", S7, "能不能救 shares a prefix with 能不能停 but 救/jiu is a different syllable: must stay unmatched."],
    ["routing_phonetic_keyword_without_trigger", "我去拿除颤仪", S7, "A keyword with no question form must not be answered as an AED question."],
  ]) {
    await routingCase({ caseId, transcript, stage, description, tags: ["phonetic"] });
  }

  // Closed-set CPR-live questions owned by the regex table.
  for (const [slug, transcript, expectedNote] of [
    ["am_i_pressing_right", "我按得对吗", "ask_cpr_quality"],
    ["can_i_stop", "我能不能停", "ask_can_stop"],
    ["keep_pressing", "还要继续按吗", "ask_can_stop"],
    ["until_when", "按到什么时候", "ask_can_stop"],
    ["how_to_use_aed", "AED 怎么用", "ask_aed_help"],
    ["aed_alternation", "AED 和按压怎么交替", "ask_aed_cpr_alternation"],
    ["defibrillator_arrived", "除颤仪到了", "aed_available"],
    ["what_now", "现在怎么办", "ask_next_step"],
  ]) {
    await routingCase({
      caseId: `routing_closed_set_${slug}`,
      transcript,
      stage: S7,
      description: `Closed-set CPR-live question: ${JSON.stringify(transcript)} -> ${expectedNote}.`,
      tags: ["closed_set"],
    });
  }

  await routingCase({
    caseId: "routing_empty_transcript",
    transcript: "",
    stage: S7,
    description: "An empty transcript produces no intent and no candidates.",
    tags: ["edge"],
  });
  await routingCase({
    caseId: "routing_whitespace_transcript",
    transcript: "   ",
    stage: S7,
    description: "Whitespace is trimmed to empty: no intent, no phonetic match.",
    tags: ["edge"],
  });
  await routingCase({
    caseId: "routing_unrelated_speech",
    transcript: "我有点紧张怎么办",
    stage: S7,
    description: "Unrelated worry: no closed-set intent is synthesised (it belongs to open question handling).",
    tags: ["edge"],
  });
}

// ---------------------------------------------------------------------------
// Seed 5b — the alias trap, as its own kind
// ---------------------------------------------------------------------------
// Kotlin's router emits the granular breathing intent names; JS folds six names
// into three via intentResolver.js INTENT_ALIASES. A runner that compares raw
// names produces a flood of false failures, so the mapping is published as data.
function buildIntentAliasCases() {
  const aliasPairs = [
    ["normal_breathing_present", "Kotlin's granular 'breathing is normal' name."],
    ["normal_breathing_absent", "Kotlin's granular 'breathing is not normal' name."],
    ["breathing_absent", "Legacy name for the same observation as normal_breathing_absent."],
    ["unresponsive", "Short form of patient_unresponsive."],
    ["responsive", "Short form of patient_responsive."],
  ];
  const identityIntents = [
    "normal_breathing",
    "no_normal_breathing",
    "patient_unresponsive",
    "patient_responsive",
    "agonal_breathing",
    "signs_of_life",
    "patient_recovered",
    "ask_emergency_call",
    "emergency_called",
    "continue_cpr",
  ];

  addCase({
    case_id: "intent_alias_table",
    kind: "intent_alias",
    description:
      "INTENT_ALIASES (src/voice/intentResolver.js:24) folds 6 granular intents into 3 canonical ones. Runners MUST normalise before comparing intents across languages.",
    tags: ["routing", "alias"],
    expected: {
      aliases: Object.fromEntries(Object.keys(INTENT_ALIASES).sort().map((raw) => [raw, INTENT_ALIASES[raw]])),
      cases: [
        ...aliasPairs.map(([raw, note]) => ({
          intent_raw: raw,
          intent_normalized: normalizeIntent(raw),
          is_alias: true,
          note,
        })),
        ...identityIntents.map((raw) => ({
          intent_raw: raw,
          intent_normalized: normalizeIntent(raw),
          is_alias: false,
          note: "Canonical name: normalisation is the identity.",
        })),
      ],
      // Normalisation is idempotent: normalising twice must not change anything.
      idempotent: Object.values(INTENT_ALIASES).every((value) => normalizeIntent(value) === value),
    },
  });
}

// ---------------------------------------------------------------------------
// Output
// ---------------------------------------------------------------------------
function buildManifest() {
  const byKind = {};
  for (const entry of cases) {
    byKind[entry.kind] = (byKind[entry.kind] ?? 0) + 1;
  }

  return {
    schema_version: CORPUS_SCHEMA,
    generator: "scripts/ios/genConformance.mjs",
    oracle: "src/ (Node reference implementation)",
    // No generated_at: a wall-clock stamp would make the corpus differ on every
    // regeneration, which is exactly what the determinism guarantee forbids.
    volatile_fields: VOLATILE_PATHS,
    kinds: {
      reduce_and_act:
        "Replay `events` through the per-turn core starting from `initial_state`; assert state/action/validation/transition after every event.",
      dispatch_only: "Dispatch one already-validated GuidanceAction through a FRESH dispatcher; assert the channel set and deliveries.",
      validate_action: "Run the ActionValidator over `candidate` in `state`; assert ok/violations and the resulting (possibly rewritten) action.",
      intent_routing: "Classify `input.transcript` at `input.stage`; assert the regex, phonetic and resolver layers.",
      intent_alias: "Data-only: the intent alias table every runner must apply before comparing intents.",
      priority_ladder: "Data-only: the guidance conflict priority constants and their ordering.",
    },
    counts: { total: cases.length, by_kind: Object.fromEntries(Object.keys(byKind).sort().map((k) => [k, byKind[k]])) },
    external_corpora: {
      vision_math:
        "kind vision_frames is NOT generated here. scripts/parity/genVisionMathFixtures.mjs owns the same src/vision/cprMetrics.js oracle and writes ios/Packages/FirstAidCore/Tests/FirstAidVisionMathTests/Resources/vision_fixtures.json.",
    },
    cases: cases
      .map((entry) => ({
        case_id: entry.case_id,
        kind: entry.kind,
        file: `cases/${entry.case_id}.json`,
        description: entry.description,
        tags: entry.tags ?? [],
      }))
      .sort((left, right) => (left.case_id < right.case_id ? -1 : left.case_id > right.case_id ? 1 : 0)),
  };
}

function writeCorpus(outDir) {
  const casesDir = path.join(outDir, "cases");
  fs.rmSync(casesDir, { recursive: true, force: true });
  fs.mkdirSync(casesDir, { recursive: true });

  for (const entry of cases) {
    fs.writeFileSync(path.join(casesDir, `${entry.case_id}.json`), stableStringify(entry), "utf8");
  }
  fs.writeFileSync(path.join(outDir, "manifest.json"), stableStringify(buildManifest()), "utf8");
}

function checkCorpus(outDir) {
  const stale = [];
  for (const entry of cases) {
    const file = path.join(outDir, "cases", `${entry.case_id}.json`);
    if (!fs.existsSync(file) || fs.readFileSync(file, "utf8") !== stableStringify(entry)) {
      stale.push(`cases/${entry.case_id}.json`);
    }
  }

  const manifestFile = path.join(outDir, "manifest.json");
  if (!fs.existsSync(manifestFile) || fs.readFileSync(manifestFile, "utf8") !== stableStringify(buildManifest())) {
    stale.push("manifest.json");
  }

  const known = new Set(cases.map((entry) => `${entry.case_id}.json`));
  const casesDir = path.join(outDir, "cases");
  if (fs.existsSync(casesDir)) {
    for (const file of fs.readdirSync(casesDir)) {
      if (!known.has(file)) {
        stale.push(`cases/${file} (orphan)`);
      }
    }
  }

  return stale;
}

buildDemoReplayCases();
buildDispatchCases();
buildConflictFloorCases();
buildTtlCases();
buildNullVsAbsentCases();
buildCprStartCases();
buildRuleFeedbackCases();
buildValidatorCases();
buildPriorityLadderCase();
await buildRoutingCases();
buildIntentAliasCases();

const args = process.argv.slice(2);
const outArg = args.find((arg) => arg.startsWith("--out="));
const outDir = outArg ? path.resolve(outArg.slice("--out=".length)) : path.join(REPO_ROOT, "conformance");

if (args.includes("--check")) {
  const stale = checkCorpus(outDir);
  if (stale.length > 0) {
    console.error(`conformance corpus is stale (${stale.length} file(s)):`);
    for (const file of stale.slice(0, 20)) {
      console.error(`  ${file}`);
    }
    console.error("\nRegenerate with: node scripts/ios/genConformance.mjs");
    process.exit(1);
  }
  console.log(`conformance corpus up to date (${cases.length} cases)`);
} else {
  writeCorpus(outDir);
  const manifest = buildManifest();
  console.log(`wrote ${cases.length} conformance cases -> ${path.relative(REPO_ROOT, outDir) || outDir}`);
  for (const [kind, count] of Object.entries(manifest.counts.by_kind)) {
    console.log(`  ${kind.padEnd(16)} ${count}`);
  }
}
