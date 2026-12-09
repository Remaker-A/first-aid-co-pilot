// Kotlin/JS parity guard for the live fast-intent router.
//
// Why this exists: `LiveFastIntentRouter.kt` and `src/voice/stt.js` are two hand-
// maintained implementations of the same ordered regex table, and they drifted --
// Kotlin was missing `signs_of_life` / `patient_recovered` (so ROSC was
// unreachable by voice, and compressions never stopped when the patient regained
// circulation) and `ask_emergency_call` (so "要不要打120" was recorded as a
// completed 120 call, advancing S5 -> S6 on a question).
//
// This parses the ACTUAL Kotlin source and evaluates its rule chain in Node, so
// it runs with no JVM and no Android SDK. Set KOTLIN_ROUTER_PATH to check a
// different copy of the file (used to prove the assertions fail pre-fix).
//
// Usage: node scripts/parity/verifyKotlinFastIntentRouter.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const ROUTER_PATH = process.env.KOTLIN_ROUTER_PATH
  ? path.resolve(process.env.KOTLIN_ROUTER_PATH)
  : path.join(REPO_ROOT, "android/app/src/main/java/com/firstaid/copilot/live/LiveFastIntentRouter.kt");
const src = fs.readFileSync(ROUTER_PATH, "utf8");

// Extract FAST_INTENT_RULES in file order from the ACTUAL Kotlin source.
const block = src.slice(src.indexOf("private val FAST_INTENT_RULES"));
const re = /FastIntentRule\(\s*"([^"]+)",\s*Regex\(\s*"((?:[^"\\]|\\.)*)"\s*(,\s*RegexOption\.IGNORE_CASE)?/g;
const rules = [];
let m;
while ((m = re.exec(block))) {
  rules.push({ intent: m[1], pattern: m[2].replace(/\\\\/g, "\\"), ic: !!m[3] });
}

// Gates, transcribed from the same file.
function lit(s){ return s.replace(/\\\\/g,"\\"); }
const grab = (name) => {
  const i = src.indexOf(`private val ${name}`);
  const q = src.indexOf('"', i);
  let j = q+1, out="";
  while (src[j] !== '"' || src[j-1] === '\\') { out += src[j]; j++; }
  return lit(out);
};
const CLEAN_Q = new RegExp(grab("CLEAN_RESPONSE_CHECK_QUESTION_PATTERN"), "i");
const RESP_Q  = new RegExp(grab("RESPONSE_CHECK_QUESTION_PATTERN"), "i");

// isParamedicsArrivalNegatedOrHypothetical
const pmBody = src.slice(src.indexOf("private fun isParamedicsArrivalNegatedOrHypothetical"));
const pmPats = [...pmBody.matchAll(/Regex\("((?:[^"\\]|\\.)*)"/g)].map(x=>lit(x[1]));
const PM_SUBJ = new RegExp(pmPats[1]);       // skip \\s+ at index 0
const PM_NEG  = new RegExp(pmPats[2], "i");
function pmNegated(t){
  const c = t.toLowerCase().replace(/\s+/g,"");
  if (!PM_SUBJ.test(c)) return false;
  return PM_NEG.test(c);
}
function respQ(t){ return CLEAN_Q.test(t.replace(/\s+/g,"")) || RESP_Q.test(t); }

const compiled = rules.map(r => ({intent:r.intent, rx:new RegExp(r.pattern, r.ic?"i":"")}));
function infer(t){
  const text = (t??"").trim();
  if (!text) return null;
  if (respQ(text)) return null;
  const hit = compiled.find(r => r.rx.test(text));
  if (!hit) return null;
  if (hit.intent === "paramedics_arrived" && pmNegated(text)) return null;
  return hit.intent;
}

console.log("规则链顺序 (" + rules.length + " 条):");
rules.forEach((r,i)=>console.log(`  ${String(i).padStart(2)} ${r.intent}`));

// ===== every assertion from LiveFastIntentRouterTest.kt =====
const EQ = [
  // pre-existing tests (regression: must still pass)
  ["无正常呼吸","no_normal_breathing"],["现场安全了","scene_safe"],
  ["确认安全，我已经在患者身旁","scene_safe"],["他没有正常呼吸","no_normal_breathing"],
  ["胸口没有起伏","no_normal_breathing"],["他没气了","no_normal_breathing"],
  ["只是偶尔点头样呼吸","agonal_breathing"],
  ["他没有反应","patient_unresponsive"],["没反应","patient_unresponsive"],
  ["还没有反应","patient_unresponsive"],
  ["AED 怎么用","ask_aed_help"],["AED 和按压怎么交替","ask_aed_cpr_alternation"],
  ["AED 来了","aed_available"],["自动体外除颤器到了","aed_available"],
  ["我能不能停","ask_can_stop"],["我们就一直按吗","ask_can_stop"],
  ["我爱的对吗","ask_cpr_quality"],["还要继续按吗","ask_can_stop"],
  ["按到什么时候","ask_can_stop"],["按压和 AED 怎么配合","ask_aed_cpr_alternation"],
  ["准备好了","continue_cpr"],["我好了","continue_cpr"],["准备好了可以开始","continue_cpr"],
  ["来吧","continue_cpr"],["开始压吧","continue_cpr"],["开始吧","continue_cpr"],
  ["开始胸外按压","continue_cpr"],["怎么按压","continue_cpr"],["按压怎么做","continue_cpr"],
  ["已拨打 120","emergency_called"],["120 到了","paramedics_arrived"],
  ["救护车到了","paramedics_arrived"],["医护人员赶到了","paramedics_arrived"],
  ["没反应","patient_unresponsive"],["没有回应","patient_unresponsive"],
  // NEW: roscPhrasesProduceSignsOfLifeOrRecoveredIntents
  ["他动了","signs_of_life"],["他有呼吸了","signs_of_life"],["他睁眼了","signs_of_life"],
  ["有脉搏","signs_of_life"],["心跳回来了","signs_of_life"],["在喘气","signs_of_life"],
  ["会动了","signs_of_life"],["开始呼吸了","signs_of_life"],
  ["他醒过来了","patient_recovered"],["恢复意识了","patient_recovered"],
  ["缓过来了","patient_recovered"],["活过来了","patient_recovered"],
  // NEW: roscRulesDoNotStealPhrasesOwnedByEarlierRules
  ["他醒了","patient_responsive"],["他有反应了","patient_responsive"],
  ["他有正常呼吸","normal_breathing"],
  // NEW: askingWhetherToCallIsNotRecordedAsHavingCalled
  ["要不要打120","ask_emergency_call"],["需不需要打120","ask_emergency_call"],
  ["120要不要打","ask_emergency_call"],["急救电话要不要打","ask_emergency_call"],
  ["我已经打了120","emergency_called"],["拨打120","emergency_called"],
  // "急救电话打通了" matches the |急救电话.*(通|打) alternative src/voice/stt.js carries
  // but the Kotlin router was missing until the conformance corpus caught it
  // (routing_emergency_called_emergency_line_connected). 120已经接通了 exercises the
  // 120-prefix clause; both must reach emergency_called, not null.
  ["120已经接通了","emergency_called"],["急救电话打通了","emergency_called"],
];
const NULLS = ["患者有没有反应","有没有反应","是否有反应","有反应吗"," ",
  "救护车来之前我还需要留意什么？","急救员还没到我该注意什么？","120 来以前我还要做什么？"];

let fail = 0;
console.log("\n断言 (assertEquals):");
for (const [t,want] of EQ) {
  const got = infer(t);
  const ok = got === want;
  if (!ok) fail++;
  console.log(`  ${ok?"✅":"❌"} ${t.padEnd(16)} want=${String(want).padEnd(24)} got=${got}`);
}
console.log("\n断言 (assertNull):");
for (const t of NULLS) {
  const got = infer(t);
  const ok = got === null;
  if (!ok) fail++;
  console.log(`  ${ok?"✅":"❌"} ${JSON.stringify(t).padEnd(20)} got=${got}`);
}
console.log(`\n${fail===0?"全部通过":"失败 "+fail+" 条"}`);
process.exit(fail===0?0:1);
