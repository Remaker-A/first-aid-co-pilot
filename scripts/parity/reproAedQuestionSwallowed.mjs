// Reproduces a JS/Kotlin divergence found while porting the routing layer to Swift.
//
// SUMMARY
// An utterance that both names a defibrillator AND asks a question resolves
// differently on Android than in the Node core. Android answers the "AED arrived"
// half and silently drops the question.
//
// ROOT CAUSE
// Both implementations are first-match-wins over an ordered regex table holding the
// same 21 intents, but rules 9-13 are ordered differently:
//
//   src/voice/stt.js              LiveFastIntentRouter.kt
//    9  ask_cpr_quality            9  aed_available
//   10  ask_can_stop              10  ask_aed_cpr_alternation
//   11  aed_available             11  ask_aed_help
//   12  ask_aed_cpr_alternation   12  ask_can_stop
//   13  ask_aed_help              13  ask_cpr_quality
//
// `aed_available` matches "<device> ... 来了/到了/拿来" anywhere in the string, so on
// Android it wins before the question rules are ever consulted.
//
// IMPACT
// "AED拿来了能不能停" -> Android emits `aed_available`, which LocalAgentTransport
// records as a fact (line 279) with no spoken reply. Node/Swift emit `ask_can_stop`,
// which the same file (line 576) answers with "不要停，继续按压；等 AED 或急救人员接手...".
//
// "Can I stop now?" is the moment a bystander is most likely to actually stop
// compressions. Losing the answer is worse than losing the AED fact, which the
// rescuer will restate when they attach the pads.
//
// JS ordering looks correct: a question that mentions a device is still a question.
// Swift follows JS and all five probes below are pinned in its fixture corpus.
//
// Not fixed here: reordering FAST_INTENT_RULES changes shipping Android behaviour
// and needs a decision plus a regenerated corpus.
//
// Run: node scripts/parity/reproAedQuestionSwallowed.mjs
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");

/** Extracts the JS rule table by evaluating its regex literals in place. */
function loadJsRules() {
  const source = readFileSync(path.join(REPO_ROOT, "src/voice/stt.js"), "utf8");
  const block = source.slice(source.indexOf("const INTENT_RULES"));
  return [...block.matchAll(/intent:\s*"([a-z_]+)",\s*\n?\s*pattern:\s*(\/(?:[^/\\\n]|\\.)*\/[a-z]*)/g)]
    .map(([, intent, literal]) => ({ intent, pattern: eval(literal) }));
}

/**
 * Extracts the Kotlin table by parsing the source. Kotlin and JS regex agree on the
 * constructs these patterns use (alternation, classes, lazy quantifiers), so
 * evaluating them in Node reproduces Android's behaviour without a JVM.
 */
function loadKotlinRules() {
  const source = readFileSync(
    path.join(REPO_ROOT, "android/app/src/main/java/com/firstaid/copilot/live/LiveFastIntentRouter.kt"),
    "utf8"
  );
  const block = source.slice(source.indexOf("private val FAST_INTENT_RULES"));
  const re = /FastIntentRule\(\s*"([a-z_]+)",\s*Regex\(\s*"((?:[^"\\]|\\.)*)"\s*(,\s*RegexOption\.IGNORE_CASE)?/g;
  return [...block.matchAll(re)].map(([, intent, pattern, ignoreCase]) => ({
    intent,
    pattern: new RegExp(pattern.replace(/\\\\/g, "\\"), ignoreCase ? "i" : ""),
  }));
}

const firstMatch = (rules, text) => rules.find((rule) => rule.pattern.test(text))?.intent ?? null;

const PROBES = [
  "除颤仪来了还要继续按吗",
  "AED来了我按得对吗",
  "AED拿来了能不能停",
  "除颤器到了我按得对吗",
  "电击器来了这样可以吗",
];

const jsRules = loadJsRules();
const kotlinRules = loadKotlinRules();

console.log("rule order, indices 9-13");
console.log("  JS     :", jsRules.slice(9, 14).map((r) => r.intent).join(", "));
console.log("  Kotlin :", kotlinRules.slice(9, 14).map((r) => r.intent).join(", "));
console.log();
console.log("utterance                      JS                 Kotlin");

let diverged = 0;
for (const probe of PROBES) {
  const js = firstMatch(jsRules, probe);
  const kotlin = firstMatch(kotlinRules, probe);
  if (js !== kotlin) diverged += 1;
  console.log(
    `${probe.padEnd(30)} ${String(js).padEnd(18)} ${String(kotlin)}${js !== kotlin ? "   <-- diverges" : ""}`
  );
}

console.log(`\ndiverging: ${diverged}/${PROBES.length}`);
if (diverged > 0) {
  console.log("\nDIVERGENCE REPRODUCED.");
  console.log("On Android these utterances are filed as an AED-arrival fact and the");
  console.log("rescuer's question goes unanswered.");
  process.exit(1);
}
console.log("\nNot reproduced -- the rule tables may have been aligned.");
