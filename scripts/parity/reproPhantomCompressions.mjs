// Reproduces a defect in src/vision/cprMetrics.js found while porting to Swift.
//
// SUMMARY
// Sub-threshold camera noise is counted as real compressions, which suppresses
// the "stopped compressing" correction. A rescuer who has stopped -- or who never
// started -- reads as actively performing CPR at a plausible rate.
//
// ROOT CAUSE (cprMetrics.js trackSignal)
//   line 311  if (this.lastDevSign === -1 && sign === 1) {   // any upward zero-cross
//   line 313      this.totalCompressions += 1;
//   line 316      this.lastMotionAt = t;                     // <-- bypasses the gate
//   line 330  if (... amplitude(this.motionWindow) >= o.motionAmplitude) lastMotionAt = t;
//
// The cycle detector fires on *any* upward crossing of the EMA baseline, with no
// amplitude requirement. Because a slow EMA (baselineAlpha 0.05) trails the signal,
// alternating noise of any magnitude crosses it every other frame. Line 316 then
// refreshes lastMotionAt from inside that branch, so the motionAmplitude gate on
// line 330 can only ever *add* motion -- it can never veto a phantom cycle.
//
// IMPACT
// interruption_seconds stays near zero, so ruleFeedbackEngine.js:45
// (`interruptionSeconds >= INTERRUPTION_SECONDS`, the highest-priority CPR
// correction) never fires. The coach does not tell a stopped rescuer to resume.
//
// Not fixed here: cprMetrics.js is shared by the Node core and, in translation, by
// the Kotlin and Swift ports. Changing it shifts behaviour for all three and needs
// a decision on the fix (gate the cycle on amplitude, require a minimum peak-to-peak
// excursion per cycle, or raise the detection floor) plus regenerated fixtures.
//
// Run: node scripts/parity/reproPhantomCompressions.mjs
import { createCprMetricsTracker, DEFAULT_CPR_METRICS_OPTIONS } from "../../src/vision/cprMetrics.js";

const FPS_MS = 33;
const NOISE = 0.002; // one third of motionAmplitude (0.006)

function landmarks(wristY) {
  return {
    11: { x: 0.40, y: 0.30, visibility: 0.95 }, // shoulders
    12: { x: 0.60, y: 0.30, visibility: 0.95 },
    13: { x: 0.40, y: 0.45, visibility: 0.95 }, // elbows
    14: { x: 0.60, y: 0.45, visibility: 0.95 },
    15: { x: 0.48, y: wristY, visibility: 0.95 }, // wrists
    16: { x: 0.52, y: wristY, visibility: 0.95 },
    23: { x: 0.42, y: 0.75, visibility: 0.95 }, // hips
    24: { x: 0.58, y: 0.75, visibility: 0.95 },
  };
}

function run(label, wristYAt, frames = 300) {
  const tracker = createCprMetricsTracker();
  let out = null;
  for (let i = 0; i < frames; i++) {
    out = tracker.update(landmarks(wristYAt(i)), i * FPS_MS, 640, 480);
  }
  const seconds = ((frames * FPS_MS) / 1000).toFixed(1);
  console.log(`\n${label}  (${seconds}s, ${frames} frames)`);
  console.log(`  total_compressions   : ${out.total_compressions}`);
  console.log(`  compression_rate     : ${out.compression_rate}`);
  console.log(`  interruption_seconds : ${out.interruption_seconds}`);
  return out;
}

console.log(`motionAmplitude threshold : ${DEFAULT_CPR_METRICS_OPTIONS.motionAmplitude}`);
console.log(`injected noise amplitude  : ${NOISE}  (${(NOISE / DEFAULT_CPR_METRICS_OPTIONS.motionAmplitude * 100).toFixed(0)}% of threshold)`);

const frozen = run("A. perfectly frozen frame, zero noise", () => 0.60);
const noisy = run("B. rescuer holding still, sub-threshold noise only", (i) => 0.60 + (i % 2 ? -NOISE : NOISE));

console.log("\n--- verdict ---");
const detectedA = frozen.interruption_seconds >= 2;
const detectedB = noisy.interruption_seconds >= 2;
console.log(`A interruption detected (>= 2s): ${detectedA ? "yes" : "no"}`);
console.log(`B interruption detected (>= 2s): ${detectedB ? "yes" : "no"}`);

if (detectedA && !detectedB) {
  console.log("\nDEFECT REPRODUCED: identical non-events; only B has camera noise.");
  console.log("B reports sustained CPR and suppresses the resume-compressions prompt.");
  process.exit(1);
}
console.log("\nNot reproduced -- cprMetrics.js may have been fixed.");
