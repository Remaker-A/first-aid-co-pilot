# iOS CPR 多机位姿态识别迁移与优化设计

**状态：** 已获产品方向确认，等待文档审阅后实施

**目标设备：** iPhone 15 Pro 及更新机型，iOS 17+
**范围：** 将 Android CPR 视觉识别的“真实姿态输入 + 可靠性门控 + 可视叠层”能力完整迁移并强化到 iOS；不改变急救状态机、语音和医疗规则的权威边界。

## 1. 已确认的产品决策

应用提供手动选择的相机模式，默认选择“支架固定”。选择在本次相机会话内生效，不由系统自动猜测机位。

| 模式 | 使用场景 | 视觉目标 | 输出 |
|---|---|---|---|
| `fixedStand` | 手机固定于支架，单一施救者实施 CPR | 稳定追踪一名施救者 | 按压频率、手位、手臂伸直、可用性与骨架叠层 |
| `bystanderHandheld` | 第二人手持手机，画面中包含施救者和患者，可能还有旁观者 | 从多名候选中稳定锁定正在按压的施救者 | 与固定模式相同的实时 CPR 纠正；目标不可靠时静默而非猜测 |

第二人手持模式不是录像或事后分析功能，必须实时向施救者输出 CPR 纠正。单目视频不估计按压深度，不诊断患者病情，也不把视觉结果用于自动启动 CPR。

## 2. 方案选择

统一采用 Apple Vision 2D `VNDetectHumanBodyPoseRequest`，不在本期将 Android 的 MediaPipe 模型打包进 iOS，也不在固定机位引入单目标 3D 姿态的第二套数学链路。

理由如下：

- 2D 请求提供多个人体候选，适合手持场景下选择施救者；当前实现错误地直接读取 `request.results?.first`，因此候选身份并不稳定。
- Apple 的 3D 姿态请求只针对画面中最显著的人返回一个观察结果，无法安全解决“施救者 + 患者 + 旁观者”的选择问题。
- 当前 `FirstAidVisionMath` 已经对 2D 关键点实现了频率、手位、手臂角度、可见性、稳定度和可靠性规则；延续该契约能保持 iOS、Android、Node 规则输入的兼容性。

## 3. 组件边界

### 3.1 纯业务/数学层：`FirstAidLiveCore` 与 `FirstAidVisionMath`

新增可测试、无 Vision/AVFoundation 依赖的类型：

- `CprCameraMode`：`fixedStand`、`bystanderHandheld`。
- `PoseCandidate`：一个候选人的八个 CPR 关节、候选锚点、肩宽、覆盖率、平均置信度和采样时间。
- `RescuerTargetSelector`：状态机。输入一帧候选人，输出“未锁定 / 锁定的施救者 / 暂时保持 / 已丢失”。不持有图像或 Vision 类型。
- `RescuerRelativeFrameNormalizer`：只在手持模式下将锁定施救者的关键点转换到其自身躯干坐标。输出仍是 `PoseFrame`，但平移和缩放随施救者躯干消除，以免相机横移、距离变化被误判为按压动作或不稳定机位。
- `CprPosePipelineDiagnostics`：采集、推理、选择、追踪与展示的延迟；候选数；锁定状态；拒绝原因；当前模式。诊断结构不能包含图像、原始视频帧或个人身份数据。

`CprMetricsTracker` 保留其既有的输出字段和 JS parity 契约。固定机位继续输入原始、未归一化的 `PoseFrame`。手持机位输入已锁定施救者的躯干相对帧，确保手腕周期和手位判定跟随施救者，而不是跟随手持相机的移动。

### 3.2 iOS 平台层：`FirstAidLiveUI`

`CprPoseCamera` 继续只负责授权、`AVCaptureSession` 和预览会话；`PoseProcessor` 扩展为专属的后台串行处理器，负责：

1. 从 `CMSampleBuffer` 读取单调的 presentation timestamp；
2. 复用一个串行的 Vision sequence request handler 与 body-pose request；
3. 将每个 `VNHumanBodyPoseObservation` 映射为 `PoseCandidate`；
4. 调用纯 `RescuerTargetSelector` 和必要的手持归一化器；
5. 对选中施救者的每一帧运行 `CprMetricsTracker` 和既有语义的 `CprQualityGate`；
6. 仅将 `CprPosePipelineUpdate` 调度回主线程：最多 5 Hz 的展示快照、经 2 Hz 质量门控后的 reducer 候选、选中目标的叠层快照和诊断摘要。

采集队列与推理队列之间使用一个有界“最新帧邮箱”：推理在途时，采集端只保留最新的 `CVPixelBuffer` 和 presentation timestamp，并立即释放被替代的待处理帧。推理完成后只消费该最新帧，因此任何时刻最多是一帧推理加一帧待处理帧。`AVCaptureVideoDataOutput.alwaysDiscardsLateVideoFrames` 同时保持开启，进一步阻止输入端堆积。主线程不得运行 Vision、候选关联、姿态数学或逐帧质量门控。

处于锁定状态时，下一帧 Vision 请求使用选中施救者边界框外扩后的 `regionOfInterest`；连续两帧在 ROI 内找不到可信目标时，立即退回全画面搜索。这样既减少推理区域、减少误选患者，又不会因手持构图变化永久丢失施救者。

### 3.3 会话与界面层

`LiveSessionViewModel` 不再直接拥有逐帧 `CprMetricsTracker` 或 `CprQualityGate`。它只接收已完成的 `CprPosePipelineUpdate`：

- 管线已按既有 `CprQualityGate` 语义以正常最多 2 Hz 的频率产生 reducer 候选，且首次读数和“开始按压”边缘事件立即送出；ViewModel 仍保留 `hasStarted`、当前阶段和 reducer 输入的安全检查；
- 已锁定目标的可视指标以最多 5 Hz 独立、合并地发布给 `CprMetricsSource`，不会重建相机预览；
- 目标未锁定、已丢失、帧过旧、覆盖不足或置信度不足时，发布明确的 `visionReady = false` 状态，并绝不生成技术纠正；
- 会话开始、恢复、相机关闭、模式切换时重置选择器、指标窗口、门控器和叠层，杜绝旧施救者或旧频率泄漏到新会话。

`VoiceDock` 的“镜头”入口改为简短的模式选择入口：首次开启显示“支架固定（默认）”和“第二人手持”；运行中再次打开该入口可安全关闭相机或切换模式。切换模式会停止并重置当前视觉会话后再启动，不把两个机位的历史数据混在同一频率窗口中。

`CoachRootView` 的预览层只绘制选中施救者的肩、肘、腕、手部中心和胸前参考线。患者、旁观者、未锁定候选和失去可靠性的目标均不绘制为 CPR 纠正对象。叠层使用预览层的 aspect-fill 坐标变换，而不是直接把归一化关键点乘以屏幕尺寸。

## 4. 施救者选择与安全规则

每个候选人的基础得分由 CPR 所需八个关节的覆盖率和平均置信度组成。跨帧关联使用躯干中心、肩宽与位置连续性，不依赖 Vision 结果数组的顺序。

手持模式另外计算“施救者运动证据”：双手腕相对于该候选人躯干的连续周期性竖向运动。该证据只用于候选选择，不能单独宣称已经开始 CPR。

选择状态机的固定参数如下：

- 在连续至少 300 ms 的可信观测中，同一候选维持最佳分数后才锁定；
- 锁定后允许 500 ms 的短暂遮挡或单帧缺失，期间保持目标但 `visionReady` 降为 false；
- 只有当前目标持续丢失超过 500 ms，或替代候选在连续 400 ms 内比当前目标高至少 0.15 的归一化可信分时才切换；
- 没有候选、候选覆盖不足、选择器未锁定、输入帧年龄超过 250 ms、质量门控失败时，输出空的测量帧，使原有指标跟踪器主动让 `visionReady` 失效，而不是保留上一帧数值；
- 固定机位的稳定度继续衡量画面锚点稳定性；手持机位的稳定度衡量锁定施救者相对坐标中的姿态可测性，因此不会仅因摄影者自然移动镜头而把正确 CPR 永久判为不可用。

## 5. 性能与精度目标

以 iPhone 15 Pro 及更新机型的真机调试构建为基准记录，而不是在实现前承诺不可验证的绝对帧率。

| 指标 | 初始验收线 | 行为 |
|---|---:|---|
| 在途 Vision 推理 | 最大 1 帧 | 新帧替代旧帧，不积压 |
| 处理后帧年龄 p95 | 不超过 250 ms | 超出即拒绝产生纠正 |
| 有效跟踪采样率中位数 | 不低于 12 Hz | 低于时保持安全未就绪状态 |
| 全屏搜索到锁定目标 | 连续可信观测 300 ms | 不能靠单帧锁定 |
| 目标短暂丢失 | 500 ms 宽限 | 不跳人，但不输出纠正 |
| 质量事件输出 | 正常最多 2 Hz | 沿用既有 `CprQualityGate` 边缘绕过规则 |

诊断面板显示 capture FPS、processed FPS、inference p50/p95、frame age p50/p95、候选数、锁定状态、ROI 使用情况、拒绝原因和模式。诊断仅用于本机调试和测试，不进入患者交接报告。

## 6. 测试策略

所有新规则先以 Swift Testing 测试表达并观察失败，再写最小实现。

### 纯单元测试

- `RescuerTargetSelectorTests`：单救援者锁定、候选数组顺序变化、患者更靠近镜头、旁观者短暂进入、短暂遮挡、持续丢失、显著更优候选、安全重选。
- `RescuerRelativeFrameNormalizerTests`：相机平移/缩放不改变施救者相对手位与腕部周期；关键点缺失或退化肩宽时返回不可测帧。
- `CprMetricsTracker` 扩展测试：固定模式保持现有 JS fixture parity；手持归一化流仍识别 100–120 BPM，且不会把相机横移识别为按压。
- `CprPosePipelineCadenceTests`：最新帧优先、帧过期拒绝、进入/退出目标锁定时旧指标清除、2 Hz reducer 门控与开始按压边缘不回归。

### 集成与界面测试

- ViewModel 测试：模式切换会重置视觉状态；未锁定/失锁不产生 reducer CPR 质量事件；锁定的可信帧继续驱动原有纠正链路。
- SwiftUI 测试：相机入口默认显示固定支架模式；手持模式标签可见；仅渲染选择器已锁定的叠层快照。
- 现有 `FirstAidVisionMathTests` 的 JS parity、`FirstAidLiveCoreTests`、`FirstAidLiveUITests` 必须保持通过。

### 真机验收

在 iPhone 15 Pro 或更新设备上，以支架固定、第二人手持、短暂遮挡、旁观者进入、施救者/患者大小反转、弱光和轻微抖动分别录制诊断数据。验收应确认：系统不对患者发出施救者纠正；候选不因一次帧错位来回切换；帧年龄和有效采样率满足第 5 节门槛；无法可靠跟踪时明确显示重新定位而不提供虚假质量结论。

## 7. 兼容性、隐私与回滚

- iOS 最低版本维持 17.0；不新增云端模型、网络调用或原始视频上传。
- 继续只使用后置相机；本期不支持前置镜像作为 CPR 主测量路径。
- `cpr_quality` 已有字段的含义和空值语义保持不变；新增诊断/模式元数据不参与临床状态机决定。
- 如果新选择器未锁定，回退行为是安全的“无视觉纠正”，不是重新采用 `results.first`。
- 代码以独立的纯选择器、归一化器、平台管线和 UI 叠层拆分；如需回滚手持模式，可禁用该模式而不影响既有固定机位的指标数学。
