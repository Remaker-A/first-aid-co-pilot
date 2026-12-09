// Generates the vision-math parity corpus consumed by FirstAidVisionMathTests.
//
// Why this exists: `src/vision/cprMetrics.js` is the source of truth for CPR
// metrics, and the Swift port in ios/Packages/FirstAidCore/Sources/FirstAidVisionMath
// is a hand translation of 667 lines of stateful floating-point signal processing.
// Eyeballing that is not verification. This script drives the REAL JS module -- not
// a transcription of it -- over deterministic landmark sequences and records both
// the per-frame inputs and the per-frame outputs, so the Swift suite can replay the
// exact same frames and diff to 1e-9.
//
// Everything here must stay deterministic: no Date.now(), no Math.random(), no
// wall-clock timestamps. A fixture that changes between runs cannot fail
// informatively.
//
// Usage: node scripts/parity/genVisionMathFixtures.mjs
//        node scripts/parity/genVisionMathFixtures.mjs --check   (verify, do not write)
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  DEFAULT_CPR_METRICS_OPTIONS,
  createCprMetricsTracker,
} from "../../src/vision/cprMetrics.js";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const OUT_PATH = path.join(
  REPO_ROOT,
  "ios/Packages/FirstAidCore/Tests/FirstAidVisionMathTests/Resources/vision_fixtures.json"
);

const L = { LS: 11, RS: 12, LE: 13, RE: 14, LW: 15, RW: 16, LH: 23, RH: 24 };

function pt(x, y, visibility = 1) {
  return { x, y, visibility };
}

/**
 * Sparse 25-slot landmark array, matching the `makeLandmarks` helper in
 * test/vision-cpr-metrics.test.js. Holes stay null so `landmarkPoint` takes its
 * missing-landmark branch exactly as it would on a real detector dropout.
 */
function makeLandmarks({ ls, rs, le, re, lw, rw, lh, rh }) {
  const arr = new Array(25).fill(null);
  arr[L.LS] = ls ?? null;
  arr[L.RS] = rs ?? null;
  arr[L.LE] = le ?? null;
  arr[L.RE] = re ?? null;
  arr[L.LW] = lw ?? null;
  arr[L.RW] = rw ?? null;
  arr[L.LH] = lh ?? null;
  arr[L.RH] = rh ?? null;
  return arr;
}

/** Kneeling rescuer over a patient, arms straight, wrists at `wristX/wristY`. */
function rescuer({ dx = 0, dy = 0, wristX = 0.5, wristY = 0.45, visibility = 1, elbowDy = 0.1 } = {}) {
  const p = (x, y) => pt(x + dx, y + dy, visibility);
  return makeLandmarks({
    ls: p(0.4, 0.3),
    rs: p(0.6, 0.3),
    le: p(0.4, 0.3 + elbowDy),
    re: p(0.6, 0.3 + elbowDy),
    lw: p(wristX, wristY),
    rw: p(wristX, wristY),
    lh: p(0.4, 0.7),
    rh: p(0.6, 0.7),
  });
}

/**
 * Serialises a landmark array to the {index: point} map the Swift `PoseFrame`
 * takes. Nulls are dropped rather than encoded, which is the same information: a
 * missing key and a null slot both mean "no landmark".
 */
function landmarksToMap(arr) {
  const out = {};
  for (let i = 0; i < arr.length; i += 1) {
    const p = arr[i];
    if (!p) continue;
    out[String(i)] = { x: p.x, y: p.y, visibility: p.visibility ?? 1 };
  }
  return out;
}

const cases = [];

/**
 * Runs one scenario through a fresh tracker and records every frame.
 *
 * `frames` is an array of { landmarks, t }. Options are recorded as the caller's
 * overrides only; the Swift side starts from its own defaults and applies them, so
 * a divergence in a default value fails here rather than being papered over.
 */
function record(name, description, options, frames) {
  const tracker = createCprMetricsTracker(options);
  const recorded = frames.map(({ landmarks, t }) => ({
    t,
    landmarks: landmarksToMap(landmarks),
    output: tracker.update(landmarks, t),
  }));
  cases.push({ name, description, options, frames: recorded });
}

// ---------------------------------------------------------------------------
// Synthetic compressions at known rates.
//
// A pure sine at the target bpm is the cleanest possible input to the zero-cross
// detector; if the Swift EMA baseline or sign logic diverges by even one frame,
// the recorded cycle timestamps and therefore compression_rate will differ.
// 50fps over 6 s is 300 frames per rate -- long enough for the 4 s rate window to
// fill and then slide.
// ---------------------------------------------------------------------------
for (const bpm of [80, 100, 110, 120, 140]) {
  const fps = 50;
  const durationSec = 6;
  const frames = [];
  for (let i = 0; i <= fps * durationSec; i += 1) {
    const tSec = i / fps;
    const y = 0.45 + 0.05 * Math.sin(2 * Math.PI * (bpm / 60) * tSec);
    frames.push({ landmarks: rescuer({ wristY: y }), t: tSec * 1000 });
  }
  record(
    `compressions_${bpm}bpm`,
    `Sine wrist signal at ${bpm} bpm, 50fps for 6s.`,
    {},
    frames
  );
}

// Non-integer frame interval: 33.333... ms exercises the float timestamp path,
// where an Int-typed port would truncate and drift ~10ms per second.
{
  const fps = 30;
  const bpm = 110;
  const frames = [];
  for (let i = 0; i <= fps * 6; i += 1) {
    const t = (i * 1000) / fps;
    const tSec = t / 1000;
    const y = 0.45 + 0.05 * Math.sin(2 * Math.PI * (bpm / 60) * tSec);
    frames.push({ landmarks: rescuer({ wristY: y }), t });
  }
  record(
    "compressions_110bpm_30fps_fractional_ms",
    "110 bpm at 30fps, so timestamps are non-integer milliseconds.",
    {},
    frames
  );
}

// ---------------------------------------------------------------------------
// Hand-position offsets, each held long enough to be classified on every frame.
// wristY 0.45 sits inside the chest band (top 0.34, bottom 0.54 for this torso).
// ---------------------------------------------------------------------------
{
  const offsets = [
    ["center", 0.5, 0.45],
    ["left_offset", 0.35, 0.45],
    ["right_offset", 0.65, 0.45],
    ["too_high", 0.5, 0.32],
    ["too_low", 0.5, 0.6],
    // Just inside / just outside the x tolerance: xTol = 0.35 * 0.2 = 0.07, so
    // 0.569 is centre and 0.571 is offset. Pins the comparison boundary.
    ["x_tolerance_inside", 0.569, 0.45],
    ["x_tolerance_outside", 0.571, 0.45],
  ];
  for (const [label, wristX, wristY] of offsets) {
    const frames = [];
    for (let i = 0; i < 12; i += 1) {
      frames.push({ landmarks: rescuer({ wristX, wristY }), t: i * 100 });
    }
    record(`hand_${label}`, `Wrist held at (${wristX}, ${wristY}).`, {}, frames);
  }
}

// mirrorX flips the same physical offset to the opposite wire value.
{
  const frames = [];
  for (let i = 0; i < 12; i += 1) {
    frames.push({ landmarks: rescuer({ wristX: 0.65, wristY: 0.45 }), t: i * 100 });
  }
  record("hand_right_mirrored", "Right offset seen through a mirrored preview.", { mirrorX: true }, frames);
}

// ---------------------------------------------------------------------------
// Bent arms. elbowDy 0.2 with wrists at the midline puts the elbow angle well
// under 155 deg; the straight case keeps shoulder/elbow/wrist near-collinear.
// ---------------------------------------------------------------------------
{
  const bent = [];
  for (let i = 0; i < 10; i += 1) {
    bent.push({
      landmarks: makeLandmarks({
        ls: pt(0.4, 0.3), rs: pt(0.6, 0.3),
        le: pt(0.4, 0.5), re: pt(0.6, 0.5),
        lw: pt(0.5, 0.5), rw: pt(0.5, 0.5),
        lh: pt(0.4, 0.7), rh: pt(0.6, 0.7),
      }),
      t: i * 100,
    });
  }
  record("arm_bent", "Elbows flared, wrists pulled to the midline.", {}, bent);

  const straight = [];
  for (let i = 0; i < 10; i += 1) {
    straight.push({
      landmarks: makeLandmarks({
        ls: pt(0.4, 0.3), rs: pt(0.6, 0.3),
        le: pt(0.45, 0.4), re: pt(0.55, 0.4),
        lw: pt(0.5, 0.5), rw: pt(0.5, 0.5),
        lh: pt(0.4, 0.7), rh: pt(0.6, 0.7),
      }),
      t: i * 100,
    });
  }
  record("arm_straight", "Shoulder-elbow-wrist near collinear.", {}, straight);

  // One arm bent, one straight: exercises the "either arm bent wins" rule.
  const mixed = [];
  for (let i = 0; i < 10; i += 1) {
    mixed.push({
      landmarks: makeLandmarks({
        ls: pt(0.4, 0.3), rs: pt(0.6, 0.3),
        le: pt(0.45, 0.4), re: pt(0.6, 0.5),
        lw: pt(0.5, 0.5), rw: pt(0.5, 0.5),
        lh: pt(0.4, 0.7), rh: pt(0.6, 0.7),
      }),
      t: i * 100,
    });
  }
  record("arm_one_bent_one_straight", "Left arm straight, right arm bent.", {}, mixed);

  // Elbows missing entirely: arm_straight must be null, not false.
  const noElbows = [];
  for (let i = 0; i < 6; i += 1) {
    noElbows.push({
      landmarks: makeLandmarks({
        ls: pt(0.4, 0.3), rs: pt(0.6, 0.3),
        lw: pt(0.5, 0.45), rw: pt(0.5, 0.45),
        lh: pt(0.4, 0.7), rh: pt(0.6, 0.7),
      }),
      t: i * 100,
    });
  }
  record("arm_elbows_missing", "No elbow landmarks; posture is unknown, not bent.", {}, noElbows);
}

// ---------------------------------------------------------------------------
// A 3-second interruption in the middle of otherwise good CPR.
// ---------------------------------------------------------------------------
{
  const fps = 50;
  const step = 1 / fps;
  const bpm = 110;
  const frames = [];
  let tSec = 0;
  for (; tSec < 3; tSec += step) {
    const y = 0.45 + 0.05 * Math.sin(2 * Math.PI * (bpm / 60) * tSec);
    frames.push({ landmarks: rescuer({ wristY: y }), t: tSec * 1000 });
  }
  const pauseUntil = tSec + 3;
  for (; tSec < pauseUntil; tSec += step) {
    frames.push({ landmarks: rescuer({ wristY: 0.45 }), t: tSec * 1000 });
  }
  const resumeUntil = tSec + 2;
  for (; tSec < resumeUntil; tSec += step) {
    const y = 0.45 + 0.05 * Math.sin(2 * Math.PI * (bpm / 60) * tSec);
    frames.push({ landmarks: rescuer({ wristY: y }), t: tSec * 1000 });
  }
  record(
    "interruption_3s",
    "3s of 110 bpm, 3s frozen wrist, then compressions resume.",
    {},
    frames
  );
}

// Sparse but genuinely moving wrist: 1 Hz alternation is far below the rate band,
// yet must NOT read as an interruption.
{
  const frames = [];
  for (let i = 0; i <= 8; i += 1) {
    const y = i % 2 === 0 ? 0.42 : 0.49;
    frames.push({ landmarks: rescuer({ wristY: y }), t: i * 1000 });
  }
  record("sparse_motion_not_interruption", "1 Hz wrist alternation over 8s.", {}, frames);
}

// Sub-threshold tremor. Peak-to-peak 0.004 is below motionAmplitude 0.006, so the
// amplitude gate never fires -- yet the alternation still crosses the slow EMA
// baseline every other frame, so the CYCLE detector counts each wobble as a
// compression and refreshes lastMotionAt itself. The recorded result is 30 phantom
// compressions and zero interruption. The amplitude gate is therefore a floor on
// "still moving", not a filter on what counts as a compression. Pinned because a
// port that reordered those two updates would diverge here and nowhere else.
{
  const frames = [];
  for (let i = 0; i <= 60; i += 1) {
    const y = 0.45 + (i % 2 === 0 ? 0.002 : -0.002);
    frames.push({ landmarks: rescuer({ wristY: y }), t: i * 100 });
  }
  record(
    "subthreshold_tremor_counts_as_compressions",
    "Wrist jitter below motionAmplitude still trips the zero-cross detector.",
    {},
    frames
  );
}

// ---------------------------------------------------------------------------
// Low-visibility gating.
// ---------------------------------------------------------------------------
{
  const frames = [];
  for (let i = 0; i < 8; i += 1) {
    frames.push({ landmarks: rescuer({ wristY: 0.45, visibility: 0.2 }), t: i * 100 });
  }
  record("low_visibility_gated", "All joints at visibility 0.2, below minConfidence.", {}, frames);
}

// Visibility exactly at the 0.5 gate: `confidence < minConfidence` is strict, so
// 0.5 passes. An inverted comparison in the port shows up here and nowhere else.
{
  const frames = [];
  for (let i = 0; i < 8; i += 1) {
    frames.push({ landmarks: rescuer({ wristY: 0.45, visibility: 0.5 }), t: i * 100 });
  }
  record("visibility_exactly_at_gate", "Visibility 0.5 == minConfidence; must not gate.", {}, frames);
}

// Good frames, then a visibility dropout, then recovery. The gated stretch must
// not advance any window, so the rate on recovery reflects the pre-dropout cycles.
{
  const fps = 50;
  const bpm = 110;
  const frames = [];
  for (let i = 0; i <= fps * 5; i += 1) {
    const tSec = i / fps;
    const y = 0.45 + 0.05 * Math.sin(2 * Math.PI * (bpm / 60) * tSec);
    const visibility = tSec >= 2 && tSec < 3 ? 0.2 : 1;
    frames.push({ landmarks: rescuer({ wristY: y, visibility }), t: tSec * 1000 });
  }
  record("visibility_dropout_midway", "1s visibility dropout during steady CPR.", {}, frames);
}

// Partial coverage: three joints absent gives pose_coverage 5/8 = 0.625 while
// confidence over the surviving five stays 1.
{
  const frames = [];
  for (let i = 0; i < 6; i += 1) {
    const arr = rescuer({ wristY: 0.45 });
    arr[L.LE] = null;
    arr[L.RE] = null;
    arr[L.RW] = null;
    frames.push({ landmarks: arr, t: i * 250 });
  }
  record("partial_coverage", "Both elbows and the right wrist missing.", {}, frames);
}

// ---------------------------------------------------------------------------
// Readiness / frame stability.
// ---------------------------------------------------------------------------
{
  const frames = [];
  for (const t of [0, 250, 500, 750, 1000]) {
    frames.push({ landmarks: rescuer({ wristY: 0.45 }), t });
  }
  record("readiness_stable", "Motionless, fully covered torso over 1s.", {}, frames);
}

{
  const frames = [];
  const offsets = [0, 0.12, -0.12, 0.12, 0, -0.12];
  offsets.forEach((dx, i) => {
    frames.push({ landmarks: rescuer({ dx, wristY: 0.45 }), t: i * 250 });
  });
  record("readiness_horizontal_jitter", "Torso swinging horizontally; camera unstable.", {}, frames);
}

// Vertical body travel is normal CPR motion and must NOT hurt stability.
{
  const frames = [];
  for (let i = 0; i < 14; i += 1) {
    const dy = i % 2 === 0 ? 0.08 : -0.06;
    frames.push({ landmarks: rescuer({ dy, wristY: 0.45 + dy }), t: i * 100 });
  }
  record("readiness_vertical_motion_ok", "Rescuer bobbing vertically at a fixed camera.", {}, frames);
}

// Scale jitter: the rescuer appearing to zoom in and out.
{
  const frames = [];
  for (let i = 0; i < 10; i += 1) {
    const spread = i % 2 === 0 ? 0.1 : 0.18;
    frames.push({
      landmarks: makeLandmarks({
        ls: pt(0.5 - spread, 0.3), rs: pt(0.5 + spread, 0.3),
        le: pt(0.5 - spread, 0.4), re: pt(0.5 + spread, 0.4),
        lw: pt(0.5, 0.45), rw: pt(0.5, 0.45),
        lh: pt(0.5 - spread, 0.7), rh: pt(0.5 + spread, 0.7),
      }),
      t: i * 100,
    });
  }
  record("readiness_scale_jitter", "Shoulder width oscillating; apparent zoom.", {}, frames);
}

// Torso missing (no hips): anchor is null every frame, so stability stays 0.
{
  const frames = [];
  for (let i = 0; i < 6; i += 1) {
    frames.push({
      landmarks: makeLandmarks({
        ls: pt(0.4, 0.3), rs: pt(0.6, 0.3),
        le: pt(0.4, 0.4), re: pt(0.6, 0.4),
        lw: pt(0.5, 0.45), rw: pt(0.5, 0.45),
      }),
      t: i * 200,
    });
  }
  record("no_hips_no_anchor", "Hips out of frame; no stability anchor.", {}, frames);
}

// ---------------------------------------------------------------------------
// Calibrated hand reference.
// ---------------------------------------------------------------------------
{
  const frames = [];
  for (let i = 0; i < 15; i += 1) {
    frames.push({ landmarks: rescuer({ wristX: 0.5, wristY: 0.64 }), t: i * 100 });
  }
  record(
    "calibrated_center",
    "Press point held steady; calibration latches and reports center.",
    { handPositionReference: "calibrated" },
    frames
  );
}

{
  const frames = [];
  for (let i = 0; i < 15; i += 1) {
    frames.push({ landmarks: rescuer({ wristX: 0.5, wristY: 0.64 }), t: i * 100 });
  }
  frames.push({ landmarks: rescuer({ wristX: 0.72, wristY: 0.64 }), t: 1600 });
  frames.push({ landmarks: rescuer({ wristX: 0.28, wristY: 0.64 }), t: 1700 });
  frames.push({ landmarks: rescuer({ wristX: 0.5, wristY: 0.82 }), t: 1800 });
  frames.push({ landmarks: rescuer({ wristX: 0.5, wristY: 0.46 }), t: 1900 });
  record(
    "calibrated_drift",
    "Calibrate, then drift right, left, low and high.",
    { handPositionReference: "calibrated" },
    frames
  );
}

// Calibration never completes: only 4 samples arrive, below handReferenceMinSamples.
{
  const frames = [];
  for (let i = 0; i < 4; i += 1) {
    frames.push({ landmarks: rescuer({ wristX: 0.5, wristY: 0.64 }), t: i * 100 });
  }
  record(
    "calibrated_never_latches",
    "Too few samples to latch a reference; basis stays the torso proxy.",
    { handPositionReference: "calibrated" },
    frames
  );
}

// ---------------------------------------------------------------------------
// Rate-band rejection: 40 bpm and 200 bpm are outside minRateBpm/maxRateBpm, so
// compression_rate must be null even though cycles are plainly being detected.
// ---------------------------------------------------------------------------
for (const bpm of [40, 200]) {
  const fps = 60;
  const frames = [];
  for (let i = 0; i <= fps * 6; i += 1) {
    const tSec = i / fps;
    const y = 0.45 + 0.05 * Math.sin(2 * Math.PI * (bpm / 60) * tSec);
    frames.push({ landmarks: rescuer({ wristY: y }), t: tSec * 1000 });
  }
  record(
    `rate_out_of_band_${bpm}bpm`,
    `${bpm} bpm is outside the plausible band; rate must be null.`,
    {},
    frames
  );
}

// Rate acceleration: 90 bpm then 130 bpm. current_rate should track the change
// ahead of average_rate, which is the entire reason recentRateCycles exists.
{
  const fps = 50;
  const step = 1 / fps;
  const frames = [];
  let tSec = 0;
  let phase = 0;
  for (; tSec < 4; tSec += step) {
    phase += 2 * Math.PI * (90 / 60) * step;
    frames.push({ landmarks: rescuer({ wristY: 0.45 + 0.05 * Math.sin(phase) }), t: tSec * 1000 });
  }
  const until = tSec + 4;
  for (; tSec < until; tSec += step) {
    phase += 2 * Math.PI * (130 / 60) * step;
    frames.push({ landmarks: rescuer({ wristY: 0.45 + 0.05 * Math.sin(phase) }), t: tSec * 1000 });
  }
  record("rate_acceleration_90_to_130", "90 bpm for 4s then 130 bpm for 4s.", {}, frames);
}

// Textbook CPR: 110 bpm, centred hands, elbows collinear with shoulder and wrist,
// no interruption. The only case that reaches quality_score 100, so it pins the
// full 40+20+20+20 accumulation rather than just its rate term.
{
  const fps = 50;
  const bpm = 110;
  const frames = [];
  for (let i = 0; i <= fps * 6; i += 1) {
    const tSec = i / fps;
    const y = 0.45 + 0.05 * Math.sin(2 * Math.PI * (bpm / 60) * tSec);
    frames.push({
      landmarks: makeLandmarks({
        ls: pt(0.4, 0.3), rs: pt(0.6, 0.3),
        // Midway between shoulder and wrist keeps the elbow angle at 180 deg.
        le: pt(0.45, (0.3 + y) / 2), re: pt(0.55, (0.3 + y) / 2),
        lw: pt(0.5, y), rw: pt(0.5, y),
        lh: pt(0.4, 0.7), rh: pt(0.6, 0.7),
      }),
      t: tSec * 1000,
    });
  }
  record("ideal_cpr_scores_100", "110 bpm, centred, arms straight, uninterrupted.", {}, frames);
}

// Empty frame: no landmarks at all.
record(
  "empty_frame",
  "No landmarks; confidence 0 and everything gated.",
  {},
  [0, 100, 200].map((t) => ({ landmarks: new Array(25).fill(null), t }))
);

// Zero-width shoulders: the `|| 0.0001` epsilon path, where every x tolerance
// collapses and any lateral offset reads as off-centre.
{
  const frames = [];
  for (let i = 0; i < 6; i += 1) {
    frames.push({
      landmarks: makeLandmarks({
        ls: pt(0.5, 0.3), rs: pt(0.5, 0.3),
        le: pt(0.5, 0.4), re: pt(0.5, 0.4),
        lw: pt(0.5001, 0.45), rw: pt(0.5001, 0.45),
        lh: pt(0.5, 0.7), rh: pt(0.5, 0.7),
      }),
      t: i * 100,
    });
  }
  record("zero_shoulder_width", "Shoulders coincident; shoulderWidth falls back to 1e-4.", {}, frames);
}

// Inverted torso (hips above shoulders, e.g. the rescuer is upside down in frame):
// torsoLen <= 0 makes hand_position null rather than nonsense.
{
  const frames = [];
  for (let i = 0; i < 6; i += 1) {
    frames.push({
      landmarks: makeLandmarks({
        ls: pt(0.4, 0.7), rs: pt(0.6, 0.7),
        le: pt(0.4, 0.6), re: pt(0.6, 0.6),
        lw: pt(0.5, 0.5), rw: pt(0.5, 0.5),
        lh: pt(0.4, 0.3), rh: pt(0.6, 0.3),
      }),
      t: i * 100,
    });
  }
  record("inverted_torso", "Hips above shoulders; torso length non-positive.", {}, frames);
}

// One wrist only. `midpoint` returns the surviving endpoint unchanged, so
// compression detection keeps working on a single hand.
{
  const fps = 50;
  const bpm = 110;
  const frames = [];
  for (let i = 0; i <= fps * 5; i += 1) {
    const tSec = i / fps;
    const y = 0.45 + 0.05 * Math.sin(2 * Math.PI * (bpm / 60) * tSec);
    const arr = rescuer({ wristY: y });
    arr[L.RW] = null;
    frames.push({ landmarks: arr, t: tSec * 1000 });
  }
  record("single_wrist_visible", "Right wrist missing; left wrist drives the signal.", {}, frames);
}

// Repeated identical timestamps. Real detectors do emit these; span-zero guards in
// computeRates and observedWindowMs are what stop a division by zero.
{
  const frames = [];
  for (let i = 0; i < 10; i += 1) {
    const y = i % 2 === 0 ? 0.42 : 0.49;
    frames.push({ landmarks: rescuer({ wristY: y }), t: 500 });
  }
  record("duplicate_timestamps", "Ten frames all stamped 500ms.", {}, frames);
}

// ---------------------------------------------------------------------------

const payload = {
  // Bumped whenever the fixture SHAPE changes, so a Swift test reading an older
  // layout fails loudly instead of silently skipping cases.
  schema: "vision_math_fixtures.v1",
  generator: "scripts/parity/genVisionMathFixtures.mjs",
  source: "src/vision/cprMetrics.js",
  defaults: DEFAULT_CPR_METRICS_OPTIONS,
  cases,
};

// One case per line rather than pretty-printed. At 4300 frames of eight landmarks
// plus an 18-key output each, 2-space indentation costs several MB of pure
// whitespace in a file that is regenerated and never hand-edited. Newline-per-case
// still lets `git diff` show which scenario moved.
//
// Assembled by hand rather than post-processing JSON.stringify output with a regex,
// which would depend on no other object happening to start with the same key.
const { cases: caseList, ...header } = payload;
const headerJson = JSON.stringify(header).slice(0, -1); // drop the closing brace
const json = [
  `${headerJson},"cases":[`,
  caseList.map((c) => JSON.stringify(c)).join(",\n"),
  "]}\n",
].join("\n");

if (process.argv.includes("--check")) {
  const existing = fs.existsSync(OUT_PATH) ? fs.readFileSync(OUT_PATH, "utf8") : "";
  if (existing !== json) {
    console.error(`stale fixtures: ${path.relative(REPO_ROOT, OUT_PATH)}`);
    console.error("run: node scripts/parity/genVisionMathFixtures.mjs");
    process.exit(1);
  }
  console.log(`fixtures up to date (${cases.length} cases)`);
} else {
  fs.mkdirSync(path.dirname(OUT_PATH), { recursive: true });
  fs.writeFileSync(OUT_PATH, json);
  const frameCount = cases.reduce((sum, c) => sum + c.frames.length, 0);
  console.log(
    `wrote ${path.relative(REPO_ROOT, OUT_PATH)}: ${cases.length} cases, ${frameCount} frames`
  );
}
