// JS -> Swift parity corpus for the Report module (call brief, handover report,
// session log).
//
// Why this exists: `Sources/FirstAidReport` is a hand port of `src/report/*.js`,
// and hand ports of NLG/serialisation code drift on the exact characters that
// end up in a 120 dispatcher's ear. `scripts/parity/genRoutingFixtures.mjs`
// already proved the pattern for the routing layer. This script does the same
// job for the Report module: it runs the REAL `src/report/*.js` over a corpus
// of inputs and freezes the answers as a JSON fixture the Swift suite replays.
//
// The JS is the executable oracle. If /src changes, regenerate and the Swift
// suite turns red on exactly what moved.
//
// Usage:
//   node scripts/parity/genReportFixtures.mjs           # write the fixture
//   node scripts/parity/genReportFixtures.mjs --check   # fail if it is stale
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { generateCallBrief, generateCallBriefScript } from "../../src/report/callBrief.js";
import {
  generateHandoverReport,
  generateHandoverJson,
  generateHandoverText,
} from "../../src/report/handoverReportGenerator.js";
import {
  createSessionLog,
  SessionLog,
  summarizeEntries,
} from "../../src/report/sessionLog.js";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const OUT_PATH = path.join(
  REPO_ROOT,
  "ios/Packages/FirstAidCore/Tests/FirstAidReportTests/Resources/report_fixtures.json"
);

// Hermetic timestamp: every branch that would otherwise call `new Date()` in the
// corpus feeds this fixed value, so the fixture is byte-stable across runs and
// machines. Matches test/handover-narrative.test.js.
const T0 = "2026-06-05T10:00:00.000Z";
const T1 = "2026-06-05T10:01:00.000Z";
const T2 = "2026-06-05T10:02:00.000Z";
const T3 = "2026-06-05T10:03:00.000Z";
const T4 = "2026-06-05T10:04:00.000Z";
const T5 = "2026-06-05T10:05:00.000Z";
const GENERATED_AT = "2026-06-05T10:05:00.000Z";

// ---------------------------------------------------------------------------
// callBrief corpus
// ---------------------------------------------------------------------------
//
// Each case pins one branch of callBrief.js. `state` and `options` are the
// exact arguments passed to `generateCallBrief(state, options)`; `expected` is
// the full returned object (including the `script` string) recorded from the
// real implementation. The Swift port must reproduce every field.
const CALL_BRIEF_CASES = [
  // Baseline: no facts at all. Every tristate is null, both flags fire
  // (missing_location + missing_callback_number), assessment is the "nothing
  // confirmed" shape.
  {
    name: "empty_state_default_destination",
    state: {},
    options: { generatedAt: GENERATED_AT },
  },
  // Missing location vs present location: the canonical pair. present_location
  // also clears the missing_location flag and exercises the address/coordinate/
  // accuracy sentence assembly.
  {
    name: "missing_location_only",
    state: { confirmed_facts: { responsive: false, normal_breathing: false } },
    options: { generatedAt: GENERATED_AT },
  },
  {
    name: "present_location_full",
    state: {
      location: {
        address_line: "北京市朝阳区建国路88号",
        landmark: "SOHO现代城B座",
        latitude: 39.9087,
        longitude: 116.4574,
        accuracy_m: 15,
        floor: "18层",
        manual_note: "电梯左侧",
        provider: "gps",
        captured_at: T0,
      },
      confirmed_facts: { responsive: false, normal_breathing: false },
    },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  // low_accuracy_location flag fires two ways: accuracy_m > threshold (default
  // 100) AND the explicit low_accuracy:true branch. Both must surface the flag
  // and append the "定位可能不准确" script sentence.
  {
    name: "low_accuracy_by_threshold",
    state: {
      location: { address_line: "某地", latitude: 39.9, longitude: 116.4, accuracy_m: 250 },
      confirmed_facts: { responsive: false, normal_breathing: false },
    },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  {
    name: "low_accuracy_by_explicit_flag",
    state: {
      location: { address_line: "某地", latitude: 39.9, longitude: 116.4, accuracy_m: 10, low_accuracy: true },
      confirmed_facts: { responsive: false, normal_breathing: false },
    },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  // low_accuracy_threshold override: 50m is fine at default 100m but flagged at 40m.
  {
    name: "low_accuracy_custom_threshold",
    state: {
      location: { address_line: "某地", latitude: 39.9, longitude: 116.4, accuracy_m: 50 },
      confirmed_facts: { responsive: false, normal_breathing: false },
    },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234", lowAccuracyThresholdM: 40 },
  },
  // missing_callback_number flag in isolation (location present, number absent).
  {
    name: "missing_callback_number_only",
    state: {
      location: { address_line: "某地", latitude: 39.9, longitude: 116.4, accuracy_m: 10 },
      confirmed_facts: { responsive: false, normal_breathing: false },
    },
    options: { generatedAt: GENERATED_AT },
  },
  // callback number resolved from state.callback_number (the fallback chain).
  {
    name: "callback_from_state",
    state: {
      location: { address_line: "某地", latitude: 39.9, longitude: 116.4, accuracy_m: 10 },
      callback_number: "13900005678",
      confirmed_facts: { responsive: false, normal_breathing: false },
    },
    options: { generatedAt: GENERATED_AT },
  },
  // callback number resolved from tool_state.phone_number (deeper fallback).
  {
    name: "callback_from_tool_state_phone",
    state: {
      location: { address_line: "某地", latitude: 39.9, longitude: 116.4, accuracy_m: 10 },
      tool_state: { phone_number: "13700009999" },
      confirmed_facts: { responsive: false, normal_breathing: false },
    },
    options: { generatedAt: GENERATED_AT },
  },
  // adult_likely true -> "现场成人"; false -> "现场人员"; null -> "现场成人"
  // (the default branch). Pin all three.
  {
    name: "adult_likely_true",
    state: { scope: { adult_likely: true }, confirmed_facts: { responsive: false, normal_breathing: false } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  {
    name: "adult_likely_false_uses_site_person",
    state: { scope: { adult_likely: false }, confirmed_facts: { responsive: false, normal_breathing: false } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  {
    name: "adult_likely_null_defaults_site_adult",
    state: { confirmed_facts: { responsive: false, normal_breathing: false } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  // responsive true/false/null: each yields a different formatResponse token.
  {
    name: "responsive_true",
    state: { confirmed_facts: { responsive: true, normal_breathing: true } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  {
    name: "responsive_null_unknown",
    state: { confirmed_facts: { normal_breathing: false } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  // normal_breathing true/false/null + agonal interaction. agonal only surfaces
  // when normal_breathing is false (the combined "无正常呼吸，可能喘息样呼吸"
  // branch) or when normal_breathing is null (agonal alone).
  {
    name: "normal_breathing_true",
    state: { confirmed_facts: { responsive: false, normal_breathing: true } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  {
    name: "agonal_with_absent_breathing",
    state: { confirmed_facts: { responsive: false, normal_breathing: false, agonal_breathing: true } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  {
    name: "agonal_with_null_breathing",
    state: { confirmed_facts: { responsive: false, agonal_breathing: true } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  // cpr_in_progress: each of the four isCprInProgress triggers in isolation.
  {
    name: "cpr_started_flag",
    state: { cpr_state: { started: true }, confirmed_facts: { responsive: false, normal_breathing: false } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  {
    name: "cpr_started_at_string",
    state: { cpr_state: { started_at: T0 }, confirmed_facts: { responsive: false, normal_breathing: false } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  {
    name: "cpr_total_compressions_positive",
    state: { cpr_state: { total_compressions: 240 }, confirmed_facts: { responsive: false, normal_breathing: false } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  {
    name: "cpr_current_rate_positive",
    state: { cpr_state: { current_rate: 110 }, confirmed_facts: { responsive: false, normal_breathing: false } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  // suspected_cardiac_arrest true forces suspected_handling true even when CPR
  // has not started and breathing is unknown.
  {
    name: "suspected_cardiac_arrest_explicit",
    state: { confirmed_facts: { suspected_cardiac_arrest: true } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  // adult_suspected_cardiac_arrest is gated on adult_likely !== false. With
  // adult_likely:false the assessment field is false even if handling is true.
  {
    name: "adult_suspected_arrest_suppressed_by_non_adult",
    state: { scope: { adult_likely: false }, confirmed_facts: { suspected_cardiac_arrest: true } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  // destination override (non-120) and location resolved from options.location
  // (the third fallback in firstPlainObject).
  {
    name: "destination_override_and_options_location",
    state: { confirmed_facts: { responsive: false, normal_breathing: false } },
    options: {
      generatedAt: GENERATED_AT,
      destination: "119",
      location: { address_line: "消防站", latitude: 39.91, longitude: 116.46, accuracy_m: 8 },
      callback_number: "13800001234",
    },
  },
  // Location with non-integer accuracy_m exercises formatMeters' toFixed(1)
  // branch in both the brief script and the handover text formatter.
  {
    name: "non_integer_accuracy",
    state: {
      location: { address_line: "某地", latitude: 39.9, longitude: 116.4, accuracy_m: 12.5 },
      confirmed_facts: { responsive: false, normal_breathing: false },
    },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
  // Location object present but completely empty (no address/landmark/coords):
  // missing_location still fires because hasLocationDetail is false.
  {
    name: "location_object_empty",
    state: { location: {}, confirmed_facts: { responsive: false, normal_breathing: false } },
    options: { generatedAt: GENERATED_AT, callback_number: "13800001234" },
  },
];

// ---------------------------------------------------------------------------
// handoverReport corpus
// ---------------------------------------------------------------------------
//
// Each case is { name, log_input, state, options }. The generator records
// expected_json (full generateHandoverJson output) and expected_text
// (generateHandoverText output). The first case reuses the canonical
// HANDOVER_STATE/ENTRIES/OPTIONS from test/handover-narrative.test.js so the
// fixture is anchored to the same scenario the narrative tests reason about.

// Canonical scenario, verbatim from test/handover-narrative.test.js.
const HANDOVER_STATE = Object.freeze({
  session_id: "sess_test_handover",
  current_stage: "S9_HANDOVER",
  confirmed_facts: {
    responsive: false,
    normal_breathing: false,
    agonal_breathing: true,
    suspected_cardiac_arrest: true,
  },
  cpr_state: {
    started_at: "2026-06-05T10:00:00.000Z",
    total_compressions: 240,
    average_rate: 112,
    quality_score: 88,
  },
  tool_state: {
    emergency_call_status: "started",
    gps_attached: true,
    recording_status: "recording",
    aed_status: "现场有 AED 事件",
    video_shared: true,
  },
});
const HANDOVER_ENTRIES = Object.freeze([
  {
    timestamp: "2026-06-05T10:01:00.000Z",
    category: "event",
    stage: "S7_CPR_LOOP",
    payload: { raw_event: { cpr_quality: { interruption_seconds: 8 } } },
  },
  {
    timestamp: "2026-06-05T10:02:00.000Z",
    category: "event",
    stage: "S7_CPR_LOOP",
    payload: { raw_event: { cpr_quality: { interruption_seconds: 5 } } },
  },
]);
const HANDOVER_OPTIONS = Object.freeze({ generatedAt: "2026-06-05T10:05:00.000Z" });

const HANDOVER_REPORT_CASES = [
  {
    name: "canonical_handover_narrative_scenario",
    log_input: { entries: HANDOVER_ENTRIES },
    state: HANDOVER_STATE,
    options: HANDOVER_OPTIONS,
  },
  // Empty entries: every inference falls back to null/未知, timeline is [].
  {
    name: "empty_entries",
    log_input: { entries: [] },
    state: { session_id: "sess_empty", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // Array-form log_input (entries passed directly, not wrapped).
  {
    name: "log_input_as_array",
    log_input: [
      {
        timestamp: T1,
        category: "event",
        stage: "S7_CPR_LOOP",
        payload: { raw_event: { cpr_quality: { interruption_seconds: 3 } } },
      },
    ],
    state: { session_id: "sess_array", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // cpr_quality samples: rate + score averaging via averageNumber (rounds mean).
  // Two samples (rate 100 score 80) + (rate 120 score 90) -> avg_rate 110,
  // avg_score 85. cpr_state has no average_rate/quality_score so the inference
  // path runs.
  {
    name: "cpr_quality_averaging",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "event",
          stage: "S7_CPR_LOOP",
          payload: { raw_event: { cpr_quality: { compression_rate: 100, quality_score: 80 } } },
        },
        {
          timestamp: T2,
          category: "event",
          stage: "S7_CPR_LOOP",
          payload: { raw_event: { cpr_quality: { compression_rate: 120, quality_score: 90 } } },
        },
      ],
    },
    state: { session_id: "sess_quality", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // compression_rate_bpm alias path (the other key name collectQualitySamples
  // accepts).
  {
    name: "cpr_quality_bpm_alias",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "event",
          stage: "S7_CPR_LOOP",
          payload: { raw_event: { cpr_quality: { compression_rate_bpm: 105, quality_score: 70 } } },
        },
      ],
    },
    state: { session_id: "sess_bpm", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // total_compressions estimated from the latest cpr_quality sample when
  // cpr_state.total_compressions is absent.
  {
    name: "total_compressions_estimated_from_entries",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "event",
          stage: "S7_CPR_LOOP",
          payload: { raw_event: { cpr_quality: { total_compressions: 100 } } },
        },
        {
          timestamp: T2,
          category: "event",
          stage: "S7_CPR_LOOP",
          payload: { raw_event: { cpr_quality: { total_compressions: 130 } } },
        },
      ],
    },
    state: { session_id: "sess_est", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // correction.* intents (both the prefix branch and the explicit list branch)
  // plus correction.interruption log_event. Also exercises the
  // action.log_event.detail fallback in collectCorrections.
  {
    name: "corrections_interruption_intents",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "action",
          stage: "S7_CPR_LOOP",
          payload: { action: { intent: "correct_hand_position", log_event: { detail: "手位置偏移" } } },
        },
        {
          timestamp: T2,
          category: "log_event",
          stage: "S7_CPR_LOOP",
          payload: { raw_log_event: { type: "correction.interruption", detail: "interruption" } },
        },
        {
          timestamp: T3,
          category: "action",
          stage: "S7_CPR_LOOP",
          payload: { action: { intent: "correct_compression_rate" } },
        },
      ],
    },
    state: { session_id: "sess_corr", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // AED status detected from an entry whose intent contains "aed"
  // (case-insensitive). Without such an entry, status is 未知.
  {
    name: "aed_status_detected_from_entry",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "event",
          stage: "S8_ASSISTANCE",
          payload: { raw_event: { user_input: { intent: "aed_available" } } },
        },
      ],
    },
    state: { session_id: "sess_aed", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // AED status from an entry whose event_type (not intent) contains "AED",
  // proving the case-insensitive includes() on either field.
  {
    name: "aed_status_from_event_type",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "event",
          stage: "S8_ASSISTANCE",
          payload: { raw_event: { event_type: "AED_ARRIVED" } },
        },
      ],
    },
    state: { session_id: "sess_aed2", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // rescuer_state fatigue/emotion inference is last-wins: the LATER entry wins
  // even if an earlier entry had a value. Here T1 says tired, T3 says exhausted
  // -> exhausted.
  {
    name: "rescuer_state_last_wins",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "event",
          stage: "S7_CPR_LOOP",
          payload: { raw_event: { rescuer_state: { fatigue_level: "tired", emotion: "calm" } } },
        },
        {
          timestamp: T3,
          category: "event",
          stage: "S7_CPR_LOOP",
          payload: { raw_event: { rescuer_state: { fatigue_level: "exhausted", emotion: "anxious" } } },
        },
      ],
    },
    state: { session_id: "sess_rescuer", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // emergency_call_status inferred from tool_actions on an action entry
  // (single object form, not array).
  {
    name: "emergency_call_status_from_tool_action",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "action",
          stage: "S5_CALL_EMERGENCY",
          payload: { action: { tool_actions: { type: "emergency_call" } } },
        },
      ],
    },
    state: { session_id: "sess_call", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // emergency_call_status inferred from tool_action (singular) array form with
  // mock_emergency_call.
  {
    name: "emergency_call_status_mock_array",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "action",
          stage: "S5_CALL_EMERGENCY",
          payload: { action: { tool_action: [{ type: "mock_emergency_call" }] } },
        },
      ],
    },
    state: { session_id: "sess_mock", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // video_status branches: video_shared true -> "已获用户确认并分享";
  // recording_status "recording" -> "已本地保存，等待用户确认分享";
  // recording_status "saved" -> same; neither -> 未知.
  {
    name: "video_shared_true",
    log_input: { entries: [] },
    state: { session_id: "sess_v1", current_stage: "S9_HANDOVER", tool_state: { video_shared: true } },
    options: { generatedAt: GENERATED_AT },
  },
  {
    name: "video_recording_status_saved",
    log_input: { entries: [] },
    state: { session_id: "sess_v2", current_stage: "S9_HANDOVER", tool_state: { recording_status: "saved" } },
    options: { generatedAt: GENERATED_AT },
  },
  {
    name: "video_unknown",
    log_input: { entries: [] },
    state: { session_id: "sess_v3", current_stage: "S9_HANDOVER", tool_state: {} },
    options: { generatedAt: GENERATED_AT },
  },
  // initial_assessment_time inference: scans entries for the first whose
  // event_type / action.intent / log_event.type / detail is one of
  // patient_unresponsive / normal_breathing_absent /
  // state_suspected_arrest_handling.
  {
    name: "initial_assessment_time_inferred",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "event",
          stage: "S2_CHECK_RESPONSE",
          payload: { raw_event: { event_type: "patient_unresponsive" } },
        },
        {
          timestamp: T2,
          category: "event",
          stage: "S3_CHECK_BREATHING",
          payload: { raw_event: { event_type: "normal_breathing_absent" } },
        },
      ],
    },
    state: { session_id: "sess_iat", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // cpr_started_at inference from a log_event with type "start_cpr_loop" (one
  // of the three trigger values) when cpr_state.started_at is absent.
  {
    name: "cpr_started_at_inferred_from_log_event",
    log_input: {
      entries: [
        {
          timestamp: T2,
          category: "log_event",
          stage: "S7_CPR_LOOP",
          payload: { raw_log_event: { type: "start_cpr_loop", detail: "loop" } },
        },
      ],
    },
    state: { session_id: "sess_cpr", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // session_id inferred from an entry when state.session_id is absent.
  {
    name: "session_id_inferred",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "event",
          stage: "S7_CPR_LOOP",
          session_id: "sess_from_entry",
          payload: { raw_event: { event_type: "noop" } },
        },
      ],
    },
    state: { current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
  // patient_id override via options.patientId.
  {
    name: "patient_id_override",
    log_input: { entries: [] },
    state: { session_id: "sess_p", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT, patientId: "pat_42" },
  },
  // Low-accuracy location surfaces in handover text via the flags array
  // passed to formatLocation.
  {
    name: "handover_low_accuracy_location",
    log_input: { entries: [] },
    state: {
      session_id: "sess_loc",
      current_stage: "S9_HANDOVER",
      location: { address_line: "某地", latitude: 39.9, longitude: 116.4, accuracy_m: 300 },
      confirmed_facts: { responsive: false, normal_breathing: false },
    },
    options: { generatedAt: GENERATED_AT },
  },
  // Interruption detected via the cpr_quality.interruption_seconds branch AND
  // the log_event type "correction.interruption" branch in the same session:
  // both surface in the interruptions array, with seconds:null on the latter.
  {
    name: "interruption_both_branches",
    log_input: {
      entries: [
        {
          timestamp: T1,
          category: "event",
          stage: "S7_CPR_LOOP",
          payload: { raw_event: { cpr_quality: { interruption_seconds: 7 } } },
        },
        {
          timestamp: T2,
          category: "log_event",
          stage: "S7_CPR_LOOP",
          payload: { raw_log_event: { type: "correction.interruption", detail: "interruption" } },
        },
      ],
    },
    state: { session_id: "sess_int", current_stage: "S9_HANDOVER" },
    options: { generatedAt: GENERATED_AT },
  },
];

// ---------------------------------------------------------------------------
// sessionLog corpus
// ---------------------------------------------------------------------------
//
// Each case is a sequence of `steps` -- calls to recordEvent/recordState/
// recordAction/recordLogEvent -- plus the SessionLog constructor options.
// The generator replays the steps and freezes the final toJSON() output. The
// Swift port must reproduce every log_id (log_0001 zero-padding), every
// sequence_id, and the summary counts.

const SESSION_LOG_CASES = [
  {
    name: "empty_log",
    options: { sessionId: "sess_empty", startedAt: T0, now: () => T0 },
    steps: [],
  },
  {
    name: "single_event",
    options: { sessionId: "sess_one", startedAt: T0, now: () => T0 },
    steps: [
      { method: "recordEvent", args: [{ event_type: "patient_unresponsive", timestamp: T1 }, { current_stage: "S2_CHECK_RESPONSE" }] },
    ],
  },
  // recordAction with action.log_event triggers an automatic recordLogEvent,
  // producing two entries (action + log_event) from one call. The log_event
  // inherits the action's related_action_id.
  {
    name: "action_with_log_event_auto_appended",
    options: { sessionId: "sess_auto", startedAt: T0, now: () => T0 },
    steps: [
      { method: "recordAction", args: [{ action_id: "a1", intent: "start_cpr_guidance", log_event: { type: "cpr_started", detail: "loop" } }, { current_stage: "S7_CPR_LOOP" }] },
    ],
  },
  // recordAction WITHOUT log_event produces a single action entry.
  {
    name: "action_without_log_event",
    options: { sessionId: "sess_act", startedAt: T0, now: () => T0 },
    steps: [
      { method: "recordAction", args: [{ action_id: "a2", intent: "continue_cpr" }, { current_stage: "S7_CPR_LOOP" }] },
    ],
  },
  // recordState snapshots confirmed_facts / tool_state / cpr_state /
  // dialogue_state; state_count increments.
  {
    name: "record_state_snapshot",
    options: { sessionId: "sess_state", startedAt: T0, now: () => T0 },
    steps: [
      { method: "recordState", args: [{ current_stage: "S7_CPR_LOOP", confirmed_facts: { responsive: false }, cpr_state: { started: true } }, { event_id: "e1" }] },
    ],
  },
  // recordLogEvent explicit (not via recordAction).
  {
    name: "explicit_log_event",
    options: { sessionId: "sess_le", startedAt: T0, now: () => T0 },
    steps: [
      { method: "recordLogEvent", args: [{ type: "correction.interruption", detail: "interruption" }, { current_stage: "S7_CPR_LOOP" }] },
    ],
  },
  // Full sequence exercising the summary counters (event/action/log_event/state)
  // and first_event_at / last_event_at / last_stage inference.
  {
    name: "mixed_sequence_summary",
    options: { sessionId: "sess_mix", startedAt: T0, now: () => T0 },
    steps: [
      { method: "recordEvent", args: [{ event_type: "patient_unresponsive", timestamp: T1 }, { current_stage: "S2_CHECK_RESPONSE" }] },
      { method: "recordState", args: [{ current_stage: "S3_CHECK_BREATHING", confirmed_facts: { responsive: false } }, {}] },
      { method: "recordEvent", args: [{ event_type: "normal_breathing_absent", timestamp: T2 }, { current_stage: "S3_CHECK_BREATHING" }] },
      { method: "recordAction", args: [{ action_id: "a1", intent: "start_cpr_guidance" }, { current_stage: "S7_CPR_LOOP" }] },
      { method: "recordLogEvent", args: [{ type: "cpr_quality_sample", detail: "rate_110" }, { current_stage: "S7_CPR_LOOP" }] },
    ],
  },
  // Zero-padding: the first entry is log_0001, the tenth is log_0010. A 12-step
  // sequence pins both the 4-digit pad and the carry into the 5th digit on the
  // 10000th entry would be impractical to run, but log_0010 is enough to catch
  // a padStart(4) vs padStart(3) regression.
  {
    name: "zero_padding_tenth_entry",
    options: { sessionId: "sess_pad", startedAt: T0, now: () => T0 },
    steps: Array.from({ length: 10 }, (_, i) => ({
      method: "recordEvent",
      args: [{ event_type: "tick", timestamp: `2026-06-05T10:0${i}m:00.000Z`.replace("0m", String(i).padStart(2, "0")) }, { current_stage: "S7_CPR_LOOP" }],
    })),
  },
  // now() fallback: when no explicit timestamp is passed to recordEvent, the
  // SessionLog's now() is used. Pin the default-timestamp path so the Swift
  // port's clock injection is exercised.
  {
    name: "default_timestamp_from_now",
    options: { sessionId: "sess_now", startedAt: T0, now: () => T3 },
    steps: [
      { method: "recordEvent", args: [{ event_type: "no_ts" }, { current_stage: "S2_CHECK_RESPONSE" }] },
    ],
  },
  // startedAt defaults to now() when not provided; updatedAt tracks the last
  // appended timestamp.
  {
    name: "started_at_defaults_to_now",
    options: { sessionId: "sess_sd", now: () => T0 },
    steps: [
      { method: "recordEvent", args: [{ event_type: "first", timestamp: T2 }, { current_stage: "S2_CHECK_RESPONSE" }] },
    ],
  },
];

// ---------------------------------------------------------------------------
// Serialisation
// ---------------------------------------------------------------------------

function callBriefFixture({ name, state, options }) {
  const brief = generateCallBrief(state, options);
  return { name, state, options, expected: brief };
}

function handoverFixture({ name, log_input, state, options }) {
  const entries = Array.isArray(log_input) ? log_input : (log_input?.entries ?? []);
  const json = generateHandoverJson(entries, state, options);
  const text = generateHandoverText(json);
  return { name, log_input, state, options, expected_json: json, expected_text: text };
}

function replaySessionSteps(options, steps) {
  // Each step is { method, args }. `now` and `startedAt` are functions/strings
  // in the corpus; clone them through so the SessionLog is constructed fresh
  // per replay (the SessionLog mutates its internal state).
  const ctorOpts = { ...options };
  const log = createSessionLog(ctorOpts);
  for (const step of steps) {
    log[step.method](...step.args);
  }
  return log.toJSON();
}

function sessionLogFixture({ name, options, steps }) {
  // Serialise the steps so the fixture is plain JSON: `now` is a function in
  // the corpus, so replace it with the string it returns. The Swift side
  // re-injects a fixed clock from the recorded value.
  const nowString = typeof options.now === "function" ? options.now() : (options.now ?? null);
  const serialisableOptions = { ...options, now: nowString };
  const expected = replaySessionSteps(options, steps);
  return { name, options: serialisableOptions, steps, expected_json: expected };
}

function build() {
  const callBriefCases = CALL_BRIEF_CASES.map(callBriefFixture);
  const handoverCases = HANDOVER_REPORT_CASES.map(handoverFixture);
  const sessionLogCases = SESSION_LOG_CASES.map(sessionLogFixture);

  return {
    generator: "scripts/parity/genReportFixtures.mjs",
    note: "Generated from src/report/*.js. Do not hand-edit; regenerate instead.",
    generated_at: GENERATED_AT,
    call_brief_cases: callBriefCases,
    handover_report_cases: handoverCases,
    session_log_cases: sessionLogCases,
  };
}

const fixture = build();
const json = JSON.stringify(fixture, null, 2) + "\n";

if (process.argv.includes("--check")) {
  const current = fs.existsSync(OUT_PATH) ? fs.readFileSync(OUT_PATH, "utf8") : "";
  if (current !== json) {
    console.error(`stale: ${path.relative(REPO_ROOT, OUT_PATH)} does not match src/report/*.js`);
    console.error("run: node scripts/parity/genReportFixtures.mjs");
    process.exit(1);
  }
  console.log("report fixtures are current");
  process.exit(0);
}

fs.mkdirSync(path.dirname(OUT_PATH), { recursive: true });
fs.writeFileSync(OUT_PATH, json);
console.log(
  `wrote ${path.relative(REPO_ROOT, OUT_PATH)}: ` +
    `${fixture.call_brief_cases.length} call_brief, ` +
    `${fixture.handover_report_cases.length} handover_report, ` +
    `${fixture.session_log_cases.length} session_log`
);
