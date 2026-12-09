# iOS 功能 D：主动陪伴与主动提醒（v1）

## 范围与默认状态

功能 D 只在成人 CPR 的 `S7_CPR_LOOP` 中工作，默认关闭。只有启动参数同时包含 `--nlu` 与 `--proactive` 时，App 才装配主动 cue 的模型润色器和语音输出。未启用时，Live 会话不会创建 cue、调用模型、发起 TTS、写入主动功能日志或显示辅助条。

主动陪伴不是医疗决策来源。它不产生 `PerceptionEvent`、不调用 reducer、不修改 `SessionState`、不切换 stage，也不改变 `RuleFeedbackEngine` 与 `CprCorrectionAdvice` 的确定性技术纠错。

## 规则层

`FirstAidLiveCore.ProactiveCoach` 仅接收不可变 `ProactiveSnapshot`，并输出不可变 `ProactiveCue`。它不读取模型、不发语音，也不写 session。snapshot 包含当前 stage、CPR 开始时间、AED 可用状态、可信视觉读数、当前的 `CprCorrectionAdvice`、最近一次高优先级语音时间和当前时钟；因此规则可在不接入相机、麦克风或设备的情况下测试。

cue 只有三种，并且每一种从创建时起只在八秒内有效：

| cue | 触发 | 固定安全模板 |
| --- | --- | --- |
| AED 协作 | CPR 开始后第 30–38 秒，AED 尚未到达；一个 CPR session 最多一次 | 如有旁人，请尽快取 AED；你继续按压。 |
| 换手准备 | 每个两分钟周期的第 105–113 秒；每周期一次 | 如有同伴，准备快速换手，尽量不停按压。 |
| 稳定鼓励 | 可信视觉、`CprCorrectionAdvice.good`、最近 45 秒没有普通规则语音后；最多每两分钟一次 | 保持这个节奏，继续按压。 |

错过 AED 或换手的八秒窗口时，规则直接放弃该 cue，绝不在之后补播。时钟回拨不会重新打开已经消费的节奏槽。离开 `S7_CPR_LOOP` 会清除稳定窗口和界面辅助条；异步润色返回后还会再次检查 stage 和过期时间。

## 模型边界

`GemmaProactivePolisher` 使用现有 `.polish` seam、`SeamPromptBuilder.proactivePrompt`、`proactiveTimeoutMs`（默认 1,500 ms）和 `PriorityScheduler` 的最低优先级（2）。App 只创建一个 `LiteRTInferenceRunner` 和一个调度器，NLU（优先级 0）与主动润色共用它；因此不会加载第二个模型，也不会形成独立的主动队列。

模型输入只来自 cue 的固定模板、cue 类型、`S7_CPR_LOOP` 和固定语气，不能携带状态机控制、工具动作、自由医疗上下文或用户原话。模型超时、未预热、队列满、运行失败或安全 guard 拒绝时一律返回 `nil`；调用方直接使用固定模板，不重试。

`ProactivePolishGuard` 只接受单行、非空、不超过 30 个字符的中文短句（`AED` 是唯一允许的拉丁缩写）。它拒绝 Markdown、JSON、代码块、停/暂停按压、诊断、结果承诺、恐吓和责备。三种语义锚点分别是：

- AED：`旁人`、`AED`、`继续按压`；
- 换手：`同伴`、`换手`，以及 `不停按压` 或 `按压别停`；
- 鼓励：`继续按压` 或 `保持节奏`。

`FirstAidNluBridge.GemmaProactiveCuePolisher` 是唯一同时依赖 Live cue 与 Gemma 请求类型的适配器，保持 `FirstAidLive` 不依赖 `GemmaRunnerCore`。

## 交付与 UI

`LiveSessionViewModel` 在每次 CPR 质量更新后评估规则，并在独立 `Task` 中可选地请求润色；它不等待模型，也不阻塞 `submit(_:)`。在模型返回时，会再次核对：仍处于 S7、cue 未过期、TTS 空闲、没有电话/音频中断。任何失败都直接 `discard`，不排队。

`LiveProactiveCueOutput` 使用与普通指导相同的 `LiveTtsSink`、`AVSpeechSynthesizer` 与 `SpeechPlaybackMonitor`。因此主动语音开始时，同一套“教练说话时关闭识别”保护也会生效。普通指导、120 通话相关音频、现有播放以及电话中断均优先于主动 cue。

接受的 cue 同时语音播报，并通过 `proactiveCueText` 在主 CPR 指令正下方显示最多八秒的辅助条。该条属于正常 VStack 布局而非 overlay，不会覆盖主指令、技术纠错卡、AED 指引、拨号界面或节拍器。

## 验证重点

单测覆盖规则的 stage/开始时间门控、AED 一次性、换手周期、八秒失效、稳定窗口、技术纠错/高优先级语音重置、冷却、重复评估与时钟回拨；润色 guard 覆盖三类合法句、固定模板、30 字边界、结构化输出、缺锚点和所有安全禁项；Gemma 单测覆盖开关关闭、`.polish` seam、1,500 ms 预算、运行失败和 bridge 输入映射。

真机验收仍需在预热模型的情况下连续运行两个 CPR 周期，确认 NLU 优先、节拍不断、主动语音不重叠，并分别检查 AED 有/无、单人/多人、持续技术异常、电话返回与相机失去追踪。运行日志应记录 cue 创建、模型接受/拒绝、模板回退、过期丢弃和实际播报时间。
