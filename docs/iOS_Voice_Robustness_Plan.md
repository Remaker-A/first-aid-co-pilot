# iOS 语音交互鲁棒性改造方案

> 目标：解决「我说的话和标定规则稍微差一点就反应不过来」。
> 范围（已确认）：**仅 iOS / Swift**，新增词表与归一化规则落在 `knowledge/` 供后续 Android/Node 复用；本次不改 Kotlin/JS。
> 两个已确认决策：**落空时要出声澄清追问**；**S2/S3 允许端侧 Gemma 同步参与本回合，带 ~700ms 硬超时**。

> **2026-08-11 更新：** 同步阶段现扩展为 S1/S2/S3/S5/S6；S7/S8 明确为 0ms 模型等待。普通构建上限仍为 700ms，`GemmaDemo` 为 1200ms。Gemma 返回的不再是裸 intent，而是带 `direct/confirm/clarify` 的 8 秒候选。安全方向的 `confirm` 候选只能由闭集“是/对/确认/没错”或按钮确认；否认、超时、stage change、critical guidance 和迟到结果都不能写 fact。缓存键已升级为 `stage + U+001F + trimmed transcript`，避免“好了/可以了”跨阶段泄漏。语音总顺序以 `docs/iOS_Gemma_NLU_Design.md` §0 为准。

---

## 1. 现状：Android 的语音链路，以及 iOS 已经有什么

Android 的仲裁顺序（`LiveSessionViewModel.submitLiveText:620-735`）：

1. 显式按钮意图（confidence 1.0）
2. `inferLiveFastIntent` — 21 条手写正则表，首个命中者胜（`LiveFastIntentRouter.kt`）
3. `LivePhoneticIntentRouter.infer` — 拼音模糊网，**仅 S6–S8**、**仅 6 个闭集意图**（`knowledge/phonetic_intents.json`）
4. `nluCoordinator.cachedIntent` — 端侧 NLU 的**异步**结果，只能纠正**下一次一模一样的话**
5. 落空且处于开放问答阶段 → `EdgeOpenQuestion` 兜底作答

iOS 侧其实已经把这条链路移植得**比 Android 更完整**（`IntentResolver.resolve`）：多了 `FlowProgressFastPath`（S5/S6 就绪快路径）与 `shouldEscalate` 的不确定性/极性问句护栏。所以**问题不在于 iOS 缺功能，而在于三层过滤器本身都不解决"换个说法"**。

已存在但**未接线**的资产（重要）：

- `FirstAidRouting/BreathingNluClassifier.swift` —— 7 条有序规则的呼吸专用 NLU，已移植、已有 `BreathingNluTests` / `BreathingNluCorpusTests`，但**全仓没有任何生产代码调用它**（只有测试引用）。Android 那边对应的 `EdgeTinyNluResolver` 是接上生产链路的（`attachEdgeGemmaAgent:556-560`）。这是一处纯白送的召回。

---

## 2. 为什么会「反应不过来」

### 2.1 落空的后果是**静音**，这是最坏的反馈

意图落空 → 没有事实写入 → `StageTransition` 停在原 stage → 状态机重发同一句话 → `ThrottleChecker.isRepeatTts` 把 60s 内重复的 TTS 文本**抹成空串** → 用户听到的是**什么都没有**。用户无从判断是"没听见"、"没听懂"还是"App 挂了"，只能重复同一句错误说法，于是重复落空。

### 2.2 正则是字面子串匹配，没有任何归一化

`IntentResolver.resolve` 只做了 `jsTrimmed`。语气词、迟疑、ASR 标点、口语否定式全部原样进正则。

### 2.3 表面形式靠手工枚举，差一个字就崩

以下反例是**逐条比对 `RoutingPatternSource` / `stt.js` 的模式串得到的**（脚本 `/tmp/probe.mjs` 已写好但本次会话未能执行，见 §7 第 0 步）：

| 说法 | 期望意图 | 实际 | 差在哪 |
| --- | --- | --- | --- |
| 他好像没什么反应 | patient_unresponsive | 落空 | 表里只有 `没反应\|没有反应`，没有 `没什么反应` |
| 叫了好几声都不理我 | patient_unresponsive | 落空 | 只枚举了 `叫不醒/喊不醒/拍不醒` |
| 一点动静都没有 | patient_unresponsive | 落空 | 完全没有这一族 |
| 胸口一点起伏都看不见 | no_normal_breathing | 落空 | 表里是 `看不到...起伏`，说的是 **看不见** |
| 他一直不喘气 | no_normal_breathing | 落空 | 表里只有 `没喘气` |
| 这样按对不对啊 | ask_cpr_quality | 落空 | 表里是 `这样.*(可以\|对吗\|行吗)`，**对不对 ≠ 对吗** |
| 我还得按多长时间 | ask_can_stop | 落空 | 表里是 `还要按多久 / 按到什么时候` |
| 是不是可以歇一下 | ask_can_stop | 落空 | 表里是 `是不是.*停` |
| 那我按了啊 / 我这就上手 | continue_cpr | 落空 | 就绪快路径是**全锚定**（`^...$`）的固定短语集 |
| 电话打通了 | emergency_called | 落空 | 需要 `急救电话` 或 `120` 字样 |
| 这边没什么危险 | scene_safe | 落空 | 表里是 `(没有\|无).*危险` |

约 20 条真实口语改写里过半落空，且**落空集中在 S2/S3 这两个最要命的判断步**。

### 2.4 现有的两张"网"都不解决 paraphrase

- 拼音网修的是**听岔**（除颤仪→出差移），不是**换说法**；而且只覆盖 S6–S8 的 6 个意图。
- Gemma NLU 是**异步 + 只在 S3**（`EdgeNluPolicy.byStage` v1 只有 `S3_CHECK_BREATHING`），只能纠正**下一轮相同文本**——现场没人会把同一句错话原样再说一遍。所以它对首句永远无效。

### 2.5 没有利用「阶段先验」

S3 时教练刚问完"看他胸口"，答案空间实际只有 3–4 个（有起伏 / 没起伏 / 偶尔喘 / 看不清）。但路由器仍然拿这句话去撞全部 21 条规则，且对全部意图用同一个 0.85 置信下限。**答案空间越小，越应该敢用模糊匹配**——现在恰好相反。

---

## 2.6 两个开工后才发现的硬约束（对上面方案的修正）

### (a) `IntentResolver` 被 conformance 语料钉死在 JS 上 —— 新层必须默认关闭

`conformance/` 里有 **73 条 `intent_routing`** 用例，是从 JS 真值源生成的，逐字段断言
`classify / is_response_check_question / phonetic / resolved`（含 `source` 与 `escalation_reason`）。
`ConformanceTests.intentRoutingMatches` 直接调 `IntentResolver.resolve(transcript:stage:)` 的**默认 Options**。

所以**不能**把 L0/L1/L2 直接插进 `resolve` 的主路径——那会让 73 条用例集体变红，而它们正是抓到过
ROSC / 呼吸否定 / emergency_called 三次线上漂移的那套网。

修正后的做法：沿用这个文件已有的 flag 风格（`intentNluEnabled`、`cacheOnlyInference`），
新增 `Options.paraphraseRecoveryEnabled`（默认 **false**）与 `Options.stageAnswersEnabled`（默认 **false**）。
默认关闭时 `resolve` 的行为与今天逐字节一致，conformance 保持全绿；App 层（`LiveSessionViewModel`
构造 `IntentResolver.Options` 的那一处）把它们打开。这也顺带给了一个真机 A/B 开关。

### (b) 真正的头号问题不是召回，是**同一套脆弱性同时放过了非断言句**

按语料逐条比对模式串后发现：现有实现有 **~19 条负例是漏防的**（待探针实测确认），而且都不是罕见句式：

| 句子 | 现在被判成 | 后果 |
| --- | --- | --- |
| 等安全了我再过去 | `scene_safe` | 现场还没安全就推进 S1→S2 |
| 我怕不安全 | `scene_unsafe` | 主观担忧被当成观察到的危险源 |
| 刚才没反应，现在能应了 | `patient_unresponsive` | 时间对比取了旧结论 |
| 他不是没反应，是反应慢 | `patient_unresponsive` | 双重否定被当成否定 |
| 要是没反应我该干嘛 | `patient_unresponsive` | 假设句被当成事实 |
| 怎么算没有正常呼吸 | `no_normal_breathing` | **定义提问被当成 CPR 触发** |
| 要是没有呼吸我就开始按压吗 | `no_normal_breathing` | **假设 + 提问被当成 CPR 触发** |
| 我忘了打120 / 打120要钱吗 | `emergency_called` | 记下一个从没发生的呼救 |
| 准备好了吗 / 我还没准备好 | `continue_cpr` | 提问和否定都能推开确认闸 |
| 我以为他动了其实没有 | `signs_of_life` | 自我修正被当成 ROSC → 停按压 |

现有护栏只有三条，而且覆盖面很窄：`isResponseCheckQuestion` 只认『有没有反应』一族；
`POLAR_QUESTION_PATTERN` + `UNCERTAINTY_PATTERN` + `CONTRASTIVE_NEGATION_PATTERN` 只对
`no_normal_breathing` 一个意图生效（`HIGH_RISK_BREATHING_INTENTS`）。

所以 L0 的重心从『改写』扩到『改写 + 语气护栏』，新增 8 类**非断言护栏**：
疑问、条件、时间对比、双重否定、自我修正、否定的动作、主观担忧、主语转移。
它们按 `knowledge/intent_risk_classes.json` 的风险分级决定挡谁——`ask_*` 类不受限制（提问本来就是疑问句），
`fact_*` 类一律受限。这一层既提高召回，也把上面这 19 个口子堵上。

---

## 3. 设计：四层，从最便宜的开始

总原则：**只放宽召回，不放宽安全**。护栏顺序不变——新增层全部插在 `FastIntentClassifier` 之后、`shouldEscalate` 之前，且其结果照样过 `isUncertainBreathingClaim` / 极性问句 / 对比否定三道现有闸。

### L0 · 文本归一化（新增，纯函数）

新文件 `FirstAidRouting/TranscriptNormalizer.swift`，规则表落 `knowledge/transcript_normalization.json`：

- 去语气词/迟疑：`嗯/呃/那个/就是/然后/我看看/怎么说呢`
- 去 ASR 标点与全半角差异、去重复字（`没没没有反应`）
- 否定族归一：`没什么X → 没有X`、`一点也不X / 一点都没X → 没有X`、`不太X → 没有X`（**标记为 hedged**，见下）
- 同义字归一：`看不见 → 看不到`、`喘气 → 呼吸`（仅在否定上下文）、`歇/停下 → 停`
- 反复问句归一：`对不对 → 对吗`、`行不行 → 行吗`、`可不可以 → 可以吗`

正则表**同时**跑原文和归一文；归一命中记 `0.86`（仍高于 0.85 下限，但低于原文的 0.9），并在 `ResolvedIntent.source` 上加 `.normalizedRegex`，便于日志区分。

⚠️ `不太X / 好像X` 这类归一**必须打 hedged 标记**并强制走 `uncertainty` 分支——"好像不太喘了"归一成"没有呼吸"再当成确定事实，就是把犹豫升格成 CPR 触发，正是 `isUncertainBreathingClaim` 存在的理由。

### L1 · 阶段答案空间打分器（本方案的主体）

新文件 `FirstAidRouting/StageAnswerScorer.swift` + 数据 `knowledge/stage_answers.json`。

每个 stage 声明"教练刚问的问题的合法答案集"，每个答案带：正向短语集、反向短语集（anti-keywords）、极性（肯定/否定）。打分 = 字级 bigram 覆盖率 ⊕ 复用现有 `PhoneticIntentMatcher` 的拼音模糊代价，减去 anti-keyword 惩罚。

- 只在**正则表 + flow fast path + 拼音网全部落空**时运行
- 只在**本 stage 的允许意图集**内评分（集合来自已有的 `knowledge/nlu_slots.json`，不新造真值源）
- 成本微秒级，无模型

**双阈值（安全核心）：**

| 意图类别 | 阈值 | 理由 |
| --- | --- | --- |
| 提问类 `ask_*` / UI 类 | 宽（≈0.55） | 最坏后果是多答一句正确的安全话术 |
| 事实类且会推进 stage（`no_normal_breathing` / `patient_unresponsive` / `emergency_called`） | 严（≈0.78）且必须过 hedge/极性闸 | 误判方向只有一个是危险的：把在呼吸的人判成没呼吸 |
| `scene_unsafe` / `signs_of_life` 等"往安全方向退"的意图 | 宽 | 误触发只会让流程更保守 |

### L2 · 把 `BreathingNluClassifier` 接上（S3 同步）

在 `IntentResolver.resolve` 里、拼音网之后、`shouldEscalate` 之前插入：stage == S3 时调 `BreathingNluClassifier().resolve(transcript:stage:)`。它已带 `absentNormal` 先于 `presentNormal` 的安全排序与 `question` 优先的排序，且已有测试。零新增风险，纯接线。

### L3 · 落空时的阶段化澄清追问（已确认要做）

新文件 `FirstAidLiveCore/ClarifyPrompter.swift`，词条落 `knowledge/safety_phrases.json`（该文件已有 `uncertain_breathing_high_risk` 这类条目，沿用其 schema）。

- 触发条件：本回合**没有产生任何 action**（或 action 的 TTS 被 `isRepeatTts` 抹空）**且**意图为 nil
- 内容：一句二选一的封闭追问，例：S2「没听清 —— 他有反应吗？说"有"或"没有"。」S3「没听清 —— 他胸口有起伏吗？说"有"或"没有"。」
- 节流：同一 stage ≥6s 一次；**播报中不打断**；**连续两次仍落空**改为「点屏幕上的按钮告诉我」并高亮 `SupplementaryActions` 的主按钮
- **S7 按压期不出声**，只做视觉（保持"沉默默认"范式；出声会打断按压节奏）
- 这条追问**不经过 reducer**，是 dispatcher 层的直接 TTS/UI 投递，不写事实、不推进 stage

同时把识别原文与解析结果从 `log` 提到 `LiveCoachView` 的常驻小字区，用户能看见"它听到了什么"。

### L4 · S3 同步 Gemma（带 700ms 硬超时）—— **S2 已从本轮范围移出，见下**

> **修正（实现期发现）：S2 做不了，原因不是工作量，是 prompt。**
>
> `EdgeNluPolicy` 只是**标签白名单**，模型该怎么理解这些标签写在 `NluSystemPrompt.text`
> 里，而那段 prompt 与 Android 逐字节对齐（`SeamPromptBuilder`，本方案明列为不可动），
> 内容通篇是**呼吸语义**。给 `byStage` 加一个 `S2_CHECK_RESPONSE` 条目，模型看到的
> 仍然是那段呼吸 prompt，只是被允许输出反应类标签——它会继续吐呼吸标签，然后被
> 白名单全部拒掉，白烧一次 700ms 预算和一格每分钟额度。
>
> 要真做 S2，得先有一段 S2 的 seam prompt，而它必须先在 Android 侧成型才能保持三端
> 同构——那是 Android 的活，不在「仅 iOS」的范围里。
>
> 代价可接受：S2 的漏判本来就不靠模型补。实测里 S2 的失败全是措辞问题
> （「他好像没什么反应」「咋叫都不吭声」「怎么喊都没用」），L0 的一条改写规则加 L1 的
> 24 条词表就在**零延迟**下覆盖掉了，比一次 700ms 的模型调用更快也更可测。
> S3 保持现状（六个呼吸标签，prompt 本来就是为它写的），同步化的收益全在这里：
> 把「只能纠正下一句一模一样的话」变成「纠正当前这一轮」。

- `EdgeNluPolicy.byStage` **不动**
- 在 `GemmaNluAugmentor` 上新增 `resolveNow(transcript:stage:deadlineMs:)`：走同一个 `GemmaNLUEngine`，调用侧竞速硬截止；超时立即放弃并落到 L3 追问，**绝不阻塞**
- 依据：Phase 0.5 实测 4 个 seam p95 为 344/468/339/576ms，NLU seam 预算 1500ms，700ms 截止在 p95 之上、在预算之内
- 顺序：只有 L0/L1/L2 全落空才走 L4；命中后仍以 `.gemmaNlu` 事件（`confidence: nil`）注入，享 0.75 强置信下限——这条既有约定不动
- 默认仍在 `--nlu` 之后；不带 flag 的构建行为与今天逐字节一致

> **修正（实现期）：截止时间是调用方的，不是 `flags.nluTimeoutMs` 的。**
>
> 原方案写的是「`flags.nluTimeoutMs = 700` 单次覆盖 + 调用侧竞速」。实现时只保留了后半句，
> 前半句**刻意没做**，两个理由：
>
> 1. 覆盖生成超时并不能封住等待。`nluTimeoutMs` 只约束生成本身，而排在别的 seam 后面的
>    调度排队、卡住的 native 调用、没跑完的 prewarm 都在它之外。真正让 700ms 成为硬上限
>    的是调用侧那场竞速——引擎在干什么都一样，到点就返回。
> 2. 把生成砍在 700ms 会**毁掉超时那一路的全部价值**。现在超时的那次生成是留着跑完的，
>    结果照样写进 `cachedIntentLabel` 读的同一份缓存：晚了 100ms 的答案仍然能纠正下一轮，
>    也就是「输掉竞速后退回原来的异步路径」。砍掉生成，这条就只剩纯亏。

### 最终仲裁顺序

```
按钮 → flow fast path → 正则(原文) → 拼音网
     → 【非断言护栏：把上面任何一层拿到的"事实"打回】
     → 正则(L0 归一) → L2 呼吸 NLU(S3) → L1 阶段打分器
     → L4 同步 Gemma(S3, ≤700ms)
     → 全落空/被打回 → L3 澄清追问
```

护栏的位置是实现期定下来的，值得单独说明：它**在确定性层之后、扩召回层之前**。

- 放在最后不行：`IntentResolver` 今天就会把「怎么算没有正常呼吸」判成 `no_normal_breathing`、
  把「我忘了打120」判成 `emergency_called`。护栏要挡的正是这些**已经能命中**的句子，
  排在扩召回层后面就永远轮不到它。
- 被打回之后仍然继续往下走，不直接进 L3：`question` 类在
  `intent_risk_classes.json` 里是**豁免护栏**的，所以「怎么按压」在 S6 会被护栏从
  `continue_cpr` 打回、再被 L1 接成 `ask_next_step`——回答这个问题，比默默启动节拍器好，
  也比再问一遍好。`fact_*` 类走不了这条路，因为 `StageAnswerScorer.resolve` 会对每个
  候选重新过一遍同一个护栏。

---

## 4. 文件清单

**新增（已写）**
- `knowledge/transcript_normalization.json` — L0 规则表：13 个语气词、15 条改写、8 条非断言护栏
- `knowledge/intent_risk_classes.json` — 6 档风险分级，两个消费者（护栏降级 / L1 阈值）共用一张表
- `knowledge/stage_answers.json` — L1 阶段答案词表，10 个 stage
- `knowledge/clarify_prompts.json` — L3 话术表
- `FirstAidRouting/TranscriptNormalizer.swift`、`StageAnswerScorer.swift`、`IntentRiskClasses.swift`
- `FirstAidRouting/IntentResolver+ParaphraseRecovery.swift` — 整个恢复栈，单独一个文件，让 `IntentResolver.swift` 仍然一眼看得出是 JS 的逐行 port
- `FirstAidLiveCore/ClarifyPrompter.swift`、`FirstAidLiveUI/Coach/ClarifyStrip.swift`
- `test/fixtures/paraphrase_corpus.json` — 220 正例 + 86 反例，7 组
- `scripts/parity/l0Normalizer.mjs`、`l1Scorer.mjs`、`paraphrase{Baseline,L0Probe,PipelineProbe}.mjs` — JS oracle 与实测工具
- 测试：`TranscriptNormalizerTests`、`StageAnswerScorerTests`（含 `IntentRiskClassesTests`）、`ParaphraseRecoveryTests`、`ParaphraseRecoveryMutationTests`、`ClarifyPrompterTests`、`LiveNluTurnPolicySyncTests`、`GemmaNluAugmentorResolveNowTests`

**修改（已改）**
- `FirstAidRouting/IntentResolver.swift` — 新增 `Options.paraphraseRecovery`（四个开关，**全部默认 false**）与恢复栈挂点
- `FirstAidRouting/ResolvedIntent.swift` — `IntentSource` 增 4 个 case、`EscalationReason` 增 4 个、新增 `RecoveryTrace`
- `FirstAidLiveCore/LiveNluAugmenting.swift` — 协议新增 `resolveNow(transcript:stage:deadlineMs:)`（L4）
- `FirstAidLiveCore/LiveNluTurnPolicy.swift` — 新增 `shouldResolveSynchronously(_:stage:)` + `syncEligibleStages`（L4）
- `FirstAidNluBridge/GemmaNluAugmentor.swift` — 实现 `resolveNow`：`RaceBox` 截止竞速 + `completeAfterDeadline`（超时那次生成留着跑完并入缓存）
- `FirstAidLiveUI/LiveSessionViewModel.swift` — 落空分支调 `ClarifyPrompter`，新增 `@Published clarifyPrompt`；L4 的 `syncNluDeadlineMs` / `pendingSyncNluTurn` / `resolveSynchronously`
- `FirstAidLiveUI/Coach/CoachBodies.swift` — 三处布局挂 `ClarifyStrip`
- `FirstAidCopilotApp/ContentView.swift` — 应用侧把开关打开（`paraphraseRecovery: .enabled` + `clarifier:` + `syncNluDeadlineMs: 700`）
- `scripts/ios/syncSharedAssets.sh` — 四份新词表进 `KNOWLEDGE_FILES`

**不动（本轮确认）**
- `src/voice/` 与 Kotlin 侧 —— 本轮范围就是「仅 iOS + 共享词表落 knowledge/」
- `SessionReducer` / `StageTransition` / `ActionValidator` / `AgentTurnRunner` —— 医疗决策层一行不改，这是本方案能安全落地的前提
- `SeamPromptBuilder`、`EdgeNluPolicy` —— prompt 字节对齐，见 L4 那节的修正
- `FirstAidKnowledge/KnowledgeBase.swift` —— 三个新表各自按 `PhoneticIntentMatcher` 的姿态直接读资源包（**缺表即降级为今天的行为**），而不是走 `KnowledgeBase` 的 `fatalError` 路径。理由：这些层都是确定性路径之外的**增量**，丢了表退回今天是安全的；`KnowledgeBase` 管的是校验器的白名单，丢了会**放宽**校验，两者的失败方向相反

---

## 5. 安全约束（评审时按这几条卡）

1. 新增层**只能**在确定性层全部落空后运行，永远不覆盖已确信的正则/快路径答案
2. 高危呼吸意图必须继续过 `isUncertainBreathingClaim`（不确定 / 极性问句 / 对比否定 → `clarify_breathing`）
3. 事实类意图用严阈值，提问类用宽阈值——**不允许共用一个阈值**
4. L0 的 hedge 归一必须携带 hedged 标记，不得把犹豫升格成确定事实
5. 澄清追问不写事实、不推进 stage、S7 不出声
6. L4 超时即放弃，不得阻塞热路径

---

## 6. 验收标准

- 新建 `test/fixtures/paraphrase_corpus.json`：每个 stage ≥20 条真实口语改写（含 §2.3 全部反例），带标注
- 正向：改造后命中率从当前基线（先跑出来，见 §7 第 0 步）提升到 **≥85%**，S2/S3 **≥90%**
- 负向（必须保持不变，一条都不许回归）：
  - App 自己的播报被听回去 → 仍被 `AsrFinalGate` / `isResponseCheckQuestion` 拦住
  - 「有没有呼吸？」等极性问句 → 仍是 `clarify_breathing`，**不是** `no_normal_breathing`
  - 「救护车还没到 / 在路上」→ 仍**不**触发 `paramedics_arrived`
  - 「我看不太清他有没有呼吸」→ 仍是 hedged，不直接触发 CPR
  - 「要不要打120」→ 仍是 `ask_emergency_call`，不是 `emergency_called`
- 现有 198 个测试全绿（`swift test` on macOS，20 个 suite）
- **每个新测试都要按 mutation 验过**：先证明它在改动前的代码上是红的，再接受它变绿

---

## 7. 分期

| 阶段 | 内容 | 状态 |
| --- | --- | --- |
| **0** | 语料 + JS oracle + 实测探针 | ✅ 已跑，数字见下 |
| **1** | L0 归一化 + 非断言护栏 + L2 接线（`BreathingNluClassifier` → S3） | ✅ |
| **2** | L1 阶段答案打分器 + `stage_answers.json` + 分档阈值 | ✅ |
| **3** | L3 澄清追问 + `ClarifyStrip` | ✅ |
| **4** | L4 `resolveNow` 700ms 同步路径（S3；S2 移出范围，见上） | ✅ 含真机实测；实测又改出方向护栏 + 热降频闸 |
| **5** | 把四份词表回灌 Kotlin + JS | 本次范围外 |

### 实测结果（`node scripts/parity/paraphrasePipelineProbe.mjs`）

语料：220 正例 / 78 条 router 负例（另有 8 条由 `AsrFinalGate` 前置拦截）。

| 流水线 | 命中 | 召回 | 反例漏防 |
| --- | --- | --- | --- |
| base（今天） | 43 | **19.5%** | 22 |
| +L0 | 55 | 25.0% | 1 |
| +L1 | 217 | **98.6%** | 1 |

**回归 0 条**，修好既有漏防 21 条，新增漏防 0 条，归一化幂等 ✅。

| 组 | base | +L0 | +L1 |
| --- | --- | --- | --- |
| S1_scene | 13.3% | 20.0% | 100.0% |
| S2_response | 9.4% | 21.9% | 100.0% |
| S3_breathing | 14.7% | 29.4% | 97.1% |
| S4S5_call | 13.3% | 13.3% | 100.0% |
| S6_ready | 33.3% | 33.3% | 96.7% |
| S7_questions | 18.8% | 21.9% | 100.0% |
| S7S8_facts | 34.4% | 34.4% | 96.9% |

`swift test`（FirstAidCore）：**248 / 248，26 个 suite 全绿** —— 含 73 个 `intent_routing`
conformance case 在开关关闭时逐字节不变（`ParaphraseRecoveryDisabledTests` 是它的单元版）。
`swift test`（FirstAidLive）：**125 / 125，14 个 suite 全绿**，含 15 条 `ClarifyPrompterTests`。

### mutation 验证的做法（与项目规矩的一点偏离）

项目规矩是「先证明测试在改动前的代码上是红的」。这里没有靠手动改回旧代码再跑一遍——那要求
把 `knowledge/` 弄脏并同步进资源包，而本次会话里 Bash 反复不可用，脏树跨越一次中断就可能
留下半同步的表（实际发生过一次，`--check` 抓到了）。

改为把 mutation **写成常驻测试**：`ParaphraseRecoveryMutationTests` 用内联的最小残缺表
（各层都有 `init(raw:)`）分别重建 L0 / 风险表 / L1，同时断言「残缺表复现 bug」和「修好的表
不复现」。好处是这份证明进了 CI、不需要脏树，而且成对断言——谁把 bug 改回去，隔壁的正向
测试就红；谁为了让它变绿而弱化正向测试，这边仍然绿，两者不再一致，那本身就是信号。

覆盖 5 条：让步句前瞻、`negated_action` 动词表、`clarification` 护栏豁免、单字短语打分、
S6 `overridable_intents`。另外 6 处修正（S6 折叠、跨阶段仲裁、单字打分、三条 anti_phrases）
在探针上有**真实的 before/after 实测**，比合成 mutation 更强——修之前的错误输出都记录在
上面那三轮探针结果里。

### 刻意保留的 3 条漏判 + 1 条漏防

- `能感觉到气` / `好像有气了` —— 都被 `fact_critical` 的 `requires_not_hedged` 挡下。
  第二条是**设计上正确**：一句犹豫的 ROSC 报告不该停止按压（「易开难停」）。第一条是
  `nlu_slots.json` 的 `escalation_markers.uncertain` 里有「感觉」造成的**误判犹豫**，
  但失败方向安全（不下「呼吸正常」的结论 = 不撤 CPR），而改那张表会同时改 Node/Android
  的升级面，超出本轮范围。
- `好，压` —— L1 词表里没有对应说法，加一条裸「压」会让 S6 任何含「压」的句子都满分，
  不划算。落到 L3 追问「可以开始按压了吗？可以就说开始」，正好教会那个词。
- `他老婆问还要多久` → `ask_can_stop` —— base 就漏，且 `question` 类误判的代价只是多播
  一句本来就正确的安全话术，不改按压指令。

### L4 落地记录

L0/L1/L2 已经把召回抬到 98.6%，L4 的收益是把 Gemma 从「只能纠正下一句一模一样的话」变成
「纠正当前这一轮」—— 之所以值得做，是因为「先答后纠」有个洞：纠正只在救助者**重复同一句话**
时才生效，而没被听懂的人通常会换个说法，缓存里那条标签就压在一个再也不会回来的 key 上。
换句话说，异步纠正对它唯一为之而生的那类输入几乎是死的。

落地的东西：

- `LiveNluAugmenting.resolveNow(transcript:stage:deadlineMs:)` + `GemmaNluAugmentor` 实现。
  缓存**先于**预算检查（救助者重复自己是常见情形，命中就不花模型调用）；`beginResolve` 仍是
  进入每分钟额度与在途去重的唯一入口，所以同步和异步不会为同一句话重复扣费。
- `LiveNluTurnPolicy.shouldResolveSynchronously(_:stage:thermalState:)` + `syncEligibleStages`，
  严格窄于 `shouldResolveInBackground`，三个条件：**必须 `intent == nil`**（只 `escalated` 太宽
  ——一句犹豫的呼吸陈述是带着 `clarify_breathing` 升级的，那是个已经在推进对话的真答案，等它
  只会延迟一个已经做出的决定；这里没有答案可延迟，替代方案就是 L3 让人再说一遍）、stage 有
  烘焙好的 NLU policy、以及**设备没有热降频**（见下面的实测）。
- `LiveNluTurnPolicy.syncCommittableIntent`：同步路径**只朝一个方向落事实**（见下）。
- `LiveSessionViewModel.resolveSynchronously`，`ContentView` 传 `syncNluDeadlineMs: 700`；
  view model 在 `nlu == nil` 时把它归零，没带 `--nlu` 的构建不会花这个等待去学到零。
- 单测：`GemmaNluAugmentorResolveNowTests` 9 条 + `LiveNluTurnPolicySyncTests` 10 条。
  三套 suite 全绿：FirstAidCore 248、FirstAidLive 135、GemmaRunner 181。
- 真机（iPhone 15 Pro）：确定性全程 S1→S9 通过（节拍 8/7 拍每 4s、报告 275 字）；
  `--nlu --probe-only` 用真模型跑通 L4，数据见下。

两个实现期发现，都值得记住：

- **task group 实现不了截止竞速。** 第一版用 `withTaskGroup` 竞速「生成」和「`Task.sleep`」，
  测试里 150ms 的截止老老实实等了 5216ms。两条叠起来的原因：`await task.value` 对
  `Task<_, Never>` 会**忽略等待方自己的取消**，所以 group 里那个等生成的 child 取消不掉；而
  `withTaskGroup` **不到所有 child 结束就不返回**，`group.cancelAll()` 也放不了它。换成
  `RaceBox`（NSLock + 一次性 continuation，与 `PriorityScheduler.RequestDeferred` 同形），
  18/18 用 0.164s 跑完。**这个 bug 是自己的测试抓出来的**——一个只断言「返回了 nil」而不断言
  「多久返回」的测试会全绿放过它。
- **700ms 里必然会有第二条 ASR final。** 处理成两条规则：等待期间到达的 final 直接**丢弃**
  并写进日志（`pendingSyncNluTurn`），因为把它排队意味着两轮叠着跑同一个 S3 问题；等待返回时
  **重新核对 stage**，摄像头有可能在这 700ms 里已经推进了阶段，那么这个答案回答的是一个不再
  在屏幕上的问题，要丢掉。

### L4 真机实测（iPhone 15 Pro，2026-08-10）

`--nlu --self-test --probe-only`，4 句无正则可依的 S3 话直打 `resolveNow`。内存不是瓶颈：
启动可用 3361MB，预热后 3006–3015MB（模型 mmap 约 350MB），4 次生成后仍有 ~2873MB。

| 轮次 | 截止 | 热状态 | 逐条耗时 | 700ms 内命中 |
| --- | --- | --- | --- | --- |
| A | 8000ms | 凉（未记录） | 410 / 417 / 1096 / 2055 ms | 2/4 |
| B | 700ms | 同上偏热 | 746 / 745 / 746 / 747 ms（全部到点） | 0/4 |
| C | 8000ms | **critical** | 3583 / 826 / 1878 / 480 ms | 1/4 |

三条结论，都改了代码：

1. **700ms 只在设备凉、且生成短的时候够用。** 凉机快簇是 410/417ms，稳稳在 700ms 内；长尾
   1.1s/2.1s 到点放弃、落到 L3 —— 这正是设计想要的（不卡壳），但意味着 L4 的期望收益比方案里
   估的低。截止值仍定 700ms：它在快簇之上、在长尾之下，正好是「要么快答、要么别等」。
2. **热降频会把它打成纯亏。** C 轮 `thermalState=critical` 下最快 480ms、最慢 3583ms，此时
   700ms 的等待大多只买到一段沉默。所以 `.serious` 及以上**直接跳过同步等待**，立刻问 L3，把
   纠正留给后台那一路。`.fair` 仍然等：Phase 0.5 的四 seam 满载跑就在 `.fair`，且每个 seam 都
   过了 p95 闸，把 `.fair` 当降频等于把功能关掉。
3. **模型会给一句没有极性的话编出极性，而且方向危险。** 「胸口那块我盯着看了半天」——通篇
   没有「有/没有」——模型两次都答 `normal_breathing`（A 轮、C 轮各一次）。在 S3 这不是小错：
   它会写下「呼吸正常」，把流程带离按压。于是同步路径改成**只朝一个方向落事实**
   （`syncCommittableIntent`）：`no_normal_breathing` / `agonal_breathing` 朝按压走，误判的代价
   是给一个还在呼吸的人做按压，这是协议本来就接受的；`normal_breathing` / `signs_of_life` /
   `patient_recovered` 朝停走，误判的代价是一条命。模型的猜测够格做前者，不够格做后者——就是
   「易开难停」的原话。被拒的答案落到 L3，而那句追问恰好就是把极性问清楚。

   ⚠️ **同一个隐患在既有的异步纠正路径上也存在**：`EdgeNluPolicy` 白名单里六个呼吸标签全在，
   包含 present 那两个，`LiveNluTurnPolicy.correction` 不做方向筛。那条路与 Android 逐字节对齐，
   收紧它是三端改动，不是 iOS 一家的事，本轮只记录不动手。

**验真机时发现的第三个缺陷（不在本方案范围内，但挡住了验证）：`--self-test` 装了两套 Gemma。**
`SelfTestRunner.run()` 原来自己调 `ContentView.makeViewModel()`，于是 `--nlu` 下会装出**第二个**
`LiteRTInferenceRunner` + `GemmaNLUEngine` —— 正是 `GemmaNluSetup` 注释里警告过的重复。比浪费
更糟：只有 ContentView 那套被 prewarm，而 `LiteRTInferenceRunner.run` 是**故意不惰性加载**的
（返回 `engine_not_ready`，好让 30s 的模型加载永远不会掉进复苏中间），所以 `--nlu --self-test`
里每一次模型调用都因为一个与被测内容无关的理由失败。已改成共用 `ContentView.assembled`，
prewarm 走一个 `@MainActor` 记忆化的 `prewarmNlu()`——`LiteRTInferenceRunner` 是 actor，它的
`prewarm` 在 `engine == nil` 之后还有 await，两个并发调用能双双通过那道 guard 各加载一个 2.4GB
引擎；主 actor 上的记忆化让这条路走不通。

同时给 `SelfTestRunner` 加了 `NLU_PROBE` 段：脚本跑完后用 4 句无正则可依的 S3 话直接打
`resolveNow`，逐条打印实测耗时与结果。单测证明的是「竞速会按我们的时间返回」（对着假引擎），
只有真机能回答「**热**引擎到底有多大比例落在 700ms 里，以及它对这类句子答什么」。

**真机跑 `--self-test` 的两条环境前提（踩过才知道，写进 runbook）**

1. **长脚本会在随机位置被 `App terminated due to signal 9` 打断；最可能的原因是设备走 Wi-Fi 连的。**
   `xcrun devicectl device info details` 里 `transportType: localNetwork` / `tunnelTransportProtocol: tcp`
   —— `--console` 是跑在这条 TCP 隧道上的，隧道一抖，devicectl 就把它拉起的进程收掉，报出来正好是
   signal 9。这解释了「死点每轮都不一样」，也解释了为什么约 15s 的 `--probe-only` 屡屡跑通、
   约 35~40s 的完整脚本屡屡跑不完。**决定性验证是插线跑一次**（USB 下 `transportType` 会变成
   `wired`），本轮没有线，所以这条只写成「最可能」。

   排除掉的三个（每个都是量出来的，别再重复走一遍）：
   - **不是内存。** 逐步打 `os_proc_available_memory()`：全程平钉在 ~3020MB（预热后 3011MB，
     十步走完还是 3021MB），没有任何走向 jetsam 的迹象。模型 mmap 只占约 350MB。
   - **不是锁屏。** 先怀疑的是它，而且锁屏确实会以另一种方式挡路：完全锁屏后 devicectl 连启动都
     不给，直接报 `RequestDenied … device was not, or could not be, unlocked`。但在 `SelfTestRunner`
     里加了 `UIApplication.shared.isIdleTimerDisabled = true`（保留着，它本身是对的）之后照样死，
     死点还前移了。
   - **不是热，也不是模型。** 失败样本里 `热=critical` 和 `热=serious` 都有；更关键的是**不带
     `--nlu`**（根本没加载模型）的那一轮也在第 3 步被 signal 9 杀掉，而同一个二进制在 21:27 那轮
     跑完了全程。有模型/没模型、烫/不太烫，两边都有成功也都有失败。

   **实践结论**：只想验 L4 就用 `--probe-only`，它短、稳；要跑完整 `--nlu` 脚本，插线。
2. **`devicectl device copy to` 的 `--destination` 是完整文件路径，不是目录，而且它不建中间目录。**
   指到 `Library/Application Support/Models`（容器里还没有 `Models/`）会写出一个 2.4GB 的**文件**
   叫 `Models`，`isUsableModel` 因为没有 `.litertlm` 后缀拒收 —— 于是 `model_not_found`，和「压根
   没推过模型」一模一样，而且那个文件还挡住 `Models/` 以后变成目录，只能靠卸载清掉。
   `Run-FirstAidCopilotAppOnDevice.sh` 已改成推到 `Library/Application Support/<basename>`
   （`ModelStore.importedModelURL` 本来就会扫 Application Support 根，有对应单测）。

### 实现期发现的两个设计缺陷（已修，值得记住）

- **`interrogative` 护栏会把让步句当成疑问句。** `(怎么|咋|…)` 裸匹配会命中
  「怎么喊都没用」「咋叫都不吭声」「怎么弄都醒不了」——这三句全是 S2 词表里的**正例**，
  而且是最典型的无反应表述。加了否定前瞻 `(?!.{0,4}[都也])`。教训：一条新护栏挡掉的
  正例可能比它修掉的误判还多，护栏也要过语料。
- **`clarify_*` 不能受护栏约束。** 第一版把 `clarify_breathing` 放在 `fact_conservative`
  里（受护栏约束）。逻辑是循环的：护栏之所以命中正是因为这句话不确定，再拿不确定去
  否掉「我不确定」这个结论，剩下的只有静音——而护栏降级的目标恰恰就是 `clarify_*`。
  单独开了 `clarification` 档，`blocked_by_nonassertive_guards: false`。

- **单字短语白送 0.7 分。** 打分公式里，短语没有 bigram 时我把 bigramCoverage 记成了 1.0，
  于是任何一个字的短语无论出没出现都先拿 0.7。实测后果：S5 的「嗯，打了打了」判成
  `continue_cpr` —— 短语「行」在一句没有「行」的话上拿了 0.7，过了 `fact_gated` 的 0.60，
  把所有真候选都压下去了。改成：无 bigram 时得分就是 unigram 覆盖率。

- **S6 的漏判其实是一处没 port 的层。** `src/voice/service.js` 有
  `READINESS_FAST_PATH_OVERRIDABLE_INTENTS`：在 S6 确认闸，`compressions_reported` /
  `step_done` / `no_normal_breathing` / `agonal_breathing` 都是 advance-compatible，一律折进
  `continue_cpr`。这层在 **service** 里而不是 `intentResolver.js` 里，conformance 语料照不到，
  于是 **iOS 和 Android 都没有它**。后果很具体：「那我按了啊」落到 `compressions_reported`、
  「手叠好了」落到 `step_done`，两者都不写 `cpr_state.started`，而 `stateMachine.js:75` 的
  S6→S7 只认这一个条件 —— 教练卡在 S6 重发同一句，再被 `isRepeatTts` 抹成空串。
  **卡住的表现就是静音**，正是用户报的那个症状。现在以
  `stage_answers.json` 的 `overridable_intents`（数据，不是代码）把这张表补了回来。

### 顺带查出来的上游缺陷（本轮修不了，已锚测试）

`src/voice/stt.js` 的 `signs_of_life` 模式以一串**未锚定**的候选结尾，其中有「动了」，
而「他又**不动了**」字面含「动了」。于是 MONITOR 阶段最要紧的那一句——**恶化再入**
（已经复苏过一次的病人又不动了 → 立刻重启按压）——会被判成 ROSC，极性完全反了。

这条**已经被跨阶段仲裁盖住了**：`signs_of_life` 不在 MONITOR 的答案空间里，所以 L1 接管并
改判成 `continue_cpr`（重启按压），实测已验证。同一条仲裁还顺带修掉了另外几条同源错误：
「手动了一下」/「他睁眼看我了」在 S2 被判 `signs_of_life`（应为 `patient_responsive`）、
「半天才动一下胸口」在 S3 同样（应为 `agonal_breathing`）、「行**动了**」在 S6 也是。

但**根因还在**：任何一个答案空间没覆盖到的 stage 上，同一句话仍然会翻极性。彻底的修法是给
`stt.js` 那串候选加 `(?<!不)` 前瞻，而 `stt.js` 是三端共同的真值源，得一起改——超出本轮
「仅 iOS」的范围。

- 回归锚点：`ParaphraseRecoveryTests.offStageAnswersAreReDecided`
  ——它同时断言「基线仍然判错」和「仲裁后判对」，所以上游修好那天它会变红并指出该删哪一半
