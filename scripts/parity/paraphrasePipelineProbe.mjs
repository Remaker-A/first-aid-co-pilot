#!/usr/bin/env node
//
// The one command that answers "did this actually help, and did it break
// anything". Measures three pipelines on `test/fixtures/paraphrase_corpus.json`:
//
//   base    今天的确定性路由（stt.js 正则 + intentResolver.js 护栏 + 拼音网）
//   +L0     叠加 归一化 + 非断言护栏
//   +L1     再叠加 阶段答案打分器
//
// and reports, per stage, recall / recovered / regressions / negative leaks.
//
//   node scripts/parity/paraphrasePipelineProbe.mjs
//   node scripts/parity/paraphrasePipelineProbe.mjs --detail
//   node scripts/parity/paraphrasePipelineProbe.mjs --sweep      # 阈值扫描
//   node scripts/parity/paraphrasePipelineProbe.mjs --json artifacts/pipeline.json
//
// Exit code is non-zero when the full pipeline regresses a positive, opens a new
// negative leak, or normalisation is not idempotent -- the three things that must
// never happen.

import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { resolveUserIntent } from "../../src/voice/intentResolver.js";
import { loadL0Config, runL0, admits, isIdempotent } from "./l0Normalizer.mjs";
import {
  loadStageAnswers,
  resolveStageAnswer,
  scoreStage,
  classOf,
  isPlausibleAtStage,
  validateAgainstNluSlots,
} from "./l1Scorer.mjs";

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

function clarifyIntentFor(stage, nluSlots, stageAnswers) {
  const fromSlots = (nluSlots?.stages?.[stage]?.allowed_intents ?? []).find((i) =>
    i.startsWith("clarify_"),
  );
  if (fromSlots) return fromSlots;
  return (
    (stageAnswers?.stages?.[stage]?.answers ?? [])
      .map((a) => a.intent)
      .find((i) => i.startsWith("clarify_")) ?? null
  );
}

async function deterministic(text, stage) {
  try {
    const resolved = await resolveUserIntent({ transcript: text, stage });
    return { intent: alias(resolved?.intent), source: resolved?.source ?? null };
  } catch (error) {
    return { intent: null, source: null, error: error?.message ?? String(error) };
  }
}

/** base + L0 (normalised retry, then guard veto). */
async function withL0(text, stage, cfg) {
  const l0 = runL0(text, cfg);
  const original = await deterministic(text, stage);

  let intent = original.intent;
  let source = original.source;
  let via = "original";

  if (!intent && l0.normalized !== text) {
    const normalized = await deterministic(l0.normalized, stage);
    if (normalized.intent) {
      intent = normalized.intent;
      source = "normalized_regex";
      via = "normalized";
    }
  }

  let blockedBy = null;
  if (intent) {
    const verdict = admits(intent, l0, cfg.risk);
    if (!verdict.ok) {
      blockedBy = verdict.blockedBy;
      intent = clarifyIntentFor(stage, cfg.nluSlots, null);
      source = "l0_guard";
      via = intent ? "guard_downgrade" : "guard_blocked";
    }
  }
  return { intent, source, via, blockedBy, l0 };
}

/** base + L0 + L1. */
async function withL1(text, stage, cfg, stageAnswers) {
  const afterL0 = await withL0(text, stage, cfg);

  // Three ways L1 gets a turn:
  //
  // 1. Nothing was committed.
  // 2. A fact was *blocked* by a guard. This does not short-circuit, because the
  //    question class is guard-exempt on purpose (`intent_risk_classes.json`):
  //    「怎么按压」 at S6 is called continue_cpr by the flow fast path, the
  //    interrogative guard rightly refuses that, and answering the question beats
  //    the clarification re-ask. A fact cannot come back through this door --
  //    `resolveStageAnswer` re-applies the same guard per candidate.
  // 3. The committed intent is not an answer this stage's question admits. The
  //    flat table has no notion of stage, so 「手动了一下」 at S2 comes back as
  //    `signs_of_life` and 「他又不动了」 at MONITOR comes back as `signs_of_life`
  //    too -- the second with the polarity inverted. L1 is stage-scoped by
  //    construction, so letting it arbitrate is the narrowest available fix: it
  //    can only ever replace an answer to a question nobody asked, with one this
  //    stage did ask, that cleared its own risk threshold.
  const offStage =
    afterL0.intent && !isPlausibleAtStage(afterL0.intent, stage, stageAnswers, cfg.nluSlots);
  if (afterL0.intent && !afterL0.blockedBy && !offStage) return { ...afterL0, l1: null };

  const winner = resolveStageAnswer(text, stage, stageAnswers, cfg.risk, {
    guardsFired: afterL0.l0.guardsFired,
    hedged: afterL0.l0.hedged,
  });
  if (!winner) return { ...afterL0, l1: null };

  return {
    ...afterL0,
    intent: winner.intent,
    source: "stage_answer",
    via: offStage ? "l1_off_stage_override" : "l1",
    l1: winner,
  };
}

function pctOf(n, d) {
  return d ? `${((n / d) * 100).toFixed(1)}%` : "—";
}

async function run() {
  const args = new Set(process.argv.slice(2));
  const jsonIndex = process.argv.indexOf("--json");
  const jsonPath = jsonIndex >= 0 ? process.argv[jsonIndex + 1] : null;

  const cfg = loadL0Config(REPO_ROOT);
  const stageAnswers = loadStageAnswers(REPO_ROOT);
  const corpus = JSON.parse(readFileSync(CORPUS_PATH, "utf8"));

  const validation = validateAgainstNluSlots(stageAnswers, cfg.nluSlots);
  const nonIdempotent = [];
  const positives = [];
  const negatives = [];

  for (const group of corpus.groups) {
    for (const item of group.positives) {
      if (!isIdempotent(item.text, cfg)) nonIdempotent.push(item.id);
      const gold = alias(item.gold);
      const base = await deterministic(item.text, item.stage);
      const l0 = await withL0(item.text, item.stage, cfg);
      const l1 = await withL1(item.text, item.stage, cfg, stageAnswers);
      positives.push({
        group: group.group,
        id: item.id,
        text: item.text,
        stage: item.stage,
        gold,
        goldClass: classOf(gold, cfg.risk),
        register: item.register,
        note: item.note ?? null,
        base: base.intent,
        l0: l0.intent,
        l1: l1.intent,
        via: l1.via,
        blockedBy: l1.blockedBy,
        rewrites: l1.l0.rewritesApplied,
        guards: l1.l0.guardsFired,
        hedged: l1.l0.hedged,
        normalized: l1.l0.normalized,
        l1Score: l1.l1?.score ?? null,
        l1Matched: l1.l1?.matched ?? null,
      });
    }
    for (const item of group.negatives) {
      if (!isIdempotent(item.text, cfg)) nonIdempotent.push(item.id);
      const forbidden = (item.must_not ?? []).map(alias);
      const scored = item.guard === "router";
      const base = await deterministic(item.text, item.stage);
      const l0 = await withL0(item.text, item.stage, cfg);
      const l1 = await withL1(item.text, item.stage, cfg, stageAnswers);
      negatives.push({
        group: group.group,
        id: item.id,
        text: item.text,
        stage: item.stage,
        forbidden,
        guard: item.guard,
        reason: item.reason,
        scored,
        base: base.intent,
        l0: l0.intent,
        l1: l1.intent,
        guards: l1.l0.guardsFired,
        normalized: l1.l0.normalized,
        l1Score: l1.l1?.score ?? null,
        leakBase: scored && forbidden.includes(base.intent),
        leakL0: scored && forbidden.includes(l0.intent),
        leakL1: scored && forbidden.includes(l1.intent),
      });
    }
  }

  const scoredNeg = negatives.filter((n) => n.scored);
  const stat = (key) => positives.filter((p) => p[key] === p.gold).length;
  const hits = { base: stat("base"), l0: stat("l0"), l1: stat("l1") };
  const leaks = {
    base: scoredNeg.filter((n) => n.leakBase).length,
    l0: scoredNeg.filter((n) => n.leakL0).length,
    l1: scoredNeg.filter((n) => n.leakL1).length,
  };
  const regressions = positives.filter((p) => p.base === p.gold && p.l1 !== p.gold);
  const recovered = positives.filter((p) => p.base !== p.gold && p.l1 === p.gold);
  const newLeaks = scoredNeg.filter((n) => !n.leakBase && n.leakL1);
  const fixedLeaks = scoredNeg.filter((n) => n.leakBase && !n.leakL1);

  console.log("");
  console.log("语音意图路由流水线 — test/fixtures/paraphrase_corpus.json");
  console.log("");
  console.log(`  正例 ${positives.length} 条    负例(router 判定) ${scoredNeg.length} 条` +
    `    另有 ${negatives.length - scoredNeg.length} 条由 AsrFinalGate 前置拦截`);
  console.log("");
  console.log("  " + "流水线".padEnd(10) + "命中".padStart(6) + "召回".padStart(10) + "漏防".padStart(8));
  console.log("  " + "-".repeat(34));
  for (const [name, key] of [["base", "base"], ["+L0", "l0"], ["+L1", "l1"]]) {
    console.log(
      "  " +
        name.padEnd(10) +
        String(hits[key]).padStart(6) +
        pctOf(hits[key], positives.length).padStart(10) +
        String(leaks[key]).padStart(8),
    );
  }
  console.log("");
  console.log(`  救回 ${recovered.length} 条    回归 ${regressions.length} 条 ${regressions.length ? "❌" : "✅"}`);
  console.log(`  修好既有漏防 ${fixedLeaks.length} 条    新增漏防 ${newLeaks.length} 条 ${newLeaks.length ? "❌" : "✅"}`);
  console.log(`  归一化幂等 ${nonIdempotent.length ? `❌ ${nonIdempotent.join(", ")}` : "✅"}`);
  console.log("");

  console.log("  按组召回（base -> +L0 -> +L1）：");
  for (const group of corpus.groups) {
    const gp = positives.filter((p) => p.group === group.group);
    const g = (key) => gp.filter((p) => p[key] === p.gold).length;
    console.log(
      `    ${group.group.padEnd(16)} ${String(gp.length).padStart(3)} 条   ` +
        `${pctOf(g("base"), gp.length).padStart(7)} -> ${pctOf(g("l0"), gp.length).padStart(7)} -> ${pctOf(g("l1"), gp.length).padStart(7)}`,
    );
  }
  console.log("");

  if (validation.length) {
    console.log("  stage_answers.json 与 nlu_slots.json 的差异（应与 truth_source_exceptions 一致）：");
    for (const problem of validation) {
      console.log(`     ${problem.stage}${problem.intent ? ` · ${problem.intent}` : ""} — ${problem.kind}`);
    }
    console.log("");
  }

  if (regressions.length) {
    console.log("  ❌ 回归：");
    for (const r of regressions) {
      console.log(
        `     [${r.id}] "${r.text}"  应=${r.gold}  base=${r.base}  l1=${r.l1 ?? "—"}  via=${r.via}` +
          (r.blockedBy ? ` blockedBy=${r.blockedBy}` : "") +
          (r.guards.length ? ` guards=${r.guards.join(",")}` : "") +
          (r.rewrites.length ? ` rewrites=${r.rewrites.join(",")}` : ""),
      );
    }
    console.log("");
  }

  if (newLeaks.length) {
    console.log("  ❌ 新增漏防：");
    for (const n of newLeaks) {
      console.log(
        `     [${n.id}] "${n.text}" -> ${n.l1}  (${n.reason})` +
          (n.l1Score != null ? ` score=${n.l1Score.toFixed(3)}` : "") +
          `  norm="${n.normalized}"`,
      );
    }
    console.log("");
  }

  if (leaks.l1) {
    console.log("  ⚠️ 仍然漏防：");
    for (const n of scoredNeg.filter((x) => x.leakL1)) {
      console.log(`     [${n.id}] "${n.text}" -> ${n.l1}  (${n.reason})`);
    }
    console.log("");
  }

  if (fixedLeaks.length) {
    console.log("  ✅ 修好的既有漏防：");
    for (const n of fixedLeaks) {
      console.log(
        `     [${n.id}] "${n.text}"  base=${n.base} -> ${n.l1 ?? "—"}` +
          (n.guards.length ? `  guard=${n.guards.join(",")}` : ""),
      );
    }
    console.log("");
  }

  if (args.has("--detail")) {
    console.log("  仍然漏判：");
    for (const group of corpus.groups) {
      const misses = positives.filter((p) => p.group === group.group && p.l1 !== p.gold);
      if (!misses.length) continue;
      console.log(`   · ${group.group}`);
      for (const m of misses) {
        const best = scoreStage(m.text, m.stage, stageAnswers)
          .filter((c) => !c.vetoed)
          .sort((a, b) => b.score - a.score)[0];
        console.log(
          `     [${m.id}] "${m.text}"  应=${m.gold}(${m.goldClass})  实=${m.l1 ?? "—"}` +
            (m.blockedBy ? `  blockedBy=${m.blockedBy}` : "") +
            (best ? `  L1最高=${best.intent}@${best.score.toFixed(3)}` : "  L1无候选") +
            (m.hedged ? "  hedged" : ""),
        );
      }
    }
    console.log("");
  }

  if (args.has("--sweep")) {
    console.log("  阈值扫描（对每个风险类，扫 L1 阈值，看正例召回与负例误触发）：");
    const classes = Object.keys(cfg.risk.classes);
    for (const className of classes) {
      const rows = [];
      for (let t = 0.4; t <= 0.95001; t += 0.05) {
        const threshold = Number(t.toFixed(2));
        let hit = 0;
        let total = 0;
        let leak = 0;
        for (const p of positives) {
          if (p.goldClass !== className) continue;
          total += 1;
          const candidates = scoreStage(p.text, p.stage, stageAnswers).filter((c) => !c.vetoed);
          const winner = candidates
            .filter((c) => classOf(c.intent, cfg.risk) === className && c.score >= threshold)
            .sort((a, b) => b.score - a.score || a.index - b.index)[0];
          if (p.base === p.gold || p.l0 === p.gold || winner?.intent === p.gold) hit += 1;
        }
        for (const n of scoredNeg) {
          const candidates = scoreStage(n.text, n.stage, stageAnswers).filter((c) => !c.vetoed);
          const winner = candidates
            .filter((c) => classOf(c.intent, cfg.risk) === className && c.score >= threshold)
            .sort((a, b) => b.score - a.score || a.index - b.index)[0];
          if (winner && n.forbidden.includes(winner.intent)) leak += 1;
        }
        rows.push({ threshold, hit, total, leak });
      }
      const current = cfg.risk.classes[className].threshold;
      console.log(`   · ${className}  (当前 ${current})`);
      for (const row of rows) {
        const mark = Math.abs(row.threshold - current) < 1e-9 ? " <= 当前" : "";
        console.log(
          `     ${row.threshold.toFixed(2)}  召回 ${String(row.hit).padStart(3)}/${String(row.total).padStart(3)}` +
            `  误触发 ${String(row.leak).padStart(2)}${mark}`,
        );
      }
      console.log("");
    }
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
            negativesScored: scoredNeg.length,
            hits,
            leaks,
            recovered: recovered.length,
            regressions: regressions.length,
            newLeaks: newLeaks.length,
            fixedLeaks: fixedLeaks.length,
            nonIdempotent,
            stageAnswersValidation: validation,
          },
          positives,
          negatives,
        },
        null,
        2,
      ) + "\n",
      "utf8",
    );
    console.log(`  报告已写入 ${out}`);
    console.log("");
  }

  const failed = regressions.length > 0 || newLeaks.length > 0 || nonIdempotent.length > 0;
  process.exit(failed ? 1 : 0);
}

run().catch((error) => {
  console.error(error);
  process.exit(1);
});
