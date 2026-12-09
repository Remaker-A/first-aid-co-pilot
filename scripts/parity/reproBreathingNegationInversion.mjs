#!/usr/bin/env node
/**
 * Repro: JS `classifyIntent` inverts breathing negation for the synonym 无.
 *
 * `no_normal_breathing` enumerates 没有 but not the synonym 无, and does not
 * tolerate whitespace inside 没 有. `normal_breathing` matches the bare
 * substring 正常呼吸 with no negation check, so it wins by fall-through.
 *
 * Consequence: an utterance meaning "no normal breathing" is recorded as
 * normal_breathing=true, which turns decideCprStart from START_CPR into
 * MONITOR_AND_CALL_HELP. Cardiac arrest gets monitored, not resuscitated.
 *
 * Kotlin (android LiveFastIntentRouter) classifies these correctly, so this is
 * a JS-side reference-implementation defect, not a port divergence.
 *
 * Exits 1 while the defect is present.
 */
import { classifyIntent } from "../../src/voice/stt.js";
import { decideCprStart } from "../../src/engine/cprStartRule.js";

// Utterances that all mean "the patient is not breathing normally".
const NEGATED = [
  "无正常呼吸",
  "并无正常呼吸",
  "没 有 正常呼吸",
];

// Control group: these already classify correctly and must keep doing so.
const CONTROL = [
  ["没有正常呼吸", "no_normal_breathing"],
  ["无呼吸", "no_normal_breathing"],
  ["查无呼吸", "no_normal_breathing"],
  ["正常呼吸", "normal_breathing"],
];

const arrestState = (normalBreathing) => ({
  scope: { adult_likely: true },
  confirmed_facts: { responsive: false, normal_breathing: normalBreathing },
});

let failures = 0;

console.log("=== negated-breathing utterances (expect no_normal_breathing) ===");
for (const transcript of NEGATED) {
  const { intent } = classifyIntent(transcript);
  const inverted = intent === "normal_breathing";
  if (inverted) failures += 1;
  console.log(
    `${inverted ? "❌" : "✅"} ${transcript.padEnd(14)} -> ${String(intent)}`,
  );
}

console.log("\n=== control group (must not regress) ===");
for (const [transcript, expected] of CONTROL) {
  const { intent } = classifyIntent(transcript);
  const ok = intent === expected;
  if (!ok) failures += 1;
  console.log(
    `${ok ? "✅" : "❌"} ${transcript.padEnd(14)} -> ${String(intent)} (expected ${expected})`,
  );
}

console.log("\n=== clinical consequence ===");
const correct = decideCprStart(arrestState(false));
const actual = decideCprStart(arrestState(true));
console.log(`correct read (normal_breathing=false) -> ${correct}`);
console.log(`JS records   (normal_breathing=true ) -> ${actual}`);

if (failures > 0) {
  console.error(
    `\n❌ DEFECT PRESENT: ${failures} utterance(s) misclassified.\n` +
      `   An unresponsive adult reported as having no normal breathing is\n` +
      `   downgraded from ${correct} to ${actual}.`,
  );
  process.exit(1);
}

console.log("\n✅ breathing negation classified correctly");
