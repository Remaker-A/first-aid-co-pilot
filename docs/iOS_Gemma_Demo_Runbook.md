# iOS GemmaDemo 比赛演示与验收

## 1. 能力边界

`GemmaDemo` 展示的是一个被规则编排的端侧副驾驶，不是让模型接管急救：

- 规则状态机唯一决定 stage、CPR/AED 流程、工具和主动提示时机。
- Gemma 只做四件事：阶段闭集理解、规则首答后的补充、已批准 cue 的自然化、确定性报告的口头叙述。
- Gemma 不能诊断、生成工具调用、修改 stage、覆盖确定性纠错或新增交接数字。
- 任何模型失败都回到既有规则内容；确定性报告永远先显示且不被模型改写。

## 2. 构建方式

普通 Debug/Release 的 Gemma 功能默认全关。比赛版通过 build setting 写入 `GemmaDemoEnabled=YES`，安装后从桌面图标打开仍然全开：

```bash
xcodebuild -project ios/FirstAidCopilotApp/FirstAidCopilotApp.xcodeproj \
  -scheme FirstAidCopilotApp \
  -configuration GemmaDemo \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

真机安装：从 `xcrun devicectl list devices` 获取目标 iPhone 的标识，然后设置本机签名团队和设备。下文真机命令沿用这两个环境变量：

```bash
export DEVICE_ID="你的设备标识" DEVELOPMENT_TEAM="你的签名团队 ID"
GEMMA_DEMO=1 \
  scripts/ios/Run-FirstAidCopilotAppOnDevice.sh
```

若首次设备尚无模型，同时设置 `GEMMA_MODEL_FILE=/absolute/path/gemma-4-E2B-it.litertlm`。模型预热失败不会挡住 UI；顶部 badge 会显示“规则模式”，诊断页保留真实原因。

## 3. 固定主演示脚本

演示时不要临时换词。下列前四句由 `DemoScriptContractTests` 保证确定性层 miss，并由共享 corpus 钉住模型期望标签。

| 环节 | 固定输入/动作 | 屏幕和诊断证据 |
| --- | --- | --- |
| S2 | “我已经拍肩叫过他了，整个人还是毫无动静” | `patient_unresponsive / direct`，当前回合推进 |
| S3 | “盯着胸口看了十秒，完全看不到规律起伏” | `no_normal_breathing / direct` |
| S5 | “和120那边已经保持通话了” | `emergency_called / confirm`，出现确认卡，确认后推进 |
| S6 | “双手都摆到胸口中间了，可以照着节拍来了” | `continue_cpr / direct` |
| S7 问答 | “他为什么会突然倒下？” | 规则首答先出现，状态显示“Gemma 本地补充中”，随后只加一句 |
| S7 陪伴 | 维持按压到 AED 提醒窗口 | 规则定时，输出带轻量 `Gemma · 本地` 标识；失败仍说固定模板 |
| S9 | 点击“急救员到达”并打开报告 | 确定性报告立即出现；合法叙述异步出现在“Gemma 口头交接” |
| 结束 | 长按顶部状态栏一秒 | 查看模型、backend、预热、thermal、四类 seam、延迟、guard 和累计计数 |

顶部 badge 的瞬时状态为“理解中/补充中”，4 秒后恢复“已就绪”；它只说明本地模型活动，不替换临床主指令。

## 4. 自动演示与模型语料

完整 S1→S9 自检（Demo 配置会自动使用上述固定脚本，并等待主动 cue 和交接叙述）：

```bash
GEMMA_DEMO=1 SELF_TEST=1 \
  scripts/ios/Run-FirstAidCopilotAppOnDevice.sh
```

七阶段 140 条中文口语 suite：

```bash
scripts/ios/Run-GemmaStageNluSuite.sh \
  > gemma-stage-nlu-results.ndjson
```

每条 NDJSON 包含输入、阶段、期望/实际标签、disposition、latency、thermal、outcome 和 guard reason；末行给出 accuracy、confirm 和 none 统计。语料源是 `knowledge/gemma_stage_nlu_corpus.json`，每阶段至少 20 条，覆盖正向、none、疑问误当事实、否定动作、自我修正、转述和跨阶段干扰。

## 5. 现场验收口径

- 总标签准确率 ≥85%；confirm 类精确率 ≥90%；none/跨阶段拒绝率 ≥90%。
- 未确认的 confirm 写入状态次数为 0；成人/儿童判断、未知 intent、诊断和工具写回次数为 0。
- iPhone 15 Pro、飞行模式、nominal/fair：Demo NLU/Open Q p95 ≤1200ms，主动润色 ≤1500ms，交接 ≤8000ms，S7/S8 同步等待 0ms。
- 连续两轮不重启、不重复加载模型；无重复 TTS、过期候选、stale-stage 写回或 `session already exists`。
- 真机性能与两轮完整演示必须在有目标 iPhone 和本地模型时完成；macOS 单测和 generic iOS build 不能替代这项记录。
