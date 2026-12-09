// Reference implementation of the L0 transcript-normalisation layer.
//
// This is tooling, not product code: `src/voice/` is untouched. It exists so the
// rule table in `knowledge/transcript_normalization.json` can be iterated in
// seconds against `test/fixtures/paraphrase_corpus.json`, and so the Swift port
// (`FirstAidRouting/TranscriptNormalizer.swift`) has an executable oracle to
// match rather than a prose spec.
//
// Contract, in the order the Swift must apply it:
//   1. strip fillers                     -> `stripped`
//   2. evaluate the non-assertive guards on `stripped` (NOT on the rewritten
//      text: a rewrite may turn a question into something that reads like an
//      assertion, and the guard has to see the original mood)
//   3. apply the rewrites in array order -> `normalized`
//
// `normalized` is only ever fed to the classifier. The original transcript is
// what gets logged and what reaches the reducer.

import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..");

export function loadL0Config(root = REPO_ROOT) {
  return {
    normalization: JSON.parse(
      readFileSync(resolve(root, "knowledge/transcript_normalization.json"), "utf8"),
    ),
    risk: JSON.parse(readFileSync(resolve(root, "knowledge/intent_risk_classes.json"), "utf8")),
    nluSlots: JSON.parse(readFileSync(resolve(root, "knowledge/nlu_slots.json"), "utf8")),
  };
}

// MARK: - Normalisation

function stripFillers(text, fillers) {
  let out = text;
  for (const filler of fillers) {
    // Plain substring removal, not a regex: the filler list contains characters
    // that are regex-significant (the ellipsis is not, but keeping this literal
    // means the table can grow without escaping rules).
    out = out.split(filler).join("");
  }
  // Collapse whitespace and the comma runs a removed filler leaves behind
  // ("嗯，那个，除颤的东西，来了" -> "，，除颤的东西，来了").
  return out.replace(/[，,]{2,}/g, "，").replace(/^[，,\s]+/, "").replace(/\s+/g, " ").trim();
}

function applyRewrite(text, rule) {
  const flags = rule.from.includes("$") ? "gu" : "gu";
  const regex = new RegExp(rule.from, flags);
  if (rule.to === "@map") {
    return text.replace(regex, (match) => rule.map?.[match] ?? match);
  }
  return text.replace(regex, rule.to);
}

export function applyRewrites(text, rewrites) {
  let out = text;
  const applied = [];
  for (const rule of rewrites) {
    if (rule.repeat_until_stable) {
      const maxPasses = rule.max_passes ?? 3;
      for (let pass = 0; pass < maxPasses; pass += 1) {
        const next = applyRewrite(out, rule);
        if (next === out) break;
        out = next;
        if (!applied.includes(rule.id)) applied.push(rule.id);
      }
      continue;
    }
    const next = applyRewrite(out, rule);
    if (next !== out) {
      out = next;
      applied.push(rule.id);
    }
  }
  return { text: out, applied };
}

// MARK: - Guards

export function evaluateGuards(text, guards) {
  const fired = [];
  for (const [name, guard] of Object.entries(guards)) {
    if (name === "description") continue;
    if (name === "temporal_contrast") {
      const past = (guard.past ?? []).some((marker) => text.includes(marker));
      const present = (guard.present ?? []).some((marker) => text.includes(marker));
      if (past && present) fired.push(name);
      continue;
    }
    for (const pattern of guard.patterns ?? []) {
      if (new RegExp(pattern, "u").test(text)) {
        fired.push(name);
        break;
      }
    }
  }
  return fired;
}

export function isHedged(text, nluSlots) {
  const markers = nluSlots?.escalation_markers?.uncertain ?? [];
  return markers.some((marker) => text.toLowerCase().includes(String(marker).toLowerCase()));
}

// MARK: - Risk classes

export function intentClassOf(intent, risk) {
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
 * Whether `intent` may be committed given the guards that fired and whether the
 * utterance was hedged. Returns `{ ok, blockedBy }`.
 */
export function admits(intent, { guardsFired, hedged }, risk) {
  const className = intentClassOf(intent, risk);
  const spec = className ? risk.classes[className] : null;
  if (!spec) return { ok: true, blockedBy: null, class: className };
  if (spec.blocked_by_nonassertive_guards && guardsFired.length > 0) {
    return { ok: false, blockedBy: guardsFired[0], class: className };
  }
  if (spec.requires_not_hedged && hedged) {
    return { ok: false, blockedBy: "hedged", class: className };
  }
  return { ok: true, blockedBy: null, class: className };
}

// MARK: - Entry point

export function runL0(text, config = loadL0Config()) {
  const { normalization, nluSlots } = config;
  const stripped = stripFillers(text, normalization.fillers ?? []);
  const guardsFired = evaluateGuards(stripped, normalization.nonassertive_guards ?? {});
  const { text: normalized, applied } = applyRewrites(stripped, normalization.rewrites ?? []);
  return {
    original: text,
    stripped,
    normalized,
    rewritesApplied: applied,
    guardsFired,
    hedged: isHedged(stripped, nluSlots),
  };
}

/** Idempotence check: normalising an already-normalised string is a no-op. */
export function isIdempotent(text, config = loadL0Config()) {
  const once = runL0(text, config).normalized;
  const twice = runL0(once, config).normalized;
  return once === twice;
}
