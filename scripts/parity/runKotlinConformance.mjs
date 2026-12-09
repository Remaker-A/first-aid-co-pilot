// Corpus-driven Kotlin/JS parity for the live fast-intent router.
//
// `verifyKotlinFastIntentRouter.mjs` is a hand-written assertion list -- fast,
// readable, and the first line of defence. THIS script is the comprehensive
// counterpart: it replays every `intent_routing` case in the shared conformance
// corpus (conformance/cases/*.json, generated from the REAL src/voice/stt.js by
// scripts/ios/genConformance.mjs) through the ACTUAL LiveFastIntentRouter.kt
// rule chain, parsed from source so it runs with no JVM and no Android SDK.
//
// Why both: the hand-written list missed "急救电话打通了" -- the Kotlin
// emergency_called regex lacked the `|急救电话.*(通|打)` alternative JS carries,
// so the line was unreachable by voice and S5 never advanced to S6 on that
// phrasing. The corpus case routing_emergency_called_emergency_line_connected
// caught it; the assertion list did not. The corpus is the executable oracle:
// any drift the JS develops shows up here as a red case naming exactly what
// moved, and the Kotlin router is held to the same bar as the Swift port.
//
// Scope. The corpus has six kinds. Only `intent_routing` is meaningful here,
// because LiveFastIntentRouter.kt is the Kotlin analog of classifyIntent. The
// other kinds exercise the JS engine/validator/dispatcher, whose Kotlin analog
// is LocalAgentTransport.kt -- a separate, hand-maintained state machine, not a
// port. verifyKotlinStageMachine.mjs already covers that path structurally
// (S4 routing, adult-scope gate, throttle metadata, conflict/recheck). A full
// corpus replay of reduce_and_act/validate_action/dispatch_only would require
// re-implementing the Kotlin state machine in Node; the stage-machine verifier
// is the right tool for that job. intent_alias and priority_ladder pin JS-module
// constants (INTENT_ALIASES, GUIDANCE_CONFLICT_PRIORITY) that have no Kotlin
// source equivalent. So this runner reports the five non-routing kinds as
// out-of-scope-with-reason rather than silently ignoring them.
//
// Usage:
//   node scripts/parity/runKotlinConformance.mjs            # replay + exit code
//   node scripts/parity/runKotlinConformance.mjs --quiet    # only failures + summary
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const ROUTER_PATH = process.env.KOTLIN_ROUTER_PATH
  ? path.resolve(process.env.KOTLIN_ROUTER_PATH)
  : path.join(REPO_ROOT, "android/app/src/main/java/com/firstaid/copilot/live/LiveFastIntentRouter.kt");
const CASES_DIR = path.join(REPO_ROOT, "conformance/cases");

const QUIET = process.argv.includes("--quiet");

// ---------------------------------------------------------------------------
// Parse the ACTUAL Kotlin source into an executable rule chain.
// ---------------------------------------------------------------------------

const src = fs.readFileSync(ROUTER_PATH, "utf8");

// Extract FAST_INTENT_RULES in file order. The pattern string is captured raw
// (with `\\uXXXX` escapes as literal backslash-u) and then decoded to a real JS
// regex source by unescaping `\\` -> `\`; the `\\uXXXX` then become JS unicode
// escapes that `new RegExp` interprets. This is the same decoding
// verifyKotlinFastIntentRouter.mjs uses; keeping them identical is the point.
const block = src.slice(src.indexOf("private val FAST_INTENT_RULES"));
const ruleRe = /FastIntentRule\(\s*"([^"]+)",\s*Regex\(\s*"((?:[^"\\]|\\.)*)"\s*(,\s*RegexOption\.IGNORE_CASE)?/g;
const rules = [];
let m;
while ((m = ruleRe.exec(block))) {
  rules.push({ intent: m[1], pattern: m[2].replace(/\\\\/g, "\\"), ignoreCase: !!m[3] });
}

function lit(s) { return s.replace(/\\\\/g, "\\"); }

// The two response-check-question gates and the paramedics-arrival negation
// guard, pulled from the same source so the runner evaluates the router as it
// actually ships, not as it was when this file was written.
const grab = (name) => {
  const i = src.indexOf(`private val ${name}`);
  const q = src.indexOf('"', i);
  let j = q + 1, out = "";
  while (src[j] !== '"' || src[j - 1] === '\\') { out += src[j]; j++; }
  return lit(out);
};
const CLEAN_Q = new RegExp(grab("CLEAN_RESPONSE_CHECK_QUESTION_PATTERN"), "i");
const RESP_Q = new RegExp(grab("RESPONSE_CHECK_QUESTION_PATTERN"), "i");

const pmBody = src.slice(src.indexOf("private fun isParamedicsArrivalNegatedOrHypothetical"));
const pmPats = [...pmBody.matchAll(/Regex\("((?:[^"\\]|\\.)*)"/g)].map((x) => lit(x[1]));
// pmPats[0] is the `\\s+` strip pattern; [1] is the subject test, [2] the
// negation/hypothetical test. Mirrors verifyKotlinFastIntentRouter.mjs.
const PM_SUBJ = new RegExp(pmPats[1]);
const PM_NEG = new RegExp(pmPats[2], "i");

function isParamedicsArrivalNegatedOrHypothetical(text) {
  const compact = text.toLowerCase().replace(/\s+/g, "");
  if (!PM_SUBJ.test(compact)) return false;
  return PM_NEG.test(compact);
}

function isResponseCheckQuestion(text) {
  return CLEAN_Q.test(text.replace(/\s+/g, "")) || RESP_Q.test(text);
}

const compiled = rules.map((r) => ({ intent: r.intent, rx: new RegExp(r.pattern, r.ignoreCase ? "i" : "") }));

// Faithful port of inferLiveFastIntent: trim -> response-check gate -> first
// matching rule -> paramedics negation veto. First-match-wins is what makes the
// rule ORDER a safety property, so this must walk the chain in file order.
function inferLiveFastIntent(transcript) {
  const text = (transcript ?? "").trim();
  if (!text) return null;
  if (isResponseCheckQuestion(text)) return null;
  const hit = compiled.find((r) => r.rx.test(text));
  if (!hit) return null;
  if (hit.intent === "paramedics_arrived" && isParamedicsArrivalNegatedOrHypothetical(text)) return null;
  return hit.intent;
}

// ---------------------------------------------------------------------------
// Load the corpus.
// ---------------------------------------------------------------------------

const caseFiles = fs.readdirSync(CASES_DIR).filter((f) => f.endsWith(".json")).sort();
const corpus = caseFiles.map((f) => JSON.parse(fs.readFileSync(path.join(CASES_DIR, f), "utf8")));

const intentRouting = corpus.filter((c) => c.kind === "intent_routing");

// ---------------------------------------------------------------------------
// Replay.
// ---------------------------------------------------------------------------

let pass = 0;
let fail = 0;
const failures = [];

for (const entry of intentRouting) {
  const want = entry.expected.classify.intent_raw;
  const got = inferLiveFastIntent(entry.input.transcript);
  // classifyIntent returns the rule intent pre-alias; the Kotlin router returns
  // the same (it never emits the granular breathing names the alias table folds,
  // because the TFLite NLU that produced them was never generated). So the
  // comparison is against intent_raw, the pre-normalisation value -- matching
  // what the Node runner asserts in test/conformance.test.js.
  const ok = want === null ? got === null : got === want;
  if (ok) {
    pass += 1;
  } else {
    fail += 1;
    failures.push({
      case_id: entry.case_id,
      transcript: entry.input.transcript,
      want,
      got,
    });
  }
}

// ---------------------------------------------------------------------------
// Report.
// ---------------------------------------------------------------------------

const total = intentRouting.length;
const otherKinds = corpus.reduce((acc, c) => {
  if (c.kind === "intent_routing") return acc;
  acc[c.kind] = (acc[c.kind] ?? 0) + 1;
  return acc;
}, {});

if (!QUIET) {
  console.log(`Kotlin fast-intent router vs conformance corpus`);
  console.log(`  source: ${path.relative(REPO_ROOT, ROUTER_PATH)}`);
  console.log(`  rules parsed: ${rules.length}`);
  console.log(`  intent_routing cases: ${total}`);
  console.log(`    pass: ${pass}`);
  console.log(`    fail: ${fail}`);
  console.log();
}

for (const f of failures) {
  console.log(
    `  ❌ ${f.case_id} | transcript: ${JSON.stringify(f.transcript)} | want: ${f.want} | got: ${f.got}`
  );
}

if (!QUIET) {
  console.log();
  console.log("  out-of-scope kinds (see file header for why):");
  for (const [kind, count] of Object.entries(otherKinds).sort()) {
    console.log(`    ${kind}: ${count} cases -- not replayed against Kotlin source`);
  }
}

if (fail === 0) {
  if (!QUIET) console.log(`\n✓ ${pass}/${total} intent_routing cases match the JS oracle.`);
} else {
  console.log(`\n✗ ${fail}/${total} intent_routing cases drifted from the JS oracle.`);
}

process.exit(fail === 0 ? 0 : 1);
