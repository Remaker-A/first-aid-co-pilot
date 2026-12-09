# iOS 空 Terminal 受控语音恢复设计

## 背景与真机证据

iPhone 15 Pro 的端侧 `zh-CN` `SFSpeechRecognizer` 能持续给出准确 partial，
例如 `县城 → 县城安全 → 现场安全`，但在 1000ms 自动端点后返回空的 terminal
result。`endAudio() + finish()` 与仅 `endAudio()` 的真机 A/B 都得到
`recognizerEndedWithoutFinal`，因此问题不在端点时长、TTS 或两种结束 API 的组合。

当前实现只允许非空系统 final 进入解析，这使准确文字可见但永远不能推进流程。

## 目标

当且仅当 Apple 已经给出终止边界、最后一个 partial 在端点前稳定至少 1000ms，
并且当前 stage 的确定性规则能够无歧义地解析该文本时，允许用该文本完成本轮。

该恢复不得把 partial 变成通用 NLU 输入，不得改变 Gemma 缓存、功能 C、工具动作或
handover 的边界。

## 契约

新增 `SpeechRecognitionFinalOrigin`：

- `systemFinal`：Apple 返回非空 final。
- `terminalPartialRecovery`：Apple 返回空 terminal，但服务保留了端点前最后一个稳定
  partial，并将其作为候选交给 ViewModel 做第二层规则审查。

`SpeechRecognitionFinal` 增加 `origin`，默认值为 `systemFinal`，保持现有调用方兼容。

新增纯规则 `TerminalPartialRecoveryPolicy`。输入为候选文本已经得到的
`ResolvedIntent` 和当前 `AgentStage`，输出允许或带原因拒绝。只有以下条件全部满足时
允许：

- `intent != nil`；
- `needsClarification == false`；
- `escalated == false`；
- 解析来源是原始确定性 regex、normalized regex、stage answer 或规则流程 fast path；
- escalation reason 表明确定性命中，而不是 regex miss、ambiguous、low confidence、
  uncertain 或 nonassertive guard；
- 意图在当前 stage 本来就能产生确定性事实、固定回答或流程推进。

明确拒绝 `phoneticFuzzy`、`breathingNlu`、`gemmaNlu`、无意图、疑问式事实、模糊语句
和需要确认的候选。

## 数据流

1. `SpeechRecognizerService` 保存最后一个非空 partial 和它最后一次变化的单调时钟。
2. 自动端点仍由 `SpeechEndpointDetector` 在 partial 至少 1000ms 未变化后触发。
3. 非空系统 final 沿用现有路径。
4. 空系统 terminal 且存在稳定 partial 时，发布 origin 为
   `terminalPartialRecovery` 的 `SpeechRecognitionFinal`；没有候选时仍发布可恢复失败。
5. `LiveSessionViewModel` 只解析一次候选，然后先运行
   `TerminalPartialRecoveryPolicy`。
6. policy 允许后，候选继续经过现有 `AsrFinalGate` 和正常确定性提交路径。
7. policy 拒绝后，产生现有 L3 安全澄清并确认当前 speech turn；不得调用 NLU 或功能 C。

## 安全边界

- 恢复候选不会进入同步或后台 Gemma NLU。
- 恢复候选不会写 NLU 缓存。
- 恢复候选首版不会触发功能 C；开放问答必须等待可靠的非空系统 final。
- 每个 turnID 最多产生一次 reducer 输入。
- stage 变化、TTS 接管、UI tap、电话 sheet、后台或主动关闭仍会作废候选。
- 恢复后的文本仍受自听 gate 和 4 秒重复去重保护。
- 空 partial、未达到端点稳定期和系统未终止的 partial 永远不能提交。

## 诊断

Debug/runtime log 增加：

- `terminal_empty`；
- `terminal_recovery_candidate`，含 turnID、文本长度和稳定时间；
- `terminal_recovery_accepted`，含 stage、intent 和确定性来源；
- `terminal_recovery_rejected`，含稳定拒绝原因；
- `terminal_recovery_no_candidate`。

这些内容只进入 UI diagnostic log/Debug console，不进入事实、持久化或临床交接。

## 测试与验收

- 纯规则测试覆盖允许的 raw regex、normalized regex、stage answer、flow fast path。
- 纯规则测试覆盖无意图、needs clarification、escalated、phonetic、Gemma、模糊和
  nonassertive 拒绝。
- ViewModel fake recognizer 测试证明 `现场安全` 的恢复候选推进 S1→S2。
- ViewModel 测试证明模糊恢复候选只澄清，不调用 NLU、功能 C 或 reducer fact。
- 重复恢复候选同一 turnID 只确认、只提交一次。
- 真机验收至少覆盖 `现场安全`、`没有反应`、`没有正常呼吸` 和一个模糊句。
- Gemma `signal 9` 作为独立问题处理，不与本修复捆绑。
