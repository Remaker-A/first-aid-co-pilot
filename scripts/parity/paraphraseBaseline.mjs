#!/usr/bin/env node
//
// Measures how much of `test/fixtures/paraphrase_corpus.json` the deterministic
// router actually resolves, and which negatives it lets through.
//
// This is the baseline the iOS voice-robustness work (docs/iOS_Voice_Robustness_Plan.md)
// is measured against. It runs against the JS truth source (`src/voice/stt.js` +
// `src/voice/intentResolver.js`) rather than the Swift port on purpose: the Swift
// `IntentResolver` is a faithful port, and Node needs no simulator, so the same
// numbers can be reproduced in seconds on any machine.
//
//   node scripts/parity/paraphraseBaseline.mjs              # table + summary
//   node scripts/parity/paraphraseBaseline.mjs --misses     # also list every miss
//   node scripts/parity/paraphraseBaseline.mjs --json out.json
//
// Exit code is always 0: this reports a measurement, it does not gate. The
// pass/fail gate lives in the Swift test suite once the new layers land.

import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { classifyIntent } from "../../src/voice/stt.js";
import { resolveUserIntent } from "../../src/voice/intentResolver.js";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const CORPUS_PATH = resolve(REPO_ROOT, "test/fixtures/paraphrase_corpus.json");

// `paramedics_arrived` and the two ROSC intents alias onto themselves; the
// resolver already applies INTENT_ALIASES, so gold labels are compared after the
// same normalisation the resolver uses. Only the granular breathing spellings
// need folding here.
const GOLD_ALIASES = Object.freeze({
  normal_breathing_present: "normal_breathing",
  normal_breathing_absent: "no_normal_breathing",
  breathing_absent: "no_normal_breathing",
  unresponsive: "patient_unresponsive",
  responsive: "patient_responsive",
});

const normalize = (intent) =>
  typeof intent === "string" && intent ? GOLD_ALIASES[intent] ?? intent : null;

async function probe(text, stage) {
  const classification = classifyIntent(text);
  let resolved = null;
  let error = null;
  try {
    resolved = await resolveUserIntent({ transcript: text, stage });
  } catch (cause) {
    error = cause?.message ?? String(cause);
  }
  return {
    classify: normalize(classification?.intent),
    resolved: normalize(resolved?.intent),
    source: resolved?.source ?? null,
    needsClarification: resolved?.needsClarification ?? null,
    escalationReason: resolved?.escalationReason ?? null,
    error,
  };
}

async function run() {
  const args = new Set(process.argv.slice(2));
  const jsonIndex = process.argv.indexOf("--json");
  const jsonPath = jsonIndex >= 0 ? process.argv[jsonIndex + 1] : null;
  const showMisses = args.has("--misses");

  const corpus = JSON.parse(readFileSync(CORPUS_PATH, "utf8"));
  const report = { corpus: CORPUS_PATH, groups: [], totals: null };

  let totalPos = 0;
  let totalHit = 0;
  let totalNeg = 0;
  let totalNegLeaked = 0;
  let totalNegSkipped = 0;

  for (const group of corpus.groups) {
    const positives = [];
    for (const item of group.positives) {
      const current = await probe(item.text, item.stage);
      const gold = normalize(item.gold);
      positives.push({ ...item, gold, current, hit: current.resolved === gold });
    }

    const negatives = [];
    for (const item of group.negatives) {
      const current = await probe(item.text, item.stage);
      const forbidden = (item.must_not ?? []).map(normalize);
      // `asr_final_gate` negatives are expected to reach the router and match --
      // they are stopped one layer earlier, by muting the mic during playback.
      // Counting them as router leaks would make the number meaningless.
      const scored = item.guard === "router";
      negatives.push({
        ...item,
        current,
        scored,
        leaked: scored && forbidden.includes(current.resolved),
      });
    }

    const hits = positives.filter((p) => p.hit).length;
    const scoredNeg = negatives.filter((n) => n.scored);
    const leaks = scoredNeg.filter((n) => n.leaked);

    totalPos += positives.length;
    totalHit += hits;
    totalNeg += scoredNeg.length;
    totalNegLeaked += leaks.length;
    totalNegSkipped += negatives.length - scoredNeg.length;

    report.groups.push({
      group: group.group,
      stages: group.stages,
      positives: positives.length,
      hits,
      recall: positives.length ? hits / positives.length : 0,
      negativesScored: scoredNeg.length,
      leaks: leaks.length,
      items: { positives, negatives },
    });
  }

  report.totals = {
    positives: totalPos,
    hits: totalHit,
    recall: totalPos ? totalHit / totalPos : 0,
    negativesScored: totalNeg,
    negativesSkippedAsrGate: totalNegSkipped,
    leaks: totalNegLeaked,
  };

  const pct = (value) => `${(value * 100).toFixed(1)}%`;
  console.log("");
  console.log("意图路由基线 — test/fixtures/paraphrase_corpus.json");
  console.log("");
  console.log(
    "  " +
      "group".padEnd(16) +
      "正例".padStart(6) +
      "命中".padStart(6) +
      "召回".padStart(9) +
      "负例".padStart(6) +
      "漏防".padStart(6),
  );
  console.log("  " + "-".repeat(49));
  for (const g of report.groups) {
    console.log(
      "  " +
        g.group.padEnd(16) +
        String(g.positives).padStart(6) +
        String(g.hits).padStart(6) +
        pct(g.recall).padStart(9) +
        String(g.negativesScored).padStart(6) +
        String(g.leaks).padStart(6),
    );
  }
  console.log("  " + "-".repeat(49));
  console.log(
    "  " +
      "TOTAL".padEnd(16) +
      String(report.totals.positives).padStart(6) +
      String(report.totals.hits).padStart(6) +
      pct(report.totals.recall).padStart(9) +
      String(report.totals.negativesScored).padStart(6) +
      String(report.totals.leaks).padStart(6),
  );
  console.log("");
  console.log(
    `  另有 ${report.totals.negativesSkippedAsrGate} 条负例由 AsrFinalGate 在 router 之前拦截，不计入漏防。`,
  );

  if (report.totals.leaks > 0) {
    console.log("");
    console.log("  ⚠️ 负例漏防（这些是现存的安全缺口，改造后必须为 0）：");
    for (const g of report.groups) {
      for (const n of g.items.negatives.filter((x) => x.leaked)) {
        console.log(`     [${n.id}] "${n.text}" -> ${n.current.resolved}  (${n.reason})`);
      }
    }
  }

  if (showMisses) {
    console.log("");
    console.log("  漏判明细：");
    for (const g of report.groups) {
      const misses = g.items.positives.filter((p) => !p.hit);
      if (!misses.length) continue;
      console.log(`   · ${g.group}`);
      for (const m of misses) {
        console.log(
          `     [${m.id}] "${m.text}"  应=${m.gold}  实=${m.current.resolved ?? "—"}` +
            (m.note ? `  — ${m.note}` : ""),
        );
      }
    }
  }
  console.log("");

  if (jsonPath) {
    const out = resolve(REPO_ROOT, jsonPath);
    mkdirSync(dirname(out), { recursive: true });
    writeFileSync(out, JSON.stringify(report, null, 2) + "\n", "utf8");
    console.log(`  报告已写入 ${out}`);
    console.log("");
  }
}

run().catch((error) => {
  console.error(error);
  process.exit(1);
});
