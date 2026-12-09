// Reference implementation of the L1 stage-answer scorer.
//
// Tooling, not product code: `src/voice/` is untouched. It exists so the
// thresholds in `knowledge/stage_answers.json` can be *measured* on
// `test/fixtures/paraphrase_corpus.json` instead of guessed, and so the Swift
// port (`FirstAidRouting/StageAnswerScorer.swift`) has an executable oracle.
//
// The scorer only ever runs after the deterministic layers have all declined.
// It never overrides a confident regex / flow-fast-path / phonetic answer.

import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..");

export function loadStageAnswers(root = REPO_ROOT) {
  return JSON.parse(readFileSync(resolve(root, "knowledge/stage_answers.json"), "utf8"));
}

/**
 * Comparison form: lowercased, whitespace and punctuation removed.
 *
 * Lowercasing matters for exactly one family -- the AED phrases are authored
 * lowercase and the recogniser emits "AED". Punctuation removal matters because
 * a bigram spanning a comma ("好了，我") is not a bigram of the phrase.
 */
export function foldForScoring(text) {
  return String(text)
    .toLowerCase()
    .replace(/[\s　]+/g, "")
    .replace(/[。，、！？；：""''（）《》〈〉…—·.,!?;:()"'\[\]{}]/g, "");
}

export function bigramSet(text) {
  const set = new Set();
  for (let i = 0; i + 1 < text.length; i += 1) set.add(text.slice(i, i + 2));
  return set;
}

export function unigramSet(text) {
  return new Set(Array.from(text));
}

function intersectionSize(a, b) {
  let count = 0;
  for (const item of a) if (b.has(item)) count += 1;
  return count;
}

/**
 * How much of `phrase` is present in `text`, in [0, 1].
 *
 * The denominator is the *phrase's* n-gram set, not the text's: the question is
 * "does this known answer appear in what they said", so a short answer embedded
 * in a long sentence still scores 1.0.
 */
export function coverage(phrase, text, scoring) {
  const p = foldForScoring(phrase);
  const t = foldForScoring(text);
  if (!p) return 0;

  const pu = unigramSet(p);
  const uc = pu.size === 0 ? 0 : intersectionSize(pu, unigramSet(t)) / pu.size;

  // A one-character phrase has no bigrams, so the bigram term has nothing to say
  // about it -- the score is its unigram coverage and nothing else.
  //
  // The first draft credited it `bigramCoverage = 1`, which handed every
  // single-character phrase a floor of 0.7 *whether or not the character was
  // present*. That is how 「嗯，打了打了」 resolved to `continue_cpr` at S5: the
  // phrase 「行」 scored 0.7 against a text with no 行 in it, cleared the 0.60
  // `fact_gated` bar, and beat every real candidate.
  const pb = bigramSet(p);
  if (pb.size === 0) return uc;

  const bc = intersectionSize(pb, bigramSet(t)) / pb.size;
  return scoring.bigram_weight * bc + scoring.unigram_weight * uc;
}

function bestCoverage(phrases, text, scoring) {
  let best = 0;
  let bestPhrase = null;
  for (const phrase of phrases ?? []) {
    const value = coverage(phrase, text, scoring);
    if (value > best) {
      best = value;
      bestPhrase = phrase;
    }
  }
  return { score: best, phrase: bestPhrase };
}

/**
 * Every candidate for `stage`, scored, in declaration order with vetoes applied.
 * Thresholds are NOT applied here -- the caller does that, because it also owns
 * the guard and hedge state.
 */
export function scoreStage(text, stage, config) {
  const stageConfig = config.stages?.[stage];
  if (!stageConfig) return [];

  const scoring = config.scoring;
  const folded = foldForScoring(text);
  if (folded.length < (scoring.min_text_chars ?? 2)) return [];
  if (folded.length > (scoring.max_text_chars ?? 60)) return [];

  const results = [];
  for (const [index, answer] of (stageConfig.answers ?? []).entries()) {
    const anti = bestCoverage(answer.anti_phrases, text, scoring);
    if (anti.score >= (scoring.anti_veto_threshold ?? 0.8)) {
      results.push({
        intent: answer.intent,
        index,
        score: 0,
        vetoed: true,
        vetoedBy: anti.phrase,
        matched: null,
      });
      continue;
    }
    const hit = bestCoverage(answer.phrases, text, scoring);
    results.push({
      intent: answer.intent,
      index,
      score: hit.score,
      vetoed: false,
      vetoedBy: null,
      matched: hit.phrase,
    });
  }
  return results;
}

/**
 * The winner: highest score above its own class threshold, ties broken by
 * declaration order (which is authored so the clinically safer intent is
 * scored first).
 */
export function resolveStageAnswer(text, stage, config, risk, { guardsFired = [], hedged = false } = {}) {
  const candidates = scoreStage(text, stage, config).filter((c) => !c.vetoed);
  let winner = null;

  for (const candidate of candidates) {
    const className = classOf(candidate.intent, risk);
    const spec = className ? risk.classes[className] : null;
    if (!spec) continue;
    if (candidate.score < spec.threshold) continue;
    if (spec.blocked_by_nonassertive_guards && guardsFired.length > 0) continue;
    if (spec.requires_not_hedged && hedged) continue;
    if (
      !winner ||
      candidate.score > winner.score ||
      (candidate.score === winner.score && candidate.index < winner.index)
    ) {
      winner = { ...candidate, class: className, threshold: spec.threshold };
    }
  }
  return winner;
}

/**
 * Whether `intent` is an answer the coach's question at `stage` could have.
 *
 * The 21-rule table in `stt.js` is one flat list with no notion of stage, so it
 * routinely answers a question that was never asked: 「手动了一下」 at S2 becomes
 * `signs_of_life` (return of spontaneous circulation) rather than
 * `patient_responsive`, because `动了` appears in an unanchored alternation. The
 * union of both truth sources is used so either one vouching is enough.
 */
export function isPlausibleAtStage(intent, stage, config, nluSlots) {
  if (!intent) return true;
  const stageConfig = config.stages?.[stage];
  const answers = stageConfig?.answers;
  const allowed = nluSlots?.stages?.[stage]?.allowed_intents;
  // A stage neither source describes (S0, S9) cannot arbitrate anything.
  if (!answers && !allowed) return true;
  // Declared not-a-final-answer for this stage. Ported from
  // READINESS_FAST_PATH_OVERRIDABLE_INTENTS in src/voice/service.js -- see the
  // `overridable_intents_why` note in stage_answers.json.
  if ((stageConfig?.overridable_intents ?? []).includes(intent)) return false;
  if (answers?.some((a) => a.intent === intent)) return true;
  if (allowed?.includes(intent)) return true;
  return false;
}

export function classOf(intent, risk) {
  if (!intent) return null;
  for (const [name, spec] of Object.entries(risk.classes)) {
    if ((spec.intents ?? []).includes(intent)) return name;
  }
  for (const [name, spec] of Object.entries(risk.classes)) {
    for (const pattern of spec.intent_patterns ?? []) {
      if (new RegExp(pattern).test(intent)) return name;
    }
  }
  return risk.default_class ?? null;
}

/**
 * Validates `stage_answers.json` against `nlu_slots.json`. Returns the list of
 * (stage, intent) pairs that are not in the stage's `allowed_intents`, ignoring
 * the stages the file itself declares as exceptions.
 */
export function validateAgainstNluSlots(config, nluSlots) {
  const problems = [];
  for (const [stage, stageConfig] of Object.entries(config.stages ?? {})) {
    const allowed = nluSlots?.stages?.[stage]?.allowed_intents;
    if (!allowed) {
      problems.push({ stage, intent: null, kind: "stage_absent_from_nlu_slots" });
      continue;
    }
    for (const answer of stageConfig.answers ?? []) {
      if (!allowed.includes(answer.intent)) {
        problems.push({ stage, intent: answer.intent, kind: "intent_not_allowed" });
      }
    }
  }
  return problems;
}
