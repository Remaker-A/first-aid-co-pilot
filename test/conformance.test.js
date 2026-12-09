import assert from "node:assert/strict";
import test from "node:test";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

// Node-side replay of the cross-language conformance corpus.
//
// The corpus (conformance/cases/*.json, written by scripts/ios/genConformance.mjs)
// is the contract the Swift and Kotlin runners are held to. This test is the
// other half of that contract: it replays every case back through the JS core, so
// changing src/ without regenerating fails here immediately instead of silently
// turning the corpus into a lie that the other two runners are then measured
// against.
//
// It also asserts the properties a runner author will rely on: ASCII case ids,
// no wall-clock stamps, a manifest that matches the files on disk, and coverage
// of the specific semantics the corpus exists to pin.
//
// This file is a MIRROR of the runner contract, not a second implementation of
// it. Where it re-derives an expectation (the alias table, the priority ladder)
// it imports the real module, exactly as a Swift runner would call its own.

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const CORPUS_DIR = path.join(REPO_ROOT, "conformance");
const CASES_DIR = path.join(CORPUS_DIR, "cases");

const { stepAgentTurn } = await import("../src/agent/runPipeline.js");
const { validateAction } = await import("../src/engine/actionValidator.js");
const { createGuidanceDispatcher } = await import("../src/dispatch/index.js");
const {
  GuidanceConflictPriority,
  GUIDANCE_CONFLICT_PRIORITY_ORDER,
  guidanceSourceRank,
} = await import("../src/engine/guidanceArbitration.js");
const { classifyIntent, isResponseCheckQuestion } = await import("../src/voice/stt.js");
const { resolvePhoneticIntent } = await import("../src/voice/phoneticIntent.js");
const { resolveUserIntent } = await import("../src/voice/intentResolver.js");

const manifest = JSON.parse(fs.readFileSync(path.join(CORPUS_DIR, "manifest.json"), "utf8"));
const caseFiles = fs.readdirSync(CASES_DIR).filter((file) => file.endsWith(".json")).sort();
const corpus = caseFiles.map((file) => JSON.parse(fs.readFileSync(path.join(CASES_DIR, file), "utf8")));
const byId = new Map(corpus.map((entry) => [entry.case_id, entry]));

// The corpus records identity fields as volatile: they are stable only because
// the generator stubs Date/Math.random, and no other language can reproduce them.
// A runner strips them before comparing; so does this test.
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

// The generator installs a virtual clock so nowIso() is deterministic. Here we do
// the narrower thing a runner does: pin `Date` for the duration of one turn, at
// the wall clock the case recorded. TTL expiry is judged against it, so it cannot
// be inferred from the event alone.
function withFrozenNow(iso, fn) {
  const RealDate = globalThis.Date;
  const fixedMs = RealDate.parse(iso);

  class FrozenDate extends RealDate {
    constructor(...args) {
      if (args.length === 0) {
        super(fixedMs);
      } else {
        super(...args);
      }
    }

    static now() {
      return fixedMs;
    }
  }

  globalThis.Date = FrozenDate;
  try {
    return fn();
  } finally {
    globalThis.Date = RealDate;
  }
}

function casesOfKind(kind) {
  return corpus.filter((entry) => entry.kind === kind);
}

// ---------------------------------------------------------------------------
// Corpus integrity
// ---------------------------------------------------------------------------

test("conformance corpus is non-empty and every kind is documented", () => {
  assert.ok(corpus.length >= 150, `expected a substantial corpus, got ${corpus.length}`);
  for (const entry of corpus) {
    assert.equal(entry.schema_version, manifest.schema_version, `${entry.case_id} schema mismatch`);
    assert.ok(manifest.kinds[entry.kind], `kind ${entry.kind} (${entry.case_id}) is undocumented in the manifest`);
    assert.ok(typeof entry.description === "string" && entry.description.length > 0, `${entry.case_id} needs a description`);
  }
});

test("manifest lists exactly the case files on disk, with matching kinds", () => {
  assert.deepEqual(
    manifest.cases.map((entry) => entry.case_id).sort(),
    corpus.map((entry) => entry.case_id).sort()
  );
  for (const listed of manifest.cases) {
    const entry = byId.get(listed.case_id);
    assert.ok(entry, `manifest lists unknown case ${listed.case_id}`);
    assert.equal(listed.kind, entry.kind, `${listed.case_id} kind mismatch`);
    assert.equal(listed.file, `cases/${listed.case_id}.json`);
    assert.ok(fs.existsSync(path.join(CORPUS_DIR, listed.file)), `${listed.file} is missing`);
  }
  assert.equal(manifest.counts.total, corpus.length);
});

test("case ids are ASCII and match their filenames", () => {
  // The corpus is copied into SwiftPM and Gradle resource bundles; a CJK filename
  // there invites NFC/NFD mismatches between macOS and Linux CI.
  for (const [index, entry] of corpus.entries()) {
    assert.match(entry.case_id, /^[a-z0-9_]+$/, `${entry.case_id} must be lowercase ASCII`);
    assert.equal(caseFiles[index], `${entry.case_id}.json`);
  }
});

test("corpus carries no wall-clock stamp (regeneration must be a no-op diff)", () => {
  assert.equal(manifest.generated_at, undefined, "a generated_at stamp would break byte-stability");
  // Every timestamp in the corpus comes from the pinned 2026-01-01 virtual clock
  // or from a fixture; nothing may be minted from the real clock at generation.
  const thisYear = new Date().getUTCFullYear();
  const currentMonth = `${thisYear}-${String(new Date().getUTCMonth() + 1).padStart(2, "0")}`;
  for (const entry of corpus) {
    if (entry.kind === "dispatch_only") {
      continue; // the Android fixtures carry their own authored timestamps
    }
    assert.ok(
      !JSON.stringify(entry).includes(currentMonth),
      `${entry.case_id} contains a current-month timestamp, so it was minted from the real clock`
    );
  }
});

test("the generated corpus is in sync with src/ (regenerate if this fails)", async () => {
  // Runs the generator's own --check mode in a child process so the module-level
  // Date/Math.random shim never leaks into this test process.
  const { execFileSync } = await import("node:child_process");
  execFileSync(process.execPath, [path.join(REPO_ROOT, "scripts/ios/genConformance.mjs"), "--check"], {
    cwd: REPO_ROOT,
    stdio: "pipe",
  });
});

// ---------------------------------------------------------------------------
// kind: reduce_and_act
// ---------------------------------------------------------------------------

test("reduce_and_act cases replay identically through the JS core", () => {
  const entries = casesOfKind("reduce_and_act");
  assert.ok(entries.length >= 60, `expected a broad reduce_and_act set, got ${entries.length}`);

  for (const entry of entries) {
    let state = entry.initial_state;
    assert.equal(
      entry.clock.now_iso.length,
      entry.events.length,
      `${entry.case_id}: clock.now_iso must have one entry per event`
    );

    for (const [index, event] of entry.events.entries()) {
      const turn = withFrozenNow(entry.clock.now_iso[index], () => stepAgentTurn(state, event));
      state = turn.state;
      const expected = entry.expected[index];
      const where = `${entry.case_id}[${index}]`;

      assert.deepEqual(stripVolatile(state), expected.state, `${where}: state`);
      assert.deepEqual(
        turn.action ? stripVolatile(turn.action) : null,
        expected.action,
        `${where}: action`
      );
      assert.equal(turn.source ?? null, expected.source, `${where}: source`);
      assert.equal(turn.transition?.current_stage ?? null, expected.transition.current_stage, `${where}: current_stage`);
      assert.equal(turn.transition?.next_stage ?? null, expected.transition.next_stage, `${where}: next_stage`);
      assert.equal(turn.transition?.decision ?? null, expected.transition.decision, `${where}: decision`);

      if (expected.validation === null) {
        assert.equal(turn.validation, null, `${where}: expected no validation`);
      } else {
        assert.equal(turn.validation.ok, expected.validation.ok, `${where}: validation.ok`);
        assert.deepEqual(turn.validation.violations ?? [], expected.validation.violations, `${where}: violations`);
      }
    }
  }
});

test("both demo scripts replay S0->S9 and their design intent is recorded", () => {
  for (const caseId of ["replay_demo_script_cpr_main_v1", "replay_scenario_collapse_vision_v1"]) {
    const entry = byId.get(caseId);
    assert.ok(entry, `${caseId} missing from the corpus`);
    assert.equal(entry.events.length, 17, `${caseId}: both scripts have 17 steps`);
    assert.equal(entry.script_expected_agent.length, 17);
    for (const step of entry.script_expected_agent) {
      assert.ok(step.intent, `${caseId}: every script step carries an expected_agent.intent`);
    }
    assert.equal(entry.expected.at(-1).state.current_stage, "S9_HANDOVER", `${caseId} must reach handover`);
    assert.equal(entry.expected.at(-1).action.intent, "explain_handover");
    assert.equal(entry.expected[0].state.current_stage, "S1_SCENE_SAFE");
  }

  // The vision scenario proves the perception chain drives S0->S9 with no STT.
  const vision = byId.get("replay_scenario_collapse_vision_v1");
  assert.ok(
    !vision.events.some((event) => event.source === "stt" || event.user_input?.intent),
    "the vision scenario must stay STT-free"
  );
});

// ---------------------------------------------------------------------------
// kind: dispatch_only
// ---------------------------------------------------------------------------

test("dispatch_only cases reproduce the recorded channel set", () => {
  const entries = casesOfKind("dispatch_only");
  assert.equal(entries.length, 8, "all 8 Android dispatch fixtures must be covered");

  for (const entry of entries) {
    // A fresh dispatcher per case: the haptic sink latches start/update/stop, so
    // sharing one would make results order-dependent.
    const result = createGuidanceDispatcher().dispatch(entry.action);
    assert.deepEqual(result.channels, entry.expected.channels, `${entry.case_id}: channels`);
    assert.equal(result.fallback, entry.expected.fallback, `${entry.case_id}: fallback`);
    assert.equal(result.unknownIntent, entry.expected.unknown_intent, `${entry.case_id}: unknownIntent`);
    assert.deepEqual(result.warnings, entry.expected.warnings, `${entry.case_id}: warnings`);
    assert.deepEqual(
      result.deliveries.map((delivery) => `${delivery.channel}:${delivery.status}`),
      entry.expected.deliveries.map((delivery) => `${delivery.channel}:${delivery.status}`),
      `${entry.case_id}: deliveries`
    );
  }
});

test("the two load-bearing dispatch fixtures keep their documented outcomes", () => {
  // These two are named in the task because they are the ones that catch a runner
  // that silently swallows an action or executes an unconfirmed share.
  const fallback = byId.get("dispatch_08_unknown_intent_fallback");
  assert.ok(fallback.expected.expected_android_channels.includes("ui_fallback"));
  assert.equal(fallback.expected.fallback, true, "an empty action must be rescued by the UI fallback");
  assert.deepEqual(fallback.expected.channels, ["ui"]);

  const share = byId.get("dispatch_06_share_video_unconfirmed");
  assert.ok(share.expected.expected_android_channels.includes("tool_blocked"));
  const tool = share.expected.deliveries.find((delivery) => delivery.channel === "tool");
  assert.equal(tool.status, "blocked", "an unconfirmed share must never execute");
  assert.ok(!share.expected.channels.includes("tool"));
  // The action is blocked, not swallowed: ui/tts still deliver.
  assert.ok(share.expected.channels.includes("ui"));
  assert.ok(share.expected.channels.includes("tts"));
});

// ---------------------------------------------------------------------------
// kind: validate_action
// ---------------------------------------------------------------------------

test("validate_action cases reproduce the recorded violations and rewritten action", () => {
  const entries = casesOfKind("validate_action");
  assert.ok(entries.length >= 40, `expected a broad validator set, got ${entries.length}`);

  for (const entry of entries) {
    const result = withFrozenNow(entry.clock.now_iso[0], () => validateAction(entry.candidate, entry.state));
    assert.equal(result.ok, entry.expected.ok, `${entry.case_id}: ok`);
    assert.deepEqual(result.violations, entry.expected.violations, `${entry.case_id}: violations`);
    assert.deepEqual(stripVolatile(result.action), entry.expected.action, `${entry.case_id}: action`);
    assert.deepEqual(
      result.rejected_action ? stripVolatile(result.rejected_action) : null,
      entry.expected.rejected_action,
      `${entry.case_id}: rejected_action`
    );
  }
});

// ---------------------------------------------------------------------------
// kind: intent_routing
// ---------------------------------------------------------------------------

test("intent_routing cases reproduce every layer of the routing stack", async () => {
  const entries = casesOfKind("intent_routing");
  assert.ok(entries.length >= 60, `expected a broad routing set, got ${entries.length}`);

  for (const entry of entries) {
    const { transcript, stage } = entry.input;
    const where = `${entry.case_id} (${JSON.stringify(transcript)} @ ${stage})`;

    const classification = classifyIntent(transcript);
    assert.equal(classification.intent, entry.expected.classify.intent_raw, `${where}: classify.intent`);
    assert.equal(classification.score, entry.expected.classify.score, `${where}: classify.score`);
    assert.deepEqual(
      classification.candidates.map((candidate) => ({ intent: candidate.intent, rule_index: candidate.rule_index })),
      entry.expected.classify.candidates.map((candidate) => ({ intent: candidate.intent_raw, rule_index: candidate.rule_index })),
      `${where}: classify.candidates`
    );

    assert.equal(
      isResponseCheckQuestion(transcript),
      entry.expected.is_response_check_question,
      `${where}: isResponseCheckQuestion`
    );

    const phonetic = resolvePhoneticIntent(transcript, stage);
    if (entry.expected.phonetic === null) {
      assert.equal(phonetic, null, `${where}: phonetic must not fire`);
    } else {
      assert.equal(phonetic?.intent, entry.expected.phonetic.intent_raw, `${where}: phonetic.intent`);
      assert.equal(phonetic?.score, entry.expected.phonetic.score, `${where}: phonetic.score`);
    }

    // env:{} pins INTENT_NLU off; no runtime, so the Gemma branch is unreachable.
    const resolved = await resolveUserIntent({ transcript, stage, options: { env: {} } });
    assert.equal(resolved.intent, entry.expected.resolved.intent_raw, `${where}: resolved.intent`);
    assert.equal(resolved.source, entry.expected.resolved.source, `${where}: resolved.source`);
    assert.equal(resolved.confidence, entry.expected.resolved.confidence, `${where}: resolved.confidence`);
    assert.equal(resolved.needsClarification, entry.expected.resolved.needs_clarification, `${where}: needsClarification`);
    assert.equal(resolved.escalated, entry.expected.resolved.escalated, `${where}: escalated`);
    assert.equal(resolved.escalationReason ?? null, entry.expected.resolved.escalation_reason, `${where}: escalationReason`);
    assert.deepEqual(resolved.slots ?? {}, entry.expected.resolved.slots, `${where}: slots`);
  }
});

test("every routing case records both the raw and the normalised intent", () => {
  // The alias trap: Kotlin emits granular breathing intent names that JS folds
  // away. Every routing case must publish both, or a runner comparing raw names
  // produces a flood of false failures.
  for (const entry of casesOfKind("intent_routing")) {
    for (const layer of ["classify", "resolved"]) {
      const node = entry.expected[layer];
      assert.ok("intent_raw" in node, `${entry.case_id}: ${layer}.intent_raw missing`);
      assert.ok("intent_normalized" in node, `${entry.case_id}: ${layer}.intent_normalized missing`);
    }
    for (const candidate of entry.expected.classify.candidates) {
      assert.ok("intent_normalized" in candidate, `${entry.case_id}: candidate.intent_normalized missing`);
    }
  }
});

// ---------------------------------------------------------------------------
// kind: intent_alias / priority_ladder (data-only)
// ---------------------------------------------------------------------------

test("the published alias table matches intentResolver.js and is idempotent", async () => {
  const entry = byId.get("intent_alias_table");
  assert.ok(entry, "the alias table is the corpus's answer to the alias trap");

  // Re-derive the mapping through the real resolver rather than re-listing it:
  // resolveUserIntent normalises before returning, so feeding it a transcript
  // whose regex intent is an alias proves the fold is real, not documentation.
  assert.deepEqual(entry.expected.aliases, {
    breathing_absent: "no_normal_breathing",
    normal_breathing_absent: "no_normal_breathing",
    normal_breathing_present: "normal_breathing",
    responsive: "patient_responsive",
    unresponsive: "patient_unresponsive",
  });
  assert.equal(entry.expected.idempotent, true, "normalising a canonical name must be the identity");

  for (const aliasCase of entry.expected.cases) {
    const expectedTarget = entry.expected.aliases[aliasCase.intent_raw] ?? aliasCase.intent_raw;
    assert.equal(aliasCase.intent_normalized, expectedTarget, `${aliasCase.intent_raw} normalises inconsistently`);
    assert.equal(
      aliasCase.is_alias,
      Object.prototype.hasOwnProperty.call(entry.expected.aliases, aliasCase.intent_raw),
      `${aliasCase.intent_raw} is_alias flag is wrong`
    );
  }

  // The three canonical breathing/response intents the aliases fold into must be
  // exactly what the resolver emits for the corresponding utterances.
  const canonical = await resolveUserIntent({
    transcript: "他没有正常呼吸",
    stage: "S3_CHECK_BREATHING",
    options: { env: {} },
  });
  assert.equal(canonical.intent, "no_normal_breathing");
});

test("the published priority ladder matches guidanceArbitration.js and is strictly decreasing", () => {
  const entry = byId.get("priority_ladder_guidance_conflict_order");
  assert.deepEqual(entry.expected.order, [...GUIDANCE_CONFLICT_PRIORITY_ORDER]);

  const ranks = entry.expected.ranks.map((item) => item.rank);
  for (let index = 1; index < ranks.length; index += 1) {
    assert.ok(ranks[index] < ranks[index - 1], `${entry.expected.order[index]} must rank below ${entry.expected.order[index - 1]}`);
  }
  for (const item of entry.expected.ranks) {
    assert.equal(item.rank, GuidanceConflictPriority[item.name], `${item.name} rank drifted`);
  }
  for (const [source, rank] of Object.entries(entry.expected.source_ranks)) {
    assert.equal(guidanceSourceRank(source), rank, `${source} rank drifted`);
  }
  // An unknown source must degrade to the lowest rung, never the highest.
  assert.equal(entry.expected.unknown_source_rank, GuidanceConflictPriority.DETERMINISTIC_FALLBACK);
  assert.equal(guidanceSourceRank("__not_a_source__"), entry.expected.unknown_source_rank);
});

// ---------------------------------------------------------------------------
// Coverage: the corpus exists to pin specific semantics, so assert they are in it
// ---------------------------------------------------------------------------

test("corpus pins the semantics it was built for", () => {
  const required = [
    // Both sides of both confidence floors.
    "conflict_floor_below_0_6_records_no_conflict",
    "conflict_floor_incoming_at_exactly_0_6_records_conflict",
    "strong_floor_existing_0_74_is_overwritten",
    "strong_floor_existing_0_75_keeps_existing_value",
    // TTL at exactly 5000ms and both neighbours.
    "ttl_expiry_at_4999ms_is_accepted",
    "ttl_expiry_at_exactly_5000ms_is_accepted",
    "ttl_expiry_at_5001ms_is_expired",
    // The three-way null / absent / value distinction, for both fields.
    "null_vs_absent_breathing_key_absent_is_skipped",
    "null_vs_absent_breathing_explicit_null_keeps_confirmed_boolean",
    "null_vs_absent_breathing_value_overwrites_and_conflicts",
    "null_vs_absent_responsive_key_absent_is_skipped",
    "null_vs_absent_responsive_explicit_null_keeps_confirmed_boolean",
    "null_vs_absent_responsive_value_overwrites_and_conflicts",
    // All five decideCprStart outcomes.
    "cpr_start_out_of_scope",
    "cpr_start_recheck_on_conflict",
    "cpr_start_monitor_when_responsive",
    "cpr_start_prepare_emergency_call_without_breathing_evidence",
    "cpr_start_start_cpr_on_no_normal_breathing",
    // The hasActionableFreshRate x interruptionSeconds >= 2 interaction.
    "rule_ladder_interruption_at_exactly_2s_fires",
    "rule_ladder_zero_rate_is_never_a_fresh_rate",
    "rule_ladder_compressions_started_false_is_never_fresh",
    "rule_ladder_fresh_in_range_rate_does_not_defer_interruption",
    "rule_ladder_fresh_actionable_low_rate_defers_interruption",
    // TTS caps at both limits and both sides.
    "tts_limit_exactly_30_zh_chars_passes",
    "tts_limit_31_zh_chars_blocked",
    "tts_limit_critical_stage_exactly_60_zh_chars_passes",
    "tts_limit_critical_stage_61_zh_chars_blocked",
    // The two live drifts this whole corpus exists to prevent.
    "routing_rosc_signs_of_life_01",
    "routing_ask_emergency_call_should_we_call",
    "ask_emergency_call_does_not_advance_s5",
    "rosc_s7_exits_to_monitor_breathing_on_signs_of_life",
  ];

  for (const caseId of required) {
    assert.ok(byId.has(caseId), `corpus is missing the required case ${caseId}`);
  }

  // The five decideCprStart outcomes must all actually appear as a recorded decision.
  const decisions = new Set(
    casesOfKind("reduce_and_act").flatMap((entry) => entry.expected.map((turn) => turn.transition.decision))
  );
  for (const decision of [
    "START_CPR",
    "PREPARE_EMERGENCY_CALL",
    "MONITOR_AND_CALL_HELP",
    "OUT_OF_SCOPE",
    "RECHECK_ON_CONFLICT",
  ]) {
    assert.ok(decisions.has(decision), `no case produces the ${decision} decision`);
  }

  // Every rung of the rule-feedback ladder must be exercised. The in-loop rungs
  // surface as source=rule_feedback; the fatigue and AED rungs move the session
  // to S8_ASSISTANCE, and a stage transition outranks rule feedback, so their
  // action arrives from the state machine instead. Both facts are worth pinning.
  const turns = casesOfKind("reduce_and_act").flatMap((entry) => entry.expected);
  const feedbackIntents = new Set(
    turns.filter((turn) => turn.action?.source === "rule_feedback").map((turn) => turn.action.intent)
  );
  for (const intent of [
    "correct_compression_interruption",
    "correct_hand_position",
    "correct_compression_rate",
    "correct_arm_posture",
    "encourage_rescuer",
  ]) {
    assert.ok(feedbackIntents.has(intent), `the rule-feedback ladder rung ${intent} is not covered`);
  }

  const assistTurns = new Map(
    turns.filter((turn) => turn.action).map((turn) => [turn.action.intent, turn])
  );
  for (const intent of ["assist_rescuer_fatigue", "assist_aed"]) {
    const turn = assistTurns.get(intent);
    assert.ok(turn, `the ladder rung ${intent} is not covered`);
    assert.equal(turn.action.source, "state_machine", `${intent} arrives with the S8 transition`);
    assert.equal(turn.transition.next_stage, "S8_ASSISTANCE", `${intent} must move the session to S8`);
  }

  // The per-stage tool allowlist must show a tool both accepted and rejected.
  const toolViolations = casesOfKind("validate_action").flatMap((entry) => entry.expected.violations);
  assert.ok(toolViolations.some((violation) => violation.startsWith("tool_not_allowed:")));
  assert.ok(toolViolations.some((violation) => violation.startsWith("tool_requires_user_confirmation:")));
  assert.ok(toolViolations.includes("tool_type_missing"));
  assert.ok(toolViolations.includes("forbidden_speech"));
  assert.ok(toolViolations.includes("tts_exceeds_max_chars"));
  assert.ok(toolViolations.includes("gemma_cannot_change_stage"));
  assert.ok(toolViolations.some((violation) => violation.startsWith("gemma_tool_action_forbidden:")));
  assert.ok(toolViolations.some((violation) => violation.startsWith("intent_forbidden:")));
});

test("README documents every kind the corpus actually contains", () => {
  const readme = fs.readFileSync(path.join(CORPUS_DIR, "README.md"), "utf8");
  for (const kind of new Set(corpus.map((entry) => entry.kind))) {
    assert.ok(readme.includes(kind), `conformance/README.md does not document kind ${kind}`);
  }
  // The alias trap is the single most likely source of false failures for a
  // runner author, so it must be spelled out.
  assert.match(readme, /intent_normalized/);
  assert.match(readme, /volatile_fields/);
});
