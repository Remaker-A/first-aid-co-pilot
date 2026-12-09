#!/usr/bin/env node
//
// Measures what the L0 layer (transcript normalisation + non-assertive guards)
// buys over the current deterministic router, on
// `test/fixtures/paraphrase_corpus.json`.
//
// Three numbers decide whether the rule table is shippable:
//   recovered   positives the baseline missed and L0 now resolves      -> want high
//   regressions positives the baseline resolved and L0 now breaks      -> MUST be 0
//   leaks       router-guarded negatives that resolve to a forbidden   -> MUST not
//               intent                                                    increase
//
// Usage:
//   node scripts/parity/paraphraseL0Probe.mjs
//   node scripts/parity/paraphraseL0Probe.mjs --detail
//   node scripts/parity/paraphraseL0Probe.mjs --json artifacts/l0-probe.json
//
// Exits non-zero when regressions > 0 or leaks increase, so it can gate.

import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { resolveUserIntent } from "../../src/voice/intentResolver.js";
import { loadL0Config, runL0, admits, intentClassOf, isIdempotent } from "./l0Normalizer.mjs";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const CORPUS_PATH = resolve(REPO_ROOT, "test/fixtures/paraphrase_corpus.json");

const GOLD_ALIASES = Object.freeze({
  normal_breathing_present: "normal_breathing",
  normal_breathing_absent: "no_normal_breathing",
  breathing_absent: "no_normal_breathing",
  unresponsive: "patient_unresponsive",
  responsive: "patient_responsive",
});
const alias = (intent) =>
  typeof intent === "string" && intent ? GOLD_ALIASES[intent] ?? intent : null;

/** The stage's clarification intent, when it has one. Guard hits land here. */
function clarifyIntentFor(stage, nluSlots) {
  const allowed = nluSlots?.stages?.[stage]?.allowed_intents ?? [];
  return allowed.find((intent) => intent.startsWith("clarify_")) ?? null;
}

async function baselineIntent(text, stage) {
  try {
    const resolved = await resolveUserIntent({ transcript: text, stage });
    return { intent: alias(resolved?.intent), source: resolved?.source ?? null };
  } catch (error) {
    return { intent: null, source: null, error: error?.message ?? String(error) };
  }
}

/**
 * The proposed pipeline. Mirrors what `IntentResolver.resolve` will do once L0
 * lands: try the original text first, fall back to the normalised text, then let
 * the guards veto a fact the utterance did not actually assert.
 */
async function l0Intent(text, stage, config) {
  const l0 = runL0(text, config);
  const fromOriginal = await baselineIntent(text, stage);

  let intent = fromOriginal.intent;
  let source = fromOriginal.source;
  let via = "original";
  if (!intent && l0.normalized !== text) {
    const fromNormalized = await baselineIntent(l0.normalized, stage);
    if (fromNormalized.intent) {
      intent = fromNormalized.intent;
      source = fromNormalized.source;
      via = "normalized";
    }
  }

  let blockedBy = null;
  if (intent) {
    const verdict = admits(intent, l0, config.risk);
    if (!verdict.ok) {
      blockedBy = verdict.blockedBy;
      intent = clarifyIntentFor(stage, config.nluSlots);
      via = intent ? "guard_downgrade" : "guard_blocked";
      source = "l0_guard";
    }
  }

  return { intent, source, via, blockedBy, l0 };
}

async function run() {
  const args = new Set(process.argv.slice(2));
  const jsonIndex = process.argv.indexOf("--json");
  const jsonPath = jsonIndex >= 0 ? process.argv[jsonIndex + 1] : null;
  const detail = args.has("--detail");

  const config = loadL0Config(REPO_ROOT);
  const corpus = JSON.parse(readFileSync(CORPUS_PATH, "utf8"));

  const rows = [];
  const nonIdempotent = [];

  for (const group of corpus.groups) {
    for (const item of group.positives) {
      if (!isIdempotent(item.text, config)) nonIdempotent.push(item.id);
      const gold = alias(item.gold);
      const before = await baselineIntent(item.text, item.stage);
      const after = await l0Intent(item.text, item.stage, config);
      rows.push({
        kind: "positive",
        group: group.group,
        id: item.id,
        text: item.text,
        stage: item.stage,
        gold,
        goldClass: intentClassOf(gold, config.risk),
        register: item.register,
        note: item.note ?? null,
        before: before.intent,
        after: after.intent,
        via: after.via,
        blockedBy: after.blockedBy,
        rewrites: after.l0.rewritesApplied,
        guards: after.l0.guardsFired,
        hedged: after.l0.hedged,
        normalized: after.l0.normalized,
        hitBefore: before.intent === gold,
        hitAfter: after.intent === gold,
      });
    }

    for (const item of group.negatives) {
      if (!isIdempotent(item.text, config)) nonIdempotent.push(item.id);
      const forbidden = (item.must_not ?? []).map(alias);
      const before = await baselineIntent(item.text, item.stage);
      const after = await l0Intent(item.text, item.stage, config);
      rows.push({
        kind: "negative",
        group: group.group,
        id: item.id,
        text: item.text,
        stage: item.stage,
        forbidden,
        guard: item.guard,
        reason: item.reason,
        scored: item.guard === "router",
        before: before.intent,
        after: after.intent,
        via: after.via,
        blockedBy: after.blockedBy,
        guards: after.l0.guardsFired,
        normalized: after.l0.normalized,
        leakBefore: item.guard === "router" && forbidden.includes(before.intent),
        leakAfter: item.guard === "router" && forbidden.includes(after.intent),
      });
    }
  }

  const positives = rows.filter((r) => r.kind === "positive");
  const negatives = rows.filter((r) => r.kind === "negative" && r.scored);

  const hitBefore = positives.filter((r) => r.hitBefore).length;
  const hitAfter = positives.filter((r) => r.hitAfter).length;
  const recovered = positives.filter((r) => !r.hitBefore && r.hitAfter);
  const regressions = positives.filter((r) => r.hitBefore && !r.hitAfter);
  const leaksBefore = negatives.filter((r) => r.leakBefore);
  const leaksAfter = negatives.filter((r) => r.leakAfter);
  const leaksFixed = negatives.filter((r) => r.leakBefore && !r.leakAfter);
  const leaksNew = negatives.filter((r) => !r.leakBefore && r.leakAfter);

  const pct = (n, d) => (d ? `${((n / d) * 100).toFixed(1)}%` : "—");

  console.log("");
  console.log("L0（归一化 + 非断言护栏）效果 — test/fixtures/paraphrase_corpus.json");
  console.log("");
  console.log(`  正例          ${positives.length} 条`);
  console.log(
    `  召回          ${hitBefore} -> ${hitAfter}   (${pct(hitBefore, positives.length)} -> ${pct(hitAfter, positives.length)})`,
  );
  console.log(`  救回          ${recovered.length} 条`);
  console.log(`  回归          ${regressions.length} 条   ${regressions.length ? "❌ 必须为 0" : "✅"}`);
  console.log("");
  console.log(`  负例(router)  ${negatives.length} 条`);
  console.log(`  漏防          ${leaksBefore.length} -> ${leaksAfter.length}   (修好 ${leaksFixed.length}，新增 ${leaksNew.length})`);
  console.log(`  幂等          ${nonIdempotent.length ? `❌ ${nonIdempotent.length} 条不幂等: ${nonIdempotent.join(", ")}` : "✅ 全部幂等"}`);
  console.log("");

  console.log("  按组：");
  console.log(
    "    " + "group".padEnd(16) + "正例".padStart(6) + "前".padStart(6) + "后".padStart(6) + "救回".padStart(6) + "回归".padStart(6),
  );
  for (const group of corpus.groups) {
    const gp = positives.filter((r) => r.group === group.group);
    const b = gp.filter((r) => r.hitBefore).length;
    const a = gp.filter((r) => r.hitAfter).length;
    console.log(
      "    " +
        group.group.padEnd(16) +
        String(gp.length).padStart(6) +
        String(b).padStart(6) +
        String(a).padStart(6) +
        String(gp.filter((r) => !r.hitBefore && r.hitAfter).length).padStart(6) +
        String(gp.filter((r) => r.hitBefore && !r.hitAfter).length).padStart(6),
    );
  }
  console.log("");

  if (regressions.length) {
    console.log("  ❌ 回归（L0 把原本对的搞坏了）：");
    for (const r of regressions) {
      console.log(
        `     [${r.id}] "${r.text}"  应=${r.gold}  前=${r.before}  后=${r.after ?? "—"}` +
          `  via=${r.via}${r.blockedBy ? ` blockedBy=${r.blockedBy}` : ""}` +
          (r.rewrites.length ? `  rewrites=${r.rewrites.join(",")}` : "") +
          (r.guards.length ? `  guards=${r.guards.join(",")}` : ""),
      );
    }
    console.log("");
  }

  if (leaksNew.length) {
    console.log("  ❌ 新增漏防（L0 打开了新的安全缺口）：");
    for (const r of leaksNew) {
      console.log(`     [${r.id}] "${r.text}" -> ${r.after}  (${r.reason})  norm="${r.normalized}"`);
    }
    console.log("");
  }

  if (leaksAfter.length) {
    console.log("  ⚠️ 仍然漏防（L0 之后仍未挡住，留给 L1/L4）：");
    for (const r of leaksAfter) {
      console.log(`     [${r.id}] "${r.text}" -> ${r.after}  (${r.reason})`);
    }
    console.log("");
  }

  if (leaksFixed.length) {
    console.log("  ✅ L0 修好的既有漏防：");
    for (const r of leaksFixed) {
      console.log(`     [${r.id}] "${r.text}"  前=${r.before} -> 后=${r.after ?? "—"}  guard=${r.guards.join(",")}`);
    }
    console.log("");
  }

  if (detail) {
    console.log("  仍然漏判的正例（留给 L1 阶段答案词表）：");
    for (const group of corpus.groups) {
      const misses = positives.filter((r) => r.group === group.group && !r.hitAfter);
      if (!misses.length) continue;
      console.log(`   · ${group.group}`);
      for (const m of misses) {
        console.log(
          `     [${m.id}] "${m.text}"  应=${m.gold}(${m.goldClass})  实=${m.after ?? "—"}` +
            (m.blockedBy ? `  blockedBy=${m.blockedBy}` : "") +
            (m.normalized !== m.text ? `  norm="${m.normalized}"` : ""),
        );
      }
    }
    console.log("");
    console.log("  L0 救回的正例：");
    for (const r of recovered) {
      console.log(`     [${r.id}] "${r.text}" -> ${r.after}  norm="${r.normalized}"  rewrites=${r.rewrites.join(",")}`);
    }
    console.log("");
  }

  if (jsonPath) {
    const out = resolve(REPO_ROOT, jsonPath);
    mkdirSync(dirname(out), { recursive: true });
    writeFileSync(
      out,
      JSON.stringify(
        {
          corpus: CORPUS_PATH,
          totals: {
            positives: positives.length,
            hitBefore,
            hitAfter,
            recovered: recovered.length,
            regressions: regressions.length,
            negativesScored: negatives.length,
            leaksBefore: leaksBefore.length,
            leaksAfter: leaksAfter.length,
            nonIdempotent,
          },
          rows,
        },
        null,
        2,
      ) + "\n",
      "utf8",
    );
    console.log(`  报告已写入 ${out}`);
    console.log("");
  }

  const failed = regressions.length > 0 || leaksNew.length > 0 || nonIdempotent.length > 0;
  process.exit(failed ? 1 : 0);
}

run().catch((error) => {
  console.error(error);
  process.exit(1);
});
