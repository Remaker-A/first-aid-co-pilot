// JS -> Swift parity corpus for the transcript->intent routing layer.
//
// Why this exists: `Sources/FirstAidRouting` is a hand port of four ordered regex
// tables whose ORDER is a medical safety property, and hand ports of ordered regex
// tables drift. `scripts/parity/verifyKotlinFastIntentRouter.mjs` already caught
// three such drifts in the Kotlin router (missing `signs_of_life` /
// `patient_recovered`, and `ask_emergency_call` losing to `emergency_called` so a
// question was recorded as a placed 120 call). This script does the same job for
// the Swift port, but in the other direction: instead of re-implementing the port
// in Node, it runs the REAL `src/voice/*.js` over a corpus and freezes the answers
// as a fixture the Swift tests replay.
//
// The JS is the executable oracle. If /src changes, regenerate and the Swift
// suite turns red on exactly what moved.
//
// Usage:
//   node scripts/parity/genRoutingFixtures.mjs           # write the fixture
//   node scripts/parity/genRoutingFixtures.mjs --check   # fail if it is stale
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { AgentStage } from "../../src/domain/stages.js";
import { classifyIntent, isResponseCheckQuestion } from "../../src/voice/stt.js";
import { resolveUserIntent, shouldEscalateToNlu } from "../../src/voice/intentResolver.js";
import { resolvePhoneticIntent } from "../../src/voice/phoneticIntent.js";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const OUT_PATH = path.join(
  REPO_ROOT,
  "ios/Packages/FirstAidCore/Tests/FirstAidRoutingTests/Resources/routing_fixtures.json"
);

// INTENT_ALIASES is module-private in intentResolver.js. Mirrored here rather than
// exported so the fixture records the pre- and post-normalisation intent for every
// case and the Swift side can assert BOTH: the granular names are legal wire values
// and conformance comparison happens after the fold.
const INTENT_ALIASES = {
  normal_breathing_present: "normal_breathing",
  normal_breathing_absent: "no_normal_breathing",
  breathing_absent: "no_normal_breathing",
  unresponsive: "patient_unresponsive",
  responsive: "patient_responsive",
};
const normalizeIntent = (intent) =>
  typeof intent === "string" && intent ? INTENT_ALIASES[intent] || intent : null;

// Hermetic: an ambient INTENT_NLU in the developer's shell would flip `source`
// from "regex" to "stt" and silently rewrite half the corpus.
const NLU_OFF = { env: {} };
const NLU_ON = { env: {}, intentNlu: true };

// ---------------------------------------------------------------------------
// classifyIntent corpus
// ---------------------------------------------------------------------------

// The 18 intents the JS table and LiveFastIntentRouter.kt both carry, plus the
// three the Kotlin was missing until the parity fix (patient_recovered,
// signs_of_life, ask_emergency_call). Each entry is a transcript expected to
// resolve to the named intent -- the assertion is the recorded output, but the
// grouping makes a gap in coverage visible.
const INTENT_CORPUS = {
  scene_unsafe: ["现场有危险", "不要靠近", "unsafe", "有触电风险"],
  scene_safe: ["现场安全了", "确认安全，我已经在患者身旁", "scene safe", "周围没有危险"],
  patient_unresponsive: ["他没有反应", "没反应", "叫不醒", "unresponsive", "还没有反应"],
  patient_responsive: ["他醒了", "有反应", "会回应", "responsive"],
  agonal_breathing: ["只是偶尔喘一下", "疑似濒死呼吸", "只是偶尔点头样呼吸", "gasping"],
  no_normal_breathing: ["他没有呼吸", "他没气了", "无正常呼吸", "胸口没有起伏", "no breathing", "呼吸不正常"],
  normal_breathing: ["他有正常呼吸", "正常呼吸", "breathing normally"],
  patient_recovered: ["他醒过来了", "恢复意识了", "缓过来了", "活过来了", "有意识了"],
  signs_of_life: ["他动了", "他有呼吸了", "他睁眼了", "有脉搏", "心跳回来了", "在喘气", "会动了", "开始呼吸了"],
  ask_cpr_quality: ["我按得对吗", "我爱的对吗", "节奏对吗", "质量怎么样"],
  ask_can_stop: ["我能不能停", "我们就一直按吗", "还要继续按吗", "按到什么时候"],
  aed_available: ["AED 来了", "自动体外除颤器到了", "除颤仪拿来了"],
  ask_aed_cpr_alternation: ["AED 和按压怎么交替", "按压和 AED 怎么配合"],
  ask_aed_help: ["AED 怎么用", "除颤仪在哪", "电击器怎么贴"],
  ask_next_step: ["下一步做什么", "接下来呢", "现在怎么办", "然后呢"],
  ask_emergency_call: ["要不要打120", "需不需要打120", "120要不要打", "急救电话要不要打"],
  emergency_called: ["我已经打了120", "拨打120", "已拨打 120", "急救电话打通了"],
  continue_cpr: ["准备好了", "我好了", "开始胸外按压", "怎么按压", "继续按"],
  paramedics_arrived: ["120 到了", "救护车到了", "医护人员赶到了", "急救员来了"],
  compressions_reported: ["按了30次", "已经按了", "按完了", "压了三十"],
  step_done: ["放好了", "明白了", "知道了", "好了", "搞定了"],
};

// paramedics_arrived is the one intent classifyIntent can VETO after matching:
// isParamedicsArrivalNegatedOrHypothetical drops the candidate when the arrival is
// negated ("还没到"), hypothetical ("到之前"), or en route ("在路上"). Getting this
// wrong marks the handover complete while the rescuer is still alone.
const PARAMEDICS_NEGATION_CORPUS = [
  "救护车还没到",
  "120还没来",
  "急救员还没到我该注意什么？",
  "救护车来之前我还需要留意什么？",
  "120 来以前我还要做什么？",
  "救护车在路上",
  "医护还未到达",
  "the ambulance hasn't arrived",
  // Positives that must NOT be vetoed -- the guard has to be narrow.
  "救护车到了",
  "120 到了",
  "急救人员到了",
];

// Response-check questions: the agent's own prompt echoed back through the mic.
// classifyIntent must return null for all of these, or the app answers itself and
// records "no response" as an observed fact.
const RESPONSE_CHECK_CORPUS = [
  "患者有没有反应",
  "有没有反应",
  "是否有反应",
  "有反应吗",
  "有反应么",
  "有反应嘛",
  "有反应没有",
  "还有没有反应",
  "没有反应吗",
  "没反应吗",
  "无反应吗",
  // Near-misses: these are statements, not questions, and must still classify.
  "没有反应",
  "他没有反应了",
];

// The 0.05 ambiguity margin. Every rule scores 0.9, so any two-intent collision
// has margin exactly 0 and is ambiguous; a single-intent match never is. These
// pin both sides of that boundary, including the ask_emergency_call /
// emergency_called collision whose ORDER is the safety property.
const AMBIGUITY_CORPUS = [
  "要不要打120",              // 2 intents, margin 0 -> ambiguous
  "需不需要打120",            // 2 intents
  "急救电话要不要打",          // 2 intents
  "除颤仪来了还要继续按吗",     // 3 intents
  "AED来了我按得对吗",         // 2 intents
  "我已经打了120",            // 1 intent -> not ambiguous
  "他没有呼吸",               // 1 intent
  "现场安全了",               // 1 intent
  "",                        // 0 intents
];

// Where JS and Kotlin have drifted apart, recorded so the Swift port is pinned to
// the JS answer rather than to whichever it happened to reproduce.
//
// Both tables hold the same 21 intents, but the Kotlin orders the four ask_* rules
// aed_available, ask_aed_cpr_alternation, ask_aed_help, ask_can_stop, ask_cpr_quality
// while the JS puts ask_cpr_quality and ask_can_stop FIRST. An utterance naming a
// device and asking a question therefore resolves to the question in JS and to the
// device in Kotlin. JS is the better answer -- "除颤仪来了还要继续按吗" is a request
// to stop compressions, and reading it as a bare AED-arrival notice drops the
// question the rescuer actually asked.
const ORDER_DIVERGENCE_CORPUS = [
  "除颤仪在哪还要一直按吗",     // JS ask_can_stop     / KT ask_aed_help
  "AED怎么用，我按得对吗",      // JS ask_cpr_quality  / KT ask_aed_help
  "自动体外除颤器到了，能不能停", // JS ask_can_stop     / KT aed_available
];

const EDGE_CORPUS = [
  "",
  "   ",
  "\n\t ",
  "完全不相关的一句话",
  "  他没有呼吸  ",            // leading/trailing whitespace -> trim
  "准备好了",                  // step_done's (?<!准备)好了 lookbehind
  "好了",
  "我准备好了",
  "放好了",
  "按了30次",
  "AED",                      // keyword with no trigger
];

// ---------------------------------------------------------------------------
// resolveUserIntent corpus (stage-scoped safety guards)
// ---------------------------------------------------------------------------

const RESOLVE_CORPUS = [
  // isUncertainBreathingClaim: hedged / polar-question breathing absence must be
  // downgraded to clarify_breathing, never taken as a confident CPR trigger.
  { transcript: "我看不太清楚他有没有呼吸", stage: AgentStage.S3_CHECK_BREATHING },
  { transcript: "他好像没有呼吸吧", stage: AgentStage.S3_CHECK_BREATHING },
  { transcript: "他是不是没有呼吸", stage: AgentStage.S3_CHECK_BREATHING },
  { transcript: "有没有呼吸", stage: AgentStage.S3_CHECK_BREATHING },
  { transcript: "没有呼吸但是有点动", stage: AgentStage.S3_CHECK_BREATHING },
  // Clear statements survive the guard.
  { transcript: "他没有呼吸", stage: AgentStage.S3_CHECK_BREATHING },
  { transcript: "他没气了", stage: AgentStage.S3_CHECK_BREATHING },
  // The guard is scoped to no_normal_breathing only: agonal must not be downgraded.
  { transcript: "他好像只是偶尔喘一下", stage: AgentStage.S3_CHECK_BREATHING },
  { transcript: "好像没有呼吸、偶尔喘一下", stage: AgentStage.S3_CHECK_BREATHING },
  { transcript: "他好像有正常呼吸", stage: AgentStage.S3_CHECK_BREATHING },
  { transcript: "他没有反应", stage: AgentStage.S2_CHECK_RESPONSE },

  // Flow fast path: S5-S8 readiness -> continue_cpr with no model wait.
  { transcript: "准备好了", stage: AgentStage.S6_CPR_READY },
  { transcript: "我好了", stage: AgentStage.S6_CPR_READY },
  { transcript: "我们准备好了", stage: AgentStage.S6_CPR_READY },
  { transcript: "好", stage: AgentStage.S6_CPR_READY },
  { transcript: "好的", stage: AgentStage.S5_CALL_EMERGENCY },
  { transcript: "可以", stage: AgentStage.S6_CPR_READY },
  { transcript: "来吧", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "开始吧", stage: AgentStage.S7_CPR_LOOP },
  // Same words outside the CPR-control stages must NOT fast-path.
  { transcript: "好", stage: AgentStage.S2_CHECK_RESPONSE },
  { transcript: "准备好了", stage: AgentStage.S1_SCENE_SAFE },
  { transcript: "好的", stage: AgentStage.S7_CPR_LOOP },

  // Phonetic safety net: regex miss + CPR-live only.
  { transcript: "出差移来了怎么办", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "出差仪到了怎么用", stage: AgentStage.S8_ASSISTANCE },
  { transcript: "出柴疑来了怎么办", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "数差异怎么用", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "心脏起搏器来了", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "出差移和按压怎么交替", stage: AgentStage.S8_ASSISTANCE },
  { transcript: "我爱的可以吗", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "能不能婷", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "急就电话要不要打", stage: AgentStage.S7_CPR_LOOP },
  // Must NOT fire: wrong stage, no keyword, trigger-only, shared-prefix trap.
  { transcript: "出差移来了怎么办", stage: AgentStage.S2_CHECK_RESPONSE },
  { transcript: "出差移来了怎么办", stage: AgentStage.S1_SCENE_SAFE },
  { transcript: "我有点紧张怎么办", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "在哪里", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "继续保持节奏", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "我去拿除颤仪", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "他还能不能救回来呀", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "我爱你", stage: AgentStage.S7_CPR_LOOP },
  // Confident regex must not be overridden by the net.
  { transcript: "除颤仪来了怎么办", stage: AgentStage.S7_CPR_LOOP },
  { transcript: "他没有反应", stage: AgentStage.S7_CPR_LOOP },

  // Response-check echo, and the empty transcript.
  { transcript: "有没有反应", stage: AgentStage.S2_CHECK_RESPONSE },
  { transcript: "", stage: AgentStage.S3_CHECK_BREATHING },
];

// ---------------------------------------------------------------------------
// Serialisation
// ---------------------------------------------------------------------------

function classificationFixture(transcript) {
  const raw = classifyIntent(transcript);
  return {
    transcript,
    intent_raw: raw.intent ?? null,
    intent_normalized: normalizeIntent(raw.intent),
    score: raw.score,
    candidates: raw.candidates.map((c) => ({
      intent_raw: c.intent,
      intent_normalized: normalizeIntent(c.intent),
      score: c.score,
      rule_index: c.rule_index,
    })),
    is_response_check_question: isResponseCheckQuestion(transcript),
  };
}

function slotsFixture(slots) {
  return Object.fromEntries(
    Object.entries(slots || {}).map(([name, slot]) => [
      name,
      { value: slot.value === undefined ? null : slot.value, confidence: slot.confidence },
    ])
  );
}

async function resolveFixture({ transcript, stage }) {
  const off = await resolveUserIntent({ transcript, stage, options: NLU_OFF });
  // NLU-on runs the escalation gate for real. No runtime is passed, so it always
  // falls back to the regex answer -- which is precisely what the Swift port does,
  // having no local model by construction.
  const on = await resolveUserIntent({ transcript, stage, options: NLU_ON });
  const escalation = shouldEscalateToNlu({ transcript, stage, options: NLU_ON });
  const phonetic = resolvePhoneticIntent(transcript, stage);

  return {
    transcript,
    stage,
    // Three intents, deliberately: `intent_raw` is what the rule table literally
    // said, `classification_intent` is that value after INTENT_ALIASES, and
    // `intent_normalized` is the resolver's final answer after the flow /
    // phonetic / uncertainty layers have had their say. They diverge on exactly
    // the cases this port must not get wrong -- a hedged "没有呼吸" is
    // no_normal_breathing raw and clarify_breathing resolved.
    intent_raw: classifyIntent(transcript).intent ?? null,
    classification_intent: off.classification?.intent ?? null,
    intent_normalized: off.intent ?? null,
    confidence: off.confidence,
    source: off.source,
    needs_clarification: off.needsClarification,
    escalated: off.escalated,
    escalation_reason: off.escalationReason ?? null,
    slots: slotsFixture(off.slots),
    nlu_on: {
      intent_normalized: on.intent ?? null,
      source: on.source,
      escalated: on.escalated,
      escalation_reason: on.escalationReason ?? null,
      fallback_reason: on.fallbackReason ?? null,
    },
    escalation: { escalate: escalation.escalate, reason: escalation.reason },
    phonetic: phonetic
      ? { intent: phonetic.intent, score: phonetic.score, keyword_cost: phonetic.keywordCost }
      : null,
  };
}

function phoneticFixture(transcript, stage) {
  const match = resolvePhoneticIntent(transcript, stage);
  return {
    transcript,
    stage,
    match: match
      ? { intent: match.intent, score: match.score, keyword_cost: match.keywordCost }
      : null,
  };
}

// ---------------------------------------------------------------------------
// Breathing NLU corpus
// ---------------------------------------------------------------------------
//
// This one has NO JavaScript implementation -- its only specification is
// RuleBasedBreathingNluClassifier in EdgeTinyNluResolver.kt. So the fixture cannot
// be generated by running JS; instead the corpus below is emitted as INPUTS ONLY,
// each tagged with the rule it is meant to exercise, and the Swift test asserts the
// expected intent inline. Every rule gets a matching input and a near-miss.
//
// The near-misses matter as much as the matches: "没正常呼吸" vs "正常呼吸" is the
// pair that decides whether CPR can start at all.
const BREATHING_CORPUS = [
  // question -- first, so a question is never read as an assertion
  { transcript: "有呼吸吗", rule: "question", expect: "clarify_breathing", needs_clarification: true },
  { transcript: "他是不是还有呼吸", rule: "question", expect: "clarify_breathing", needs_clarification: true },
  { transcript: "有 没 有 呼吸", rule: "question", expect: "clarify_breathing", needs_clarification: true },
  { transcript: "这算不算正常呼吸", rule: "question", expect: "clarify_breathing", needs_clarification: true },
  { transcript: "胸口起伏吗", rule: "question", expect: "clarify_breathing", needs_clarification: true },
  // near-miss: a statement, not a question
  { transcript: "他有正常呼吸", rule: "question_near_miss", expect: "normal_breathing", needs_clarification: false },

  // agonal -- ahead of the absent rules
  { transcript: "只是偶尔喘一下", rule: "agonal", expect: "agonal_breathing", needs_clarification: false },
  { transcript: "疑似濒死呼吸", rule: "agonal", expect: "agonal_breathing", needs_clarification: false },
  { transcript: "像点头样呼吸", rule: "agonal", expect: "agonal_breathing", needs_clarification: false },
  { transcript: "gasping", rule: "agonal", expect: "agonal_breathing", needs_clarification: false },
  // near-miss: 喘气 alone is not agonal
  { transcript: "他能正常喘气", rule: "agonal_near_miss", expect: null, needs_clarification: null },

  // absent_normal -- MUST beat present_normal on the 正常呼吸 substring
  { transcript: "没正常呼吸", rule: "absent_normal", expect: "no_normal_breathing", needs_clarification: false },
  { transcript: "没 有 正常呼吸", rule: "absent_normal", expect: "no_normal_breathing", needs_clarification: false },
  { transcript: "无正常呼吸", rule: "absent_normal", expect: "no_normal_breathing", needs_clarification: false },
  { transcript: "他没有呼吸", rule: "absent_normal", expect: "no_normal_breathing", needs_clarification: false },
  { transcript: "他没气了", rule: "absent_normal", expect: "no_normal_breathing", needs_clarification: false },
  { transcript: "停止呼吸", rule: "absent_normal", expect: "no_normal_breathing", needs_clarification: false },
  { transcript: "呼吸不正常", rule: "absent_normal", expect: "no_normal_breathing", needs_clarification: false },
  { transcript: "not breathing", rule: "absent_normal", expect: "no_normal_breathing", needs_clarification: false },
  // near-miss: drop the negation and it flips to the opposite conclusion
  { transcript: "正常呼吸", rule: "absent_normal_near_miss", expect: "normal_breathing", needs_clarification: false },

  // absent_movement
  { transcript: "胸口没有起伏", rule: "absent_movement", expect: "normal_breathing_absent", needs_clarification: false },
  { transcript: "看不到胸部起伏", rule: "absent_movement", expect: "normal_breathing_absent", needs_clarification: false },
  { transcript: "腹部不动", rule: "absent_movement", expect: "normal_breathing_absent", needs_clarification: false },
  // near-miss: chest movement present
  { transcript: "胸口有起伏", rule: "absent_movement_near_miss", expect: "normal_breathing_present", needs_clarification: false },

  // present_normal
  { transcript: "呼吸正常", rule: "present_normal", expect: "normal_breathing", needs_clarification: false },
  { transcript: "呼吸平稳", rule: "present_normal", expect: "normal_breathing", needs_clarification: false },
  { transcript: "breathing normally", rule: "present_normal", expect: "normal_breathing", needs_clarification: false },
  // near-miss handled by absent_normal above

  // present_movement
  { transcript: "胸口有规律起伏", rule: "present_movement", expect: "normal_breathing_present", needs_clarification: false },
  { transcript: "能看到胸部动", rule: "present_movement", expect: "normal_breathing_present", needs_clarification: false },
  { transcript: "看到腹部起伏", rule: "present_movement", expect: "normal_breathing_present", needs_clarification: false },
  // near-miss: no body part named
  { transcript: "有点动", rule: "present_movement_near_miss", expect: null, needs_clarification: null },

  // uncertain -- last, so it only fires when nothing concrete was recognised
  { transcript: "我不确定他还有没有呼吸", rule: "question", expect: "clarify_breathing", needs_clarification: true },
  { transcript: "看不清起伏", rule: "uncertain", expect: "clarify_breathing", needs_clarification: true },
  { transcript: "呼吸说不准", rule: "uncertain", expect: "clarify_breathing", needs_clarification: true },
  { transcript: "好像有起伏", rule: "uncertain", expect: "clarify_breathing", needs_clarification: true },
  // near-miss: uncertainty about something other than breathing
  { transcript: "我不确定该怎么办", rule: "uncertain_near_miss", expect: null, needs_clarification: null },

  // no rule at all
  { transcript: "完全不相关的一句话", rule: "none", expect: null, needs_clarification: null },
  { transcript: "", rule: "none", expect: null, needs_clarification: null },
];

// ---------------------------------------------------------------------------

async function build() {
  const classification = [];
  const seen = new Set();
  const push = (transcript) => {
    if (seen.has(transcript)) return;
    seen.add(transcript);
    classification.push(classificationFixture(transcript));
  };

  for (const transcripts of Object.values(INTENT_CORPUS)) transcripts.forEach(push);
  PARAMEDICS_NEGATION_CORPUS.forEach(push);
  RESPONSE_CHECK_CORPUS.forEach(push);
  AMBIGUITY_CORPUS.forEach(push);
  ORDER_DIVERGENCE_CORPUS.forEach(push);
  EDGE_CORPUS.forEach(push);
  for (const c of BREATHING_CORPUS) push(c.transcript);

  const resolved = [];
  for (const entry of RESOLVE_CORPUS) resolved.push(await resolveFixture(entry));

  // The phonetic net across every stage, so the gating itself is fixtured rather
  // than assumed.
  const phonetic = [];
  const phoneticTexts = [
    "出差移来了怎么办", "除颤仪在哪", "能不能婷", "我爱的可以吗",
    "急就电话要不要打", "他还能不能救回来呀", "我去拿除颤仪", "在哪里", "",
  ];
  for (const text of phoneticTexts) {
    for (const stage of Object.values(AgentStage)) {
      phonetic.push(phoneticFixture(text, stage));
    }
  }

  return {
    generator: "scripts/parity/genRoutingFixtures.mjs",
    note: "Generated from src/voice/*.js. Do not hand-edit; regenerate instead.",
    intent_aliases: INTENT_ALIASES,
    // Recorded so a rule inserted into INTENT_RULES without regenerating turns the
    // Swift suite red on the ordering itself, not just on a downstream mismatch.
    rule_order: (() => {
      const src = fs.readFileSync(path.join(REPO_ROOT, "src/voice/stt.js"), "utf8");
      const block = src.slice(src.indexOf("const INTENT_RULES = ["));
      return [...block.slice(0, block.indexOf("\n];")).matchAll(/intent:\s*"([a-z_]+)"/g)].map(
        (m) => m[1]
      );
    })(),
    classification,
    resolved,
    phonetic,
    breathing_nlu: BREATHING_CORPUS,
  };
}

const fixture = await build();
const json = JSON.stringify(fixture, null, 2) + "\n";

if (process.argv.includes("--check")) {
  const current = fs.existsSync(OUT_PATH) ? fs.readFileSync(OUT_PATH, "utf8") : "";
  if (current !== json) {
    console.error(`stale: ${path.relative(REPO_ROOT, OUT_PATH)} does not match src/voice/*.js`);
    console.error("run: node scripts/parity/genRoutingFixtures.mjs");
    process.exit(1);
  }
  console.log("routing fixtures are current");
  process.exit(0);
}

fs.mkdirSync(path.dirname(OUT_PATH), { recursive: true });
fs.writeFileSync(OUT_PATH, json);
console.log(
  `wrote ${path.relative(REPO_ROOT, OUT_PATH)}: ` +
    `${fixture.classification.length} classification, ${fixture.resolved.length} resolved, ` +
    `${fixture.phonetic.length} phonetic, ${fixture.breathing_nlu.length} breathing`
);
