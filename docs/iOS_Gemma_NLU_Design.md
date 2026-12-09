# iOS 端侧 Gemma 意图理解（NLU）设计文档

> 状态：**多阶段版已实现** · 初稿 2026-08-08 · 更新 2026-08-11
> 当前范围：iOS S1/S2/S3/S5/S6/S7/S8 阶段化 NLU、定向确认、开放问答、主动润色、S9 交接叙述。下文保留了最初 S3-only 设计作为演进记录；以本节和代码为准。

## 0. 2026-08-11 多阶段实现基线

当前 iOS 端侧不再是“只在 S3 做呼吸兜底”。医疗流程仍由状态机唯一控制，Gemma 通过四类受控 seam 覆盖完整演示链路：

| seam | Gemma 做什么 | 规则/守卫仍负责什么 |
| --- | --- | --- |
| `stageIntent` | 在当前阶段闭集标签中理解口语 | 确定性命中优先；阶段、写回权限、direct/confirm/clarify 由 policy 决定 |
| `openQuestion` | 在规则首答后补充一个受锚点约束的句子 | 首答立即展示/播报；失败不改变首答 |
| `proactivePolish` | 自然化 AED、换手、安抚提示 | `ProactiveCoach` 决定时机；失败使用不可变模板 |
| `handoverNarrative` | 把确定性报告改写成单段口头交接 | 报告先生成；格式、数字白名单、禁忌话术和 `ActionValidator` 再校验 |

阶段 NLU 的唯一真值源是 `knowledge/gemma_stage_nlu_policy.json`。它必须与同阶段 `nlu_slots.json.allowed_intents` 完全相容，否则整张表 fail closed。`none` 只表示不匹配，不是业务意图；成人/儿童判断、诊断、工具、stage 和任意未列标签都不能写回。

当前回合顺序固定为：确定性规则/词表/拼音/小模型 → 开放问答规则首答及异步补充 → 允许阶段的 Gemma NLU → L3 澄清。S7/S8 同步等待恒为 0ms；S1/S2/S3/S5/S6 在 nominal/fair 下普通构建最多等 700ms，`GemmaDemo` 最多等 1200ms。后台迟到结果只写 stage-aware cache，不弹迟到确认卡。

NLU cache key 是 `<stage.rawValue> + U+001F + <trimmed transcript>`，继续维持 64 条、5 分钟 TTL、每分钟 10 次和 in-flight 去重。模型结果必须是清理引号/围栏/首尾标点后与本阶段标签精确相等的单标签；多行、JSON、解释文本、多标签和危险 token 全部拒绝。

`direct` 候选用 `EventSource.gemmaNlu` 写回且不显式传 confidence，由 reducer 使用 0.75 strong floor。`confirm` 候选 8 秒内只接受“是/对/确认/没错”或“不是/不对/取消/听错了”；确认后使用 `EventSource.userConfirmedGemma`、confidence 1.0，并保留 candidate id、标签、原 transcript 和确认方式。阶段变化、critical guidance、会话结束、否认或超时都不能推进状态。

所有四类 seam 共享一个 `LiteRTInferenceRunner` 和一个 `PriorityScheduler`，顺序为 NLU 0、开放问答 1、交接 2、主动润色 3。`GemmaDemo` configuration 通过生成的 Info.plist 键默认全开；普通 Debug/Release 默认全关。诊断页以统一 `GemmaActivityEvent` 展示最近 50 条及 started/accepted/confirmed/rejected/fallback 计数。

> **2026-08-10 更新纪要。** 本文初稿写于 Phase 1/2 落地之前，其中三处已被代码推翻，读之前先看这里：
>
> 1. **Phase 1、2 已完成**（§10）。`EdgeNluPolicy` / `NluResponseGuard` / `PromptTokenGuard` / `NluCoordinator` / `PriorityScheduler` / `GemmaNLUEngine` 全部在 `GemmaRunnerCore` 且有单测；`IntentSource.gemmaNlu`、`EventSource.gemmaNlu`、6 个 `NluFallbackReason`、`SessionReducer` 的 0.75 floor 也都已落地。
> 2. **§8.3 的「v1 走方案 A」作废。** 代码走的是方案 B——`InferenceRunner` 协议已把引擎所有权从 `@MainActor` 拆出，`LiteRTInferenceRunner`（`GemmaRunnerLiteRT` target）是它的 actor 实现。NLU 推理不再 hop 主线程。
> 3. **编排点不是 `DispatchViewModel`。** 那是 canned preset 的 demo 死路，从不调 `IntentResolver`。真正的编排点是 `FirstAidLiveUI/LiveSessionViewModel`，§4 / §10 Phase 4 / 附录 A 已相应更正。

---

## 1. 背景与目标

first-aid-co-pilot 是一个 CPR 辅导 copilot。它的意图理解（NLU）有**三条同源但不同的路径**，理解它们的差异是本设计的前提：

| 路径 | 运行位置 | 输出形态 | 置信门槛 | 状态机影响 |
|---|---|---|---|---|
| **云端 JS** | Node voice-service | 富 JSON `{intent, slots:{value,confidence}, overall_confidence, needs_clarification, reason}` | `cpr_trigger_floor = 0.78`（`gateSlots` 强制） | 可直接写 confirmed fact |
| **Android 端侧** | On-device Gemma (LiteRT-LM) | slim 纯文本，单个英文标签 | `NLU_LABEL_CONFIDENCE = 0.7`（固定默认） | 仅作 intent hint，异步修正下一轮 |
| **iOS 端侧（本设计）** | On-device Gemma (LiteRT-LM) | slim 纯文本，单个英文标签（**字节级对齐 Android**） | `0.7`（移植 Android） | 接入 `source="gemma_nlu"` → `SessionReducer` 的 `0.75` 强门槛 |

iOS 是 Android 端侧 app 的**第三个 peer**。它的 seam 身份、延迟预算、prompt 文本必须与 Android 对齐——不是与 Node 桌面 spec 对齐。Node 的 `600/1000/1200ms` 是另一层，**本设计不使用**。

### 设计原则（沿用 Android 端侧的工程取舍）

1. **确定性先行，Gemma 异步增强。** Gemma 永远不在关键热路径上。regex + 音形路由先给出确定性答案，Gemma 只在两者都 miss 时异步解析，结果用于**修正下一轮**的 intent hint，绝不在当前轮阻塞。
2. **输出最小化。** 端侧延迟由**输出 token 数**主导（实测：同样的内容，fenced 多行 JSON ~8s，单行纯文本 ~3s）。所以模型只输出一个英文标签，harness 拥有所有结构（intent 匹配、安全红线、slot 映射）。
3. **硬性安全规则不教给模型，由 guard 在生成后确定性强制。** 模型可能过度积极或格式错误，guard 拒绝后 caller 说出确定性 fallback。
4. **阶段门控（stage-gate）。** v1 仅 `S3_CHECK_BREATHING` 阶段允许 NLU，闭集 6 个标签。阶段外直接 decline（热路径已确定性提交）。
5. **KV-cache 隔离。** 每次调用一个全新 `Conversation`（Android 在 `finally` 里 close），避免跨调用泄漏 KV-cache 状态。

### 目标

- 把 Android `EdgeGemmaAgent.resolveIntent` + `OnDeviceGemmaDriver.generate` + `EdgeGuidanceGuard.validateNluText` + `EdgeNluPolicy` + `LiveNluCoordinator` 移植到 iOS。
- 复用已验证的 `GemmaRunner` `FeasibilityEngine` 生命周期 + 字节级对齐的 `SeamPromptBuilder`。
- 接入 `FirstAidCore.IntentResolver`：补 `IntentSource.gemmaNlu`、扩展 `NluFallbackReason`、把异步解析结果以 `source="gemma_nlu"` 写回，激活 `SessionReducer.userConfidence` 的 `0.75` 强门槛。
- 关闭 4 个已核实的缺口（见 §7）。

---

## 2. 原仓库方案对比（云端 vs Android 端侧）

### 2.1 云端 JS 路径（`src/voice/intentResolver.js` + `src/gemma/nluResponseParser.js`）

- `resolveUserIntent`（`intentResolver.js:113`）：完整升级流程。regex → 音形 → 模型。
- `gateSlots`（`:400`）+ `confidenceFloorForSlot`（`:424`）：对 **CPR 触发类 slot**（`cpr_trigger_value === value`）强制 `cpr_trigger_floor = 0.78`，低于 0.78 的 slot 被 nullify 成 `{value: null, confidence}`。
- `parseGemmaNluResponse`（`nluResponseParser.js`）：富 JSON 解析。`DISALLOWED_OUTPUT_FIELDS` 含 `suspected_cardiac_arrest`、`stage`、`tool_action`、`tts` 等。`resolveSlotFloor`（`:185`）对 CPR-trigger slot 返回 0.78，`normalizeSlots` nullify 低于门槛的 slot。

**关键：0.78 门槛是云端/JS 专属。** 它存在于 `gateSlots`（`intentResolver.js`）和 `resolveSlotFloor`（`nluResponseParser.js`），两者都是 cloud JSON 路径。Android 端侧 slim-label 路径**完全不经过这两个函数**。

### 2.2 Android 端侧路径（`live/edge/`）

```
LiveSessionViewModel.submitLiveText
  → explicitMatch / inferLiveFastIntent / LivePhoneticIntentRouter  (确定性，热路径)
  → nluCoordinator.cachedIntent(transcript)                          (LRU 缓存命中)
  → intent_hint metadata                                              (本轮提交)
  ─── 异步 ───
  nluCoordinator.beginResolve(transcript)  → key?
    → edgeGemmaAgent.resolveIntent(LiveNluRequest)
        → EdgeNluPolicy.forStage(stage)            (阶段门控，仅 S3)
        → promptBuilder.nluPrompt(stage, transcript, allowedIntents)
        → enqueue(PRIORITY_NLU, prompt, nluTimeoutMs)   (优先级队列)
        → guard.validateNluText(text, allowedIntents)    (红线 + 标签匹配)
        → LiveNluResolution{intent, confidence, needsClarification}
    → nluCoordinator.completeResolve(key, match)    (写 LRU 缓存)
```

**关键常量（已逐行核实，`2026-08-08`）：**

- `NLU_LABEL_CONFIDENCE = 0.7`（`EdgeGuidanceGuard.kt:352`）——非 clarify 标签的固定置信度。
- `EdgeNluPolicy`（`EdgeGemmaAgent.kt:529`）：仅 `S3_CHECK_BREATHING`，6 个允许标签：`no_normal_breathing / normal_breathing / normal_breathing_absent / normal_breathing_present / agonal_breathing / clarify_breathing`。
- `validateNluText`（`EdgeGuidanceGuard.kt:198`）：先无条件红线 `suspected_cardiac_arrest`（raw output 包含即拒），再 `cleanLabelText`，再 `allowedIntents` 精确匹配 → 子串包含匹配；`clarify` 前缀 → `confidence=0.0, needsClarification=true`。
- 优先级队列（`EdgeGemmaAgent.kt:441-444`）：`PRIORITY_NLU=0 < PRIORITY_OPEN_QUESTION=1 < PRIORITY_PROACTIVE=2`（min-heap，`maxQueueDepth=4`，超深即丢）。
- `LiveNluCoordinator`（`LiveNluCoordinator.kt`）：LRU 缓存 `64 条 / 5min TTL`，每分钟预算 `10 次`（滑动窗口），in-flight dedup（同一 transcript 不重复解析）。`toFastIntentMatch()` 在 `needsClarification` 时 decline，不缓存为硬 intent。
- `OnDeviceGemmaDriver.estimateTokenCount`（`:359`）：`CJK_TOKENS_PER_CHAR=1.2`，`OTHER_CHARS_PER_TOKEN=3.0`，CJK codepoint 范围 `0x3000-0x303F / 0x3400-0x9FFF / 0xF900-0xFAFF / 0xFF00-0xFFEF / 0x20000-0x2FA1F`。prompt 估算 > `promptTokenBudget`(256) 时**在 engine 调用前**返回 `"prompt_too_long"`，不触碰 native 库。
- `EdgeGemmaFeatureFlags`（`:479`）：全部默认 `false`（`DISABLED`）。`nluActive = enabled && nluEnabled`。

---

## 3. 关键结论：0.78 置信门槛不是 iOS 端侧的致命风险

这是本次设计核实最重要的发现，必须显式记录，避免后续误把 0.78 当成端侧门槛。

### 3.1 问题陈述

> 「端侧 NLU 给 `no_normal_breathing` 标签固定置信度 0.7，低于云端的 `cpr_trigger_floor=0.78`。一旦这个 0.7 的 fact 被写进 `SessionState`，`CprStartRule` 会不会据此错误启动 CPR？这是不是致命风险？」

### 3.2 核实结论：**非问题，按 Android 原样移植即可**

逐层验证 iOS Swift 代码：

1. **`CprStartRule.decide(_ state:)` 是 confirmed facts 的纯函数，不读任何置信门槛。**（`CprStartRule.swift:45`）
   - 它只读 `FactSlot.resolved == true/false`。`strongConfidenceFloor`、`cpr_trigger_floor`、`NLU_LABEL_CONFIDENCE` 都不出现在这个函数里。
   - 注释（`:9-10`）明确：「Deliberately kept as a pure function of confirmed facts with no model in the loop. Gemma can reword the instruction that results, but cannot influence this.」

2. **置信门槛在 `FactArbitration`，是 `0.6 / 0.75`，不是 `0.78`。**（`FactArbitration.swift:15,19`）
   - `conflictConfidenceFloor = 0.6`（任一侧 ≥ 0.6 即记录冲突 → 强制 recheck）。
   - `strongConfidenceFloor = 0.75`（existing 仅在 ≥ 0.75 且严格更置信时才保留，否则 newer observation 胜出）。
   - **没有 0.78。**

3. **`SessionReducer.userConfidence` 给 `gemma_nlu` source 记 `0.75` 强门槛，不是 0.7，也不是 0.78。**（`SessionReducer.swift:142-145`）
   ```swift
   static func userConfidence(_ event: PerceptionEvent) -> Double? {
       if let confidence = numberOrNil(event.userInput?.confidence) { return confidence }
       return userSource(event) == "gemma_nlu" ? strongConfidenceFloor : nil
   }
   ```
   - 即：端侧 NLU 报告的置信度（0.7）**被忽略**；`gemma_nlu` source 的 event 一律记 `0.75`。这是 JS 的刻意设计——「Gemma's NLU reports no per-turn confidence, so an unscored `gemma_nlu` turn is credited with the strong floor (0.75) rather than 0」。
   - 注意：`"gemma_nlu"` 这个 source 字符串在当前 iOS 是**死代码**——`IntentSource` 没有 `.gemmaNlu` case，所以现在没有任何路径会写入这个 source。它**只在 Gemma NLU 路径被接通后才会激活**。本设计就是接通它的工作。

4. **0.78 门槛是 cloud/JS 专属。** 只存在于 `gateSlots`（`intentResolver.js`）和 `resolveSlotFloor`（`nluResponseParser.js`），都是 cloud JSON 路径。Android 端侧 slim-label 路径完全不经过这两个函数。

### 3.3 端到端语义

一个 0.7-confidence 的端侧 NLU 标签（如 `no_normal_breathing`）被写成 confirmed fact 后：

- 通过 `IntentResolver.slotsFromIntent` 映射成 `["normal_breathing": .known(false)]`（`agonal_breathing` 还会多写一个 slot）。
- 进入 `SessionReducer.reduceUserIntent` → `applyFact` → `FactArbitration.arbitrate`。
- 因为 source 是 `gemma_nlu`，confidence 被记为 `0.75`（≥ `strongConfidenceFloor`），所以它能站住脚、能触发冲突记录。
- `CprStartRule.decide` 看到 `normalBreathing.resolved == false`（且 unresponsive、adult），返回 `.startCpr`。

**这跟 Android 端侧的行为完全一致，是 by design 的。** Android 端侧本就比云端更激进（0.7 < 0.78），但它被三道闸门约束：
- **阶段门控**（仅 S3）；
- **regex + 音形 miss 前置条件**（确定性路径先 miss 才轮到 Gemma）；
- **确定性 fast path 永不升级**（flow/phonetic hit 直接提交，不进 NLU）。

iOS 移植后享有同样的三道闸门。**无需引入 0.78，无需在端侧加额外置信门槛。** 如果未来要收紧，正确位置是在 `EdgeNluPolicy`（缩窄允许标签集）或 `NluResponseGuard`（拒绝低质量标签），**不是**在 `CprStartRule`（它必须保持纯函数）。

---

## 4. iOS 设计总览

```
┌─────────────────────────────────────────────────────────────────┐
│ FirstAidLiveUI.LiveSessionViewModel  ← 编排点（不是 DispatchViewModel）│
│   热路径：transcript → IntentResolver.resolve (同步, 确定性)     │
│           → commitTranscriptTurn → GuidanceDispatcher            │
│           → escalated 时读 LiveNluAugmenting.cachedIntentLabel   │
│             (同步！命中则改发 source=gemma_nlu 的 event)          │
│   异步：  noteDeterministicMiss → NluCoordinator.beginResolve    │
│           → GemmaNLUEngine.resolveIntent                         │
│           → NluCoordinator.completeResolve (写 LRU + 主 actor 镜像)│
└─────────────────────────────────────────────────────────────────┘
        │                                          │
        │ FirstAidCore (纯 Swift, 无 Apple 框架)   │ GemmaRunner (LiteRT-LM)
        ▼                                          ▼
┌──────────────────────────────┐   ┌──────────────────────────────────┐
│ IntentResolver               │   │ GemmaNLUEngine                    │
│  + IntentSource.gemmaNlu ★   │   │  (port EdgeGemmaAgent.resolveIntent)│
│  + NluFallbackReason 扩展 ★  │   │  → SeamPromptBuilder.nluPrompt    │
│  resolve() 仍同步确定性      │   │  → PriorityScheduler (PRIORITY_NLU)│
│  shouldEscalate() 决定是否   │   │  → FeasibilityEngine.runSeam      │
│    触发异步 NLU              │   │    + estimateTokenCount guard ★   │
└──────────────────────────────┘   │  → NluResponseGuard.validate      │
        │                          │    (port EdgeGuidanceGuard)       │
        │ source="gemma_nlu"       │  → EdgeNluPolicy.forStage          │
        │ 写回 PerceptionEvent     └──────────────────────────────────┘
        ▼
┌──────────────────────────────┐   ┌──────────────────────────────────┐
│ SessionReducer               │   │ NluCoordinator                    │
│  userConfidence → 0.75 (gemma)│   │  (port LiveNluCoordinator)        │
│  reduceUserIntent → applyFact │   │  LRU 64/5min + 10/min + dedup     │
│  FactArbitration 0.6/0.75    │   └──────────────────────────────────┘
│  CprStartRule.decide (纯函数) │
└──────────────────────────────┘

★ = 本设计新增/必须关闭的缺口
```

**关键边界：**
- `FirstAidCore` 保持「零依赖、无 Apple 框架」的编译期边界（`Package.swift` 注释明示）。**Gemma runtime 不能进 FirstAidCore。** 它只声明协议（`NluResolver`），实现住在 `GemmaRunner`。
- `GemmaRunner` 当前是独立 Xcode app + `GemmaRunnerCore` SPM 库。NLU 引擎实现放在 `GemmaRunnerCore`（可被 app 和未来 FirstAidCore 通过协议消费）或 `GemmaRunner` app 层。

---

## 5. 组件设计

### 5.1 `EdgeNluPolicy`（移植，纯数据）

直接移植 `EdgeGemmaAgent.kt:529`。纯 Swift，可放 `GemmaRunnerCore` 或 `FirstAidRouting`。

```swift
public enum EdgeNluPolicy {
    public struct StageNlu: Sendable, Equatable {
        public let allowedIntents: [String]
    }

    private static let byStage: [String: StageNlu] = [
        "S3_CHECK_BREATHING": StageNlu(allowedIntents: [
            "no_normal_breathing", "normal_breathing",
            "normal_breathing_absent", "normal_breathing_present",
            "agonal_breathing", "clarify_breathing",
        ])
    ]

    public static func forStage(_ stage: String?) -> StageNlu? {
        stage.flatMap { byStage[$0] }
    }
}
```

阶段外返回 `nil` → 引擎 decline。v1 不放宽这张表。

### 5.2 `NluResponseGuard`（移植 `EdgeGuidanceGuard.validateNluText`）

移植 `EdgeGuidanceGuard.kt:198-217`。**红线 + 标签匹配 + 置信度赋值**，确定性、可单测。

```swift
public struct EdgeNluDecision: Sendable, Equatable {
    public let accepted: Bool
    public let intent: String?
    public let confidence: Double
    public let needsClarification: Bool
    public let reasons: [String]
}

public enum NluResponseGuard {
    public static let suspectedCardiacArrest = "suspected_cardiac_arrest"
    public static let nluLabelConfidence: Double = 0.7

    public static func validate(rawText: String, allowedIntents: [String]) -> EdgeNluDecision {
        guard !allowedIntents.isEmpty else {
            return .init(accepted: false, intent: nil, confidence: 0,
                         needsClarification: false, reasons: ["no_allowed_intents"])
        }
        // 无条件红线：raw output 包含 suspected_cardiac_arrest 即拒。
        if rawText.contains(suspectedCardiacArrest) {
            return .init(accepted: false, intent: nil, confidence: 0,
                         needsClarification: false, reasons: ["banned:\(suspectedCardiacArrest)"])
        }
        guard let cleaned = cleanLabelText(rawText) else {
            return .init(accepted: false, intent: nil, confidence: 0,
                         needsClarification: false, reasons: ["empty"])
        }
        // 精确匹配 → 子串包含匹配（与 Kotlin firstOrNull 链一致）。
        let matched = allowedIntents.first { $0.lowercased() == cleaned.lowercased() }
            ?? allowedIntents.first { cleaned.lowercased().contains($0.lowercased()) }
        guard let matched else {
            return .init(accepted: false, intent: nil, confidence: 0,
                         needsClarification: false, reasons: ["intent_not_matched"])
        }
        let clarify = matched.lowercased().hasPrefix("clarify")
        return .init(
            accepted: true, intent: matched,
            confidence: clarify ? 0.0 : nluLabelConfidence,
            needsClarification: clarify, reasons: []
        )
    }

    /// 移植 cleanLabelText：去引号/标点/包裹符，取首行非空。
    static func cleanLabelText(_ raw: String) -> String? { /* … */ }
}
```

**注意：** `validate` 返回的 `confidence`（0.7）只是中间值。最终写进 `SessionState` 的置信度由 `SessionReducer.userConfidence` 决定（`gemma_nlu` → 0.75）。guard 的 0.7 用于 `NluCoordinator` 的 `FastIntentMatch` hint 排序，不直接进 fact。

### 5.3 `NluCoordinator`（移植 `LiveNluCoordinator`）

移植 `LiveNluCoordinator.kt`。LRU + 滑动窗口预算 + in-flight dedup。线程安全（`NSLock` 或 actor）。

- `DEFAULT_MAX_CACHE_ENTRIES = 64`
- `DEFAULT_MAX_CALLS_PER_MINUTE = 10`
- `DEFAULT_CACHE_TTL_MS = 5 * 60_000`
- `DEFAULT_MIN_TRANSCRIPT_CHARS = 2`，`DEFAULT_MAX_TRANSCRIPT_CHARS = 60`
- `cachedIntent(transcript:) -> FastIntentMatch?`（fresh 命中才返回）
- `beginResolve(transcript:) -> String?`（返回 cache key；in-flight / 已缓存 / 超预算 / 越界 → nil）
- `completeResolve(key:match:)`（写 LRU，null match 也缓存为「confident no intent」）
- `abortResolve(key:)`（resolver 出错/取消时释放 in-flight slot）

`toFastIntentMatch()` 等价物：`needsClarification` 或空 intent → 不提升为硬 hint。

### 5.4 `PriorityScheduler`（移植 `EdgeGemmaAgent` 队列）

移植 `EdgeGemmaAgent.kt:356-470` 的单 worker 优先级队列。

- `PriorityBlockingQueue<QueuedRequest>` → Swift 用 heap 或 sorted buffer + `AsyncStream`/`AsyncChannel`（swift 6.0 `AsyncChannel` 在 `swift-async-algorithms`，或自建 min-heap + continuation）。
- `maxQueueDepth = 4`，超深即丢（caller 当 skip）。
- `QueuedRequest` 按 `(priority, seq)` 排序（priority 相同则 FIFO）。
- 单 worker：`for await wakeup { drainQueue() }`，`driver.generate` 串行执行。
- `close()` 时 fail 所有 pending。

**iOS 特有简化：** LiteRT-LM 的 `Engine` 是单例（`FeasibilityEngine` 持有），天然串行。优先级队列主要解决「NLU 抢占 polish」的调度，而非并发安全。

### 5.5 `GemmaNLUEngine`（移植 `EdgeGemmaAgent.resolveIntent` + `OnDeviceGemmaDriver.generate`）

这是核心。**复用 `FeasibilityEngine.runSeam`，但必须加 `estimateTokenCount` guard（缺口 #1，见 §7）。**

```swift
public struct LiveNluRequest: Sendable {
    public let transcript: String
    public let stage: String?
}
public struct LiveNluResolution: Sendable, Equatable {
    public let intent: String?
    public let confidence: Double
    public let needsClarification: Bool
}
public protocol LiveNluResolver: Sendable {
    func resolveIntent(_ request: LiveNluRequest) async -> LiveNluResolution?
}

public actor GemmaNLUEngine: LiveNluResolver {
    private let engine: FeasibilityEngine   // 复用已验证的生命周期
    private let guard_: NluResponseGuard.Type = NluResponseGuard.self
    private let scheduler: PriorityScheduler

    public func resolveIntent(_ request: LiveNluRequest) async -> LiveNluResolution? {
        guard flags.nluActive else { return nil }              // EdgeGemmaFeatureFlags
        let transcript = request.transcript.trimmingCharacters(in: .whitespaces)
        guard !transcript.isEmpty else { return nil }
        guard let policy = EdgeNluPolicy.forStage(request.stage) else { return nil }  // 阶段门控

        let prompt = SeamPromptBuilder.nluPrompt(               // 字节级对齐 Android
            stage: request.stage ?? "", transcript: transcript,
            allowedIntents: policy.allowedIntents)

        // ★ 缺口 #1：estimateTokenCount guard（移植 OnDeviceGemmaDriver:359）
        if PromptTokenGuard.estimateTokenCount(prompt) > EngineBudget.livePromptTokenBudget {
            return nil   // 等价 prompt_too_long，不触碰 native 库
        }

        let generation = await scheduler.enqueue(priority: .nlu, prompt: prompt,
                                                  timeoutMs: flags.nluTimeoutMs) ?? return nil
        guard generation.ok, !generation.text.isEmpty else { return nil }

        let decision = NluResponseGuard.validate(rawText: generation.text,
                                                  allowedIntents: policy.allowedIntents)
        guard decision.accepted else { return nil }
        return LiveNluResolution(intent: decision.intent,
                                 confidence: decision.confidence,
                                 needsClarification: decision.needsClarification)
    }
}
```

**`PromptTokenGuard`（新增，移植 `OnDeviceGemmaDriver.estimateTokenCount`）：**

```swift
public enum PromptTokenGuard {
    public static let cjkTokensPerChar: Double = 1.2
    public static let otherCharsPerToken: Double = 3.0

    public static func estimateTokenCount(_ prompt: String) -> Int {
        var cjk = 0, other = 0
        for scalar in prompt.unicodeScalars {
            if isCjkLike(scalar) { cjk += 1 } else { other += 1 }
        }
        return Int((Double(cjk) * cjkTokensPerChar
                    + Double(other) / otherCharsPerToken).rounded(.up))
    }

    public static func isCjkLike(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x3000...0x303F).contains(v) || (0x3400...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v) || (0xFF00...0xFFEF).contains(v)
            || (0x20000...0x2FA1F).contains(v)
    }
}
```

> **为什么用 `unicodeScalars` 而非 `codePointCount`？** Kotlin 的 `codePointAt` 遍历的是 UTF-16 code units 但按 codepoint 计数。Swift 的 `unicodeScalars` 直接给 Unicode scalar，对 BMP 内的 CJK 两者等价；对补充平面（0x20000+）`unicodeScalars` 也是 1 个 scalar = 1 个 CJK char，与 Kotlin `Character.charCount` 一致。需用 mutation test 核实边界（见 §9）。

---

## 6. FirstAidCore 接线

### 6.1 `IntentSource` 加 `.gemmaNlu` case（缺口 #3）

`ResolvedIntent.swift:23`，当前 4 个 case 缺 Gemma：

```swift
public enum IntentSource: String, Equatable, Sendable {
    case ruleFlowFastPath = "rule_flow_fast_path"
    case phoneticFuzzy = "phonetic_fuzzy"
    case stt
    case regex
    case gemmaNlu = "gemma_nlu"   // ★ 新增：激活 SessionReducer.userConfidence 的 0.75 门槛
}
```

**rawValue 必须是 `"gemma_nlu"`**——`SessionReducer.userConfidence`（`:144`）按字符串比较 `userSource(event) == "gemma_nlu"`。这是激活 0.75 强门槛的唯一开关。

### 6.2 `NluFallbackReason` 扩展（缺口 #4）

`ResolvedIntent.swift:54`，当前仅 2 个 case。端侧路径需要更细的失败原因（审计、可观测）：

```swift
public enum NluFallbackReason: String, Equatable, Sendable {
    case cacheMissDeferred = "nlu_cache_miss_deferred"
    case runtimeUnavailable = "nlu_runtime_unavailable"
    // ★ 新增：端侧路径的细分失败原因
    case budgetExceeded = "nlu_budget_exceeded"       // 每分钟预算耗尽 / 队列超深
    case runtimeFailed = "nlu_runtime_failed"          // engine 超时 / discard / native 错误
    case promptTooLong = "nlu_prompt_too_long"         // estimateTokenCount 超预算
    case invalid = "nlu_invalid"                       // guard 拒绝（红线/标签不匹配）
}
```

### 6.3 `IntentResolver.resolve` 保持同步确定性，**不内联 Gemma 调用**

`IntentResolver.resolve`（`IntentResolver.swift:109`）当前是 `static func`，同步返回 `ResolvedIntent`。**这个契约不变**——热路径不能阻塞等待模型。

Gemma 接入方式是**外挂异步路径**，由 ViewModel 编排：

1. 热路径调 `IntentResolver.resolve(...)` → 同步确定性答案（含 `shouldEscalate` 判定）。
2. 若 `escalated == true && fallbackReason == .runtimeUnavailable`（即「本该升级但无 runtime」），ViewModel 把 transcript 交给 `NluCoordinator.beginResolve`。
3. `NluCoordinator` → `GemmaNLUEngine.resolveIntent` → `completeResolve` 写 LRU。
4. **下一轮**同一 transcript 命中 `cachedIntent`，作为 `intent_hint` 注入 `IntentResolver.resolve` 的 `providedClassification` 参数（或新的 hint 入口），此时 `source = .gemmaNlu`。

**为什么是「修正下一轮」而不是「修正本轮」？** 与 Android 一致：端侧 Gemma 远非实时（p95 ~344-576ms 但最坏 1500ms+），不能阻塞本轮急救指令。ack-now-correct-later 是端侧 NLU 的根本策略。

### 6.4 `source="gemma_nlu"` 写回路径（激活 0.75 门槛）

当 `cachedIntent` 命中并作为 intent hint 被本轮采纳时，构造 `PerceptionEvent`：

```swift
// 在 ViewModel 层（不在 FirstAidCore 内部）
let event = PerceptionEvent(
    userInput: UserInput(
        transcript: transcript,
        intent: cachedIntent.intent,         // 来自 Gemma NLU
        confidence: nil,                     // ★ nil → SessionReducer.userConfidence 走 0.75 分支
        raw: transcript
    ),
    source: "gemma_nlu",                     // ★ 激活 userConfidence 的 0.75 强门槛
    ...
)
```

`confidence: nil` 是关键——它让 `userConfidence` 走 `userSource == "gemma_nlu" ? strongConfidenceFloor` 分支，记 0.75。如果传 0.7，会走 `numberOrNil(confidence)` 分支记 0.7，反而**低于** 0.75 强门槛，导致 fact 站不住脚。**这是 by design 的反直觉点，必须在代码注释和测试里钉死。**

---

## 7. 必须关闭的 4 个缺口（已逐行核实，`2026-08-08`）

| # | 缺口 | 修复 | 状态 |
|---|---|---|---|
| 1 | `estimateTokenCount` guard 缺失。长 prompt > 256 token 会溢出 KV-cache 并可能 SIGSEGV native 库。 | 新增 `PromptTokenGuard`，在 `GemmaNLUEngine.resolveIntent` 第 (5) 道门估算；超预算直接返回 nil，**不触碰 native 库**。`FeasibilityEngine` 本身不改（保留无 guard 的 feasibility 测量语义）。 | ✅ 已关闭 |
| 2 | `FeasibilityEngine` 是 `@MainActor`，NLU 异步路径若复用它会 hop 主线程。 | 走**方案 B**：`InferenceRunner` 协议把引擎所有权拆出 main actor，`LiteRTInferenceRunner`（`actor`，`GemmaRunnerLiteRT` target）是实现。`FeasibilityEngine` 保持 `@MainActor` 供 harness 用，NLU 路径完全不碰它。 | ✅ 已关闭（非 §8.3 原定的方案 A） |
| 3 | `IntentSource` 无 `.gemmaNlu`，`"gemma_nlu"` source 字符串是死代码。 | 加 `case gemmaNlu = "gemma_nlu"`（§6.1）。另加 `EventSource.gemmaNlu`——**真正激活 0.75 floor 的是它**，因为 `SessionReducer.userConfidence` 比较的是 event source 而非 intent source。 | ✅ 已关闭 |
| 4 | `NluFallbackReason` 仅 2 case。 | 扩展到 6 个 case（§6.2）。 | ✅ 已关闭（枚举已建；把引擎的失败原因**接上**这些 case 仍是 Phase 5，见下） |

### 7.1 新发现的缺口（初稿未列）

| # | 缺口 | 修复 | 状态 |
|---|---|---|---|
| 5 | **granular label 静默丢事实。** `EdgeNluPolicy` 允许 `normal_breathing_absent`，而 `SessionReducer.reduceUserIntent` 的 switch **没有这个 arm**——会落到 `default: break`，一个正确的模型答案写不进任何 fact，且完全无声。 | 写回前必过 `IntentAliases.normalize`（`normal_breathing_absent` → `no_normal_breathing`）。落在 `LiveNluTurnPolicy.correction`，由 `LiveNluTurnPolicyTests` 参数化钉死全部 6 个标签。 | ✅ 已关闭 |
| 6 | **跨 stage 缓存泄漏。** Android 的 LRU 不按 stage 键控，S3 解析出的呼吸标签在 S7 复现同一句话时仍会命中。 | `GemmaNluAugmentor` 在**读写两侧**都加 `EdgeNluPolicy.forStage` 门锁。这是对 Android 的**有意分歧**，代码注释已标明；v1 只有 S3 有策略，故成本为零。 | ✅ 已关闭 |
| 7 | **失败原因无法归因。** `GemmaNLUEngine.resolveIntent` 把 10 道门全部塌缩成 `nil`，调用方分不清 `promptTooLong` / `invalid` / native 失败。 | 暂不伪造：`GemmaNluAugmentor.ResolveOutcome` 只报 `throttled / resolved / declined` 三种**真实可分辨**的结果。把细分原因从引擎里穿出来是 Phase 5。 | ⬜ 未关闭（Phase 5） |

---

## 8. 延迟与可行性预算

### 8.1 已验证的 seam 预算（Android-edge，Phase 0.5 runbook `2026-08-07` CLEAN GO）

| Seam | budget (ms) | p95 gate (ms) | 实测 p95 (ms) | 状态 |
|---|---|---|---|---|
| resolveIntent (NLU) | 1500 | 1500 | 344 | ✅ |
| answerOpenQuestion | 1800 | 1200 | 468 | ✅ |
| answerOpenQuestionSupplement | 16000 | 16000 | 339 | ✅ |
| polish | 1500 | 1500 | 576 | ✅ |

- prewarm likely_mmap：delta 402-421MB，~3.3GB ceiling。
- full-load `--load=all` 20 runs sweep 全 4 seam 达 p95 gate，byte-identical，peak ~551MB，thermal `.fair`。
- 此前的「hang」是间歇性 `AVAudioEngine.start()` load-startup 阻塞，**不是**稳态不可行。

**结论：NLU seam（1500ms budget，p95 344ms）在 iOS 上可行。** 这给「ack-now-correct-later」留了充足余量——本轮确定性答案立即出，Gemma 在 344-576ms 内异步完成，下一轮命中缓存。

### 8.2 `EngineBudget`（已对齐 Android，`SeamCatalog.swift:131`）

- `liveMaxNumTokens = 768`（KV-cache 总预算）
- `decodeTokenReserve = 512`
- `livePromptTokenBudget = 768 - 512 = 256`（prompt 上限，`estimateTokenCount` 的阈值）
- `engineInitTimeoutMs = 60000`
- `nativeCancelGraceMs = 2000`
- `prewarmTimeoutMs = 30000`
- `DeterministicSampler: topK=1 / topP=1.0 / temperature=0.0 / seed=0`

### 8.3 决策：`@MainActor` 引擎与 NLU actor 的边界 —— **已走方案 B**

初稿提议 v1 先走方案 A（`GemmaNLUEngine` 持 `FeasibilityEngine` 引用，`await` hop 到 main actor）。**这条没有采用。** 代码直接落了方案 B：

- `InferenceRunner` 协议（`GemmaRunnerCore`）把引擎所有权从 `FeasibilityEngine` 拆出来，Core 因此保持零依赖、可 macOS 秒测。
- `LiteRTInferenceRunner`（`GemmaRunnerLiteRT` target，`actor`，全文件 `#if os(iOS)`）是唯一 `import LiteRTLM` 的类型，从 `FeasibilityEngine.prewarm/runSeam` 移植引擎逻辑，剥掉 `ObservableObject` / `@Published` / `FeasibilitySample`。
- `FeasibilityEngine` 原样保留在 GemmaRunner harness app 里驱动 go/no-go sweep；NLU 路径完全不碰它。这也绕开了一个结构性障碍：`FeasibilityEngine` 在 **app target** 里，别的 app 根本链不到。

于是方案 A 的风险（NLU 与 feasibility sweep 争抢 main actor）不存在，生成过程一次主线程都不 hop。

**代价：** 两处引擎生命周期代码（harness 一份、production 一份）。可接受——harness 要测 TTFT、per-seam maxOutputTokens、backend 切换这些 production 不需要的东西，合并只会让两边都变复杂。

**硬超时的实现差异（值得记）：** `FeasibilityEngine.runWithHardTimeout` 用 `withTaskGroup` 竞速，而 group 退出前会 await 所有子任务；输的那一路挂在 continuation 上、`cancelAll()` 唤不醒它，所以超时不一定能提前返回。`LiteRTInferenceRunner` 改用一个 `OneShotSignal`：等待方包在 `withTaskCancellationHandler` 里，取消时主动 resume 挂起的 continuation，输的一路才会立刻退出。消费流的任务是 `Task.detached` 且超时后**不再 await**——native 调用无法被 Swift 取消打断，只能 `conversation.cancel()` + 有界 drain，这与 Android 的 `cancelActiveConversation()` + `awaitQuietly()` 同形。

---

## 9. 测试策略

沿用 [[firstaid-verify-tests-by-mutation]] 原则：**每个测试必须先对 pre-fix 代码跑红，再信绿。**

### 9.1 纯函数组件（无 runtime，单测）

- **`EdgeNluPolicy`**：`forStage("S3_CHECK_BREATHING")` 返回 6 标签；其他 stage 返回 nil。
- **`NluResponseGuard.validate`**：
  - `suspected_cardiac_arrest` 红线（raw output 包含即拒，即便后缀有合法标签）。
  - 精确匹配 vs 子串包含优先级。
  - `clarify_breathing` → `confidence=0.0, needsClarification=true`。
  - 空输入 / 无 allowedIntents → 拒。
  - **mutation test：** 删掉红线检查，测试必须红。
- **`PromptTokenGuard.estimateTokenCount`**：
  - 纯 ASCII：`"abc"` → ceil(3/3.0)=1。
  - 纯 CJK：`"呼吸"` → ceil(2*1.2)=3。
  - 混合：NLU prompt 实际文本（`NluSystemPrompt.text` + transcript）落在 256 以内。
  - 超长 transcript（60 CJK chars）→ 估算 > 256 → guard 拒。
  - **mutation test：** 改 `cjkTokensPerChar` 为 1.0，CJK 用例必须红。
- **`NluCoordinator`**：LRU 淘汰、TTL 过期、预算耗尽、in-flight dedup、`completeResolve(null)` 缓存为 confident miss。

### 9.2 Prompt 字节级对齐（已有 `SeamPromptBuilderTests`）

`SeamPromptBuilder.nluPrompt` + `NluSystemPrompt.text` 已与 Kotlin `EdgeGemmaPromptBuilder.NLU_SYSTEM_PROMPT` 字节级对齐（`SeamPromptBuilder.swift:214` vs `EdgeGemmaPromptBuilder.kt:199`）。**不改动它们**，新增的 NLU 引擎只是消费者。

### 9.2.1 编排层测试（新增，2026-08-10）

| 套件 | 位置 | 钉住什么 |
|---|---|---|
| `GemmaNluAugmentorTests` | `FirstAidNluBridgeTests` | miss→resolve→cache→下一轮命中的完整回合；clarify 不升级为硬 hint；**非 S3 阶段读写两侧都拒**；TTL 边界（`ttl` 命中、`ttl+1` 过期）；新鲜条目抑制重跑；每分钟预算；2…60 码点边界；trim 后的 key 一致性 |
| `LiveNluTurnPolicyTests` | `FirstAidLiveCoreTests` | `escalated` 才升级（含「确定性答案永不被覆盖」反例）；flag 关时永不升级；**6 个标签全部经 alias 归一到 reducer 认识的 intent**（参数化） |
| `GemmaNluWriteBackTests` | `FirstAidLiveCoreTests` | 工厂产出 `source=gemma_nlu` 且 `confidence == nil`；端到端 `normal_breathing_absent` → 0.75 → `.startCpr`；`normal_breathing` 对称不启动 CPR；agonal 双写 |

三套都用假 runner / 假 resolver，`swift test` 在 macOS 上秒跑，不需要模拟器、签名或 2.4GB 模型。

wrapper 已扩展为在 `ios/Packages/` 和 `ios/` 两个根下查找 package（GemmaRunner 早于 Packages 目录，不在其下），并且会尊重外部传入的 `DEVELOPER_DIR`。

三个包全部只用 swift-testing，**都不再需要 Xcode 工具链**，Command Line Tools 即可：

```
scripts/ios/swiftTest.sh                                 # FirstAidCore  248/248  0.42s
FIRSTAID_PACKAGE=FirstAidLive scripts/ios/swiftTest.sh   # FirstAidLive  131/131  0.21s
FIRSTAID_PACKAGE=GemmaRunner scripts/ios/swiftTest.sh    # GemmaRunner   181/181  0.17s
```

#### 9.2.2 GemmaRunner 的两个既有问题（已修）

原先 GemmaRunner 包的 15 个测试文件全是 XCTest（`GemmaRunnerCoreTests` 14 个 + `FirstAidNluBridgeTests` 1 个），导致两个连锁问题；两者都已随「全包迁移到 swift-testing」一并关闭。

1. **CLT 下编译不过。** Command Line Tools 不带 XCTest，而 SwiftPM 会无视 `--filter` 编译**所有** test target——所以整个 run 在任何测试执行前就 `no such module 'XCTest'` 失败，连 swift-testing 写的新套件也跑不了。这一点已实测确认：迁移前 `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test --filter GemmaNluAugmentorTests` 依然死在 `EdgeNluPolicyTests.swift` 上。**结论：只迁一个文件没用，`--filter` 买不回 CLT 秒跑；必须全包迁。**

2. **`PrioritySchedulerTests` 会挂死**（换到 Xcode 后编译通过但整包 run 永不返回，实测放任 53 分钟无输出；`sample` 显示主线程停在 `XCTWaiter waitForExpectations:`，即 XCTest 给 `async` 测试套的内部等待——某个 async test 永不返回）。

   根因是 `enqueueReturnsNilWhenOverMaxDepth` 里的一个竞态死锁：它用 4 个 `Task` 把队列填到 `maxQueueDepth`，但**没有等这 4 个 Task 真的入队**就去做第 6 次 enqueue。`Task { … }` 的 body 不保证在构造返回时已执行，所以 `pendingDepth` 可能仍 < 4——那次 enqueue 于是**被接受而非被丢弃**，并 await 一个只有 worker 能兑现的 deferred；而 worker 正停在被 hold 的 p0 里，`releaseAll()` 在两行之后，永远到不了。同文件的 `closeFailsPendingRequestsWithClosedResult` 早就为同一个竞态写了 `pendingDepth` 轮询，这个测试漏了。

   修法：入队前轮询 `pendingDepth` 到 4；并给整个 suite 加 `.timeLimit(.minutes(1))`，让未来任何死锁表现为「一个测试失败」而不是「整包无输出地挂死」。**变异验证**：删掉轮询后重跑，`Time limit was exceeded: 60.000 seconds` + `over` 变成 `edge_agent_cancelled`（证明它确实被入队了），一次同时钉死死锁成因和超时兜底。

   顺带暴露出一个被挂死掩盖的存量测试 bug：`workerSurvivesARunnerError` 在 XCTest 下按字母序排在挂死那个之后，**从未真正执行过**。它断言 `error == "boom"`，但 mock 的 `struct Boom: Error {}` 没有 message，`localizedDescription` 是 Foundation 合成的 "The operation couldn't be completed. (…Boom error 1.)"——里面还带一个每次运行都变的内存地址，本来就不可钉。已让 `Boom` conform `LocalizedError`（Kotlin 那边 `message = "boom"` 的忠实对应，scheduler 用的正是 `error.localizedDescription`），并补了一条覆盖 `edge_generate_failed` 兜底分支的测试。

**教训（已写进 `swiftTest.sh` 注释）**：一个包里只要有**一个** XCTest 文件，整个包就被钉在 Xcode 工具链上，`--filter` 无法挽救。新测试一律用 swift-testing。

### 9.3 FirstAidCore 接线测试

- **`IntentSource.gemmaNlu` rawValue** == `"gemma_nlu"`（钉死激活开关）。
- **`SessionReducer.userConfidence`**：`source="gemma_nlu"` + `confidence=nil` → 0.75；`source="gemma_nlu"` + `confidence=0.7` → 0.7（验证反直觉点：传了 confidence 就不走 0.75 分支）。
- **端到端**：构造 `gemma_nlu` source 的 `no_normal_breathing` event → `reduceUserIntent` → `normal_breathing` slot=.known(false) → `CprStartRule.decide`（配合 unresponsive+adult）→ `.startCpr`。
- **反例**：`gemma_nlu` source 的 `clarify_breathing` → `needsClarification`，**不**写 fact，**不**触发 CPR。
- **mutation test：** 把 `userConfidence` 的 `gemma_nlu` 分支改成返回 `nil`，0.75 测试必须红。

### 9.4 引擎集成测试（需 device/simulator + 模型）

- `GemmaNLUEngine.resolveIntent`：S3 阶段 + 合法 transcript → 非 nil `LiveNluResolution`，intent ∈ 6 标签。
- 阶段外（S7）→ nil。
- 超长 transcript → nil（`promptTooLong` 路径，**不**触 native）。
- engine 未 prewarm → nil（`runtimeFailed`）。
- 与 [[firstaid-phase05-runbook]] 的 `--load=all` sweep 复用同一 prewarm 流程，确保 NLU seam 不退化。

---

## 10. 实现计划（分阶段）

### Phase 1：纯函数移植（无 runtime，可立即全绿）
1. `EdgeNluPolicy`（`GemmaRunnerCore` 或 `FirstAidRouting`）。
2. `NluResponseGuard` + `EdgeNluDecision`。
3. `PromptTokenGuard`。
4. `NluCoordinator`（LRU + budget + dedup）。
5. 单测全套（含 mutation test）。

### Phase 2：FirstAidCore 接线（缺口 #3、#4）
6. `IntentSource.gemmaNlu` case。
7. `NluFallbackReason` 扩展。
8. `IntentResolver` 不改同步契约，但补一个「从 cachedIntent 构造 ResolvedIntent(source: .gemmaNlu)」的 helper（或在 ViewModel 层）。
9. `SessionReducer.userConfidence` 的 `gemma_nlu` 分支已有，补测试钉死。
10. FirstAidCore 全套测试回归（确认 184/184 不退化，见 [[firstaid-report-parity-green]]）。

### Phase 3：引擎接线（缺口 #1、#2）
11. `PriorityScheduler`（移植队列）。
12. `GemmaNLUEngine`（actor，复用 `FeasibilityEngine`，加 `PromptTokenGuard`）。
13. `EdgeGemmaFeatureFlags` Swift 版（默认全 false）。
14. 集成测试（simulator + 模型）。

### Phase 4：ViewModel 编排 ✅
15. **`FirstAidLiveUI/LiveSessionViewModel`**（不是 `DispatchViewModel`——那是 canned preset demo，从不调 `IntentResolver`）接线：`commitTranscriptTurn` 统一 `handleRecognizedFinal` 与 `submitTranscript` 两个入口。
16. `LiveNluAugmenting` 协议放 `FirstAidLiveCore`（纯 Swift，无 Gemma 类型），实现 `GemmaNluAugmentor` 放 `FirstAidNluBridge` target，app 注入——`FirstAidLive` 因此仍只依赖 `FirstAidCore`。
17. `source="gemma_nlu"` 的 event 由既有的 `PerceptionEventFactory.gemmaNlu` 构造（`confidence` 不可传，见 §6.4）。
18. 决策逻辑抽到 `LiveNluTurnPolicy`（`FirstAidLiveCore`，纯函数）——因为 `FirstAidLiveUI` 是 `#if os(iOS)`、需要模拟器，而 macOS 秒测是本仓库的测试前提。

**顺序与 Android `submitLiveText` 逐条对齐：** ASR gate 先于异步 kickoff（被丢弃的 final 不消耗 10 次/分钟预算）；缓存只在 `escalated` 时读（确定性答案永不被覆盖）；缓存命中**仍然**重新 arm 后台解析（Android 的 guard 在 `fastMatch` 上，由 coordinator 自己按新鲜度拒绝，刷新策略因此只有一处）。

### Phase 5：可观测与门控
18. `NluFallbackReason` 上报（budget/failed/promptTooLong/invalid）进 session log。
19. Feature flag 接线（默认关，按 stage opt-in）。
20. 与 [[firstaid-gemma-seam-budgets]] 的 4 seam 预算对齐复核。

---

## 11. 风险与未决

- **R1（中）：`@MainActor` hop。** v1 走方案 A，NLU `await` 到 main actor 调 `runSeam`。若与 feasibility sweep 并发成瓶颈，走方案 B 拆 `InferenceRunner`。**监控指标：** NLU p95 在 main actor 繁忙时是否退化。
- **R2（低）：`unicodeScalars` vs Kotlin codepoint 计数。** 补充平面 CJK 边界需 mutation test 核实。NLU prompt 实际不含补充平面 CJK，风险低。
- **R3（低）：0.7 → 0.75 的反直觉。** 已在 §6.4 + 测试钉死。代码注释必须显式说明「传 nil 走 0.75，传 0.7 走 0.7」。
- **R4（已关闭）：0.78 致命风险。** 见 §3，非问题。
- **R5（未决）：`Conversation.close()` 缺失。** `FeasibilityEngine.drainGracefully`（`:260`）注释「We keep the engine on the optimistic path; a real SIGSEGV or 'session already exists' on the next call would force a discard.」LiteRT-LM `Conversation` 无 public `close()`。Android 在 `finally` close。iOS 当前靠每次新 `Conversation` + cancel+drain 隔离。**NLU 路径沿用此策略**，不引入 close，但需监控「session already exists」错误率。

---

## 附录 A：关键文件索引

**Android（移植源）：**
- `android/.../live/edge/EdgeGemmaAgent.kt` — `resolveIntent`(:256), `EdgeNluPolicy`(:529), `EdgeGemmaFeatureFlags`(:479), 优先级队列(:356-470)
- `android/.../live/edge/EdgeGuidanceGuard.kt` — `validateNluText`(:198), `NLU_LABEL_CONFIDENCE=0.7`(:352)
- `android/.../live/edge/OnDeviceGemmaDriver.kt` — `estimateTokenCount`(:359), `generate` guard(:137)
- `android/.../live/edge/EdgeGemmaPromptBuilder.kt` — `nluPrompt`(:113), `NLU_SYSTEM_PROMPT`(:199)
- `android/.../live/LiveNluCoordinator.kt` — LRU/budget/dedup

**iOS —— 包结构**

```
FirstAidCore            零依赖、无 Apple 框架（编译期边界，不动）
    ↑
FirstAidLive            仅依赖 FirstAidCore
   ├─ FirstAidLiveCore    LiveNluAugmenting 协议 + LiveNluTurnPolicy（纯，macOS 可测）
   └─ FirstAidLiveUI      LiveSessionViewModel（#if os(iOS)）
    ↑
GemmaRunner 包
   ├─ GemmaRunnerCore     零依赖，macOS 可测：NLU 全栈
   ├─ GemmaRunnerLiteRT   唯一 import LiteRTLM 的 target，全文件 #if os(iOS)
   └─ FirstAidNluBridge   GemmaRunnerCore + FirstAidLive，不依赖 LiteRT（故可 macOS 测）
    ↑
FirstAidCopilotApp      project.yml 引三个 product；GemmaNluSetup 组装，--nlu 才启用
```

**iOS —— 关键文件**
- `GemmaRunnerCore/SeamCatalog.swift` — `EngineBudget`, `SeamCatalog`, `DeterministicSampler`
- `GemmaRunnerCore/SeamPromptBuilder.swift` — `nluPrompt`, `NluSystemPrompt` [字节级对齐，勿改]
- `GemmaRunnerCore/{EdgeNluPolicy,NluResponseGuard,PromptTokenGuard,NluCoordinator,PriorityScheduler,GemmaNLUEngine,EdgeGemmaFeatureFlags,InferenceRunner}.swift`
- `GemmaRunnerLiteRT/LiteRTInferenceRunner.swift` — 真实 runner（actor）+ `OneShotSignal` 硬超时
- `FirstAidNluBridge/GemmaNluAugmentor.swift` — LRU 主 actor 镜像 + stage 门锁 + label↔Intent 桥接
- `FirstAidLive/Sources/FirstAidLiveCore/LiveNluAugmenting.swift` — 协议（同步读，见 §6.3）
- `FirstAidLive/Sources/FirstAidLiveCore/LiveNluTurnPolicy.swift` — `shouldResolveInBackground` / `correction`（含 alias 归一化，缺口 #5）
- `FirstAidLive/Sources/FirstAidLiveUI/LiveSessionViewModel.swift` — `commitTranscriptTurn`（编排点）
- `FirstAidCore/Sources/FirstAidRouting/IntentResolver.swift` — `resolve`, `shouldEscalate`（同步契约不变）
- `FirstAidCore/Sources/FirstAidRouting/{ResolvedIntent,IntentAliases}.swift` — `IntentSource.gemmaNlu`, 6 个 `NluFallbackReason`, 别名表
- `FirstAidCore/Sources/FirstAidDomain/ProtocolEnums.swift` — `EventSource.gemmaNlu`（**真正激活 0.75 floor 的开关**）
- `FirstAidCore/Sources/FirstAidEngine/{SessionReducer,FactArbitration,CprStartRule}.swift` — 0.75 floor / 0.6·0.75 仲裁 / 纯函数决策
- `FirstAidLive/Sources/FirstAidLiveCore/PerceptionEventFactory.swift` — `gemmaNlu(transcript:intent:stage:)`，`confidence` 刻意不可传
- `FirstAidCopilotApp/GemmaNluSetup.swift` — `--nlu` 开关与三层组装
- `ios/GemmaRunner/GemmaRunner/FeasibilityEngine.swift` — harness 专用，NLU 路径不再使用（见 §8.3）
- `ios/FirstAidCopilotApp/.../DispatchViewModel.swift` — canned preset demo，**不在急救路径上**

**云端（对比，不移植）：**
- `src/voice/intentResolver.js` — `gateSlots`(:400), `cpr_trigger_floor=0.78`
- `src/gemma/nluResponseParser.js` — `resolveSlotFloor`(:185), 富 JSON 解析
