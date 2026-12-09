# iOS UI 移植规范 — First Aid Copilot

> **目标**：3 天内把 iOS 现有的「单列滚动调试屏」替换为 Android 已验证的三注意力模式救援屏。
> **基调已定**：以 `android/app/src/main/java/com/firstaid/copilot/live/ui/` 为唯一视觉真源，只在明确划算处优化。
> **代码根**：`ios/Packages/FirstAidLive/Sources/FirstAidLiveUI/`

---

## 1. 现状差距总览

| 维度 | Android 有 | iOS 现有 | 动作 |
|---|---|---|---|
| 设计令牌 | `FirstAidColors` / `FirstAidDimens` / `FirstAidType` | 零令牌，`.red/.orange/.secondary` + 三种圆角(10/12/14) | 新建 `FADesign` — **P0** |
| 屏幕结构 | 全屏 `Box` 分层，**不滚动** | `ScrollView` + `VStack(spacing:20)` 六段 | 重写 `CoachRootView` — **P0** |
| 注意力模式 | Coach / EyesOff / Glanceable 三套 body | 无 | 端口 + 补 2 字段 — **P0** |
| 阶段进度 | `StageProgressRail` 9 段中文 | `Text(stage.rawValue)` → 屏上显示 `S7_CPR_LOOP` | 端口 — **P0** |
| 按压指标 | 位置 / 频率 / 质量 三格 | 仅 `Text("按压质量 60")` 一行蓝字 | **管线断了**，见 §5.3 — **P0** |
| 纠正提示 | `CprCorrectionHint` + 方向箭头 | 无 | 端口 — **P0** |
| 节拍器 | `BeatPulse` 自建 transition，与触感异源会漂移 | `MetronomeBeatView` 与 `LiveHapticSink.onTick` **同源** | **iOS 更优，不动** |
| 相机 | 可拖拽 PiP（能拖出屏幕且不可恢复） | 固定 108×144 内嵌，无覆盖层 | 改全屏铺底 — **P0** |
| 息屏 | 无 `KEEP_SCREEN_ON`，按压中会锁屏 | `isIdleTimerDisabled = true` | **iOS 更优，保留** |
| 交接报告 | 「保存到本地」与「关闭」是同一段代码（静默丢数据） | `ShareLink` + 双 tab + 真 `HandoverJson` | **iOS 更优**，加 `.fileExporter` — P1 |
| 无障碍 | 全量 `clearAndSetSemantics` + `liveRegion` | 仅 `MetronomeBeatView.accessibilityHidden` | 端口 — P1 |
| 演示假数据 | S7 无真信号时用 850ms ticker **编造**手位/频率并触发红色纠正 | 无 | **不移植**（见 §6 A1） |

---

## 2. 设计令牌

### 2.1 为何不取 `android_nav/cpr_new` 的 `CoachPalette`

`cpr_new` 的 `EmergencyPalette` 注释写得漂亮（「红色克制使用，避免整屏报警感加重施救者焦虑」），但实现是回退：

1. **没有字号体系** —— 全是内联 `.sp` 字面量，无 `FirstAidType`。移植它 = 移植 40 个魔法数字。
2. **触控尺寸低于底线** —— 紧急行按钮 36dp、输入按钮 48dp，都低于 Apple 44pt；v1 的 `MinTouch 56dp` / `PrimaryControlHeight 76dp` 注释里明写「为发抖的手」。
3. **绿底白字 3.30:1 不过 AA**；v1 的 `OnAccent #080D14` on `Progress #34C77B` = 8.91:1。这个决定 v1 做过，`cpr_new` 丢了。
4. **全部无障碍语义丢失**，v1 是系统性的。

**只吸收 `cpr_new` 的三条产品判断**（不吸收其实现）：全屏相机、常驻「拨打 120」逃生口、质量分带语义词。

### 2.2 `DesignSystem/FADesign.swift`（新建）

```swift
#if os(iOS)
import SwiftUI

/// 全应用暗色单一配色，逐值对齐 `FirstAidColors.kt`。
///
/// 刻意不使用 SwiftUI 语义色：半透明填充叠在系统背景上会在浅色模式失去对比，
/// 且救援屏必须与 Android 同源。根视图强制 `.preferredColorScheme(.dark)`。
public enum FAColor {
    // 表面
    public static let background     = Color(hex: 0x080D14)
    public static let surface        = Color(hex: 0x111A27)
    public static let surfaceVariant = Color(hex: 0x1D2736)
    public static let cardStroke     = Color(hex: 0x334155)

    // 遮罩：scrim 压相机保证文字可读，scrimSoft 用于次要面板
    public static let scrim     = Color(hex: 0x080D14, alpha: 0.90)
    public static let scrimSoft = Color(hex: 0x0F172A, alpha: 0.60)

    // 语义状态色 —— 表状态，不做装饰
    public static let critical = Color(hex: 0xFF4D55)
    public static let progress = Color(hex: 0x34C77B)
    public static let warning  = Color(hex: 0xFFB02E)
    public static let info     = Color(hex: 0x60A5FA)

    // 文本
    public static let textPrimary   = Color(hex: 0xF8FAFC)   // 18.6:1
    public static let textSecondary = Color(hex: 0xD7DEE8)
    public static let textTertiary  = Color(hex: 0x8A99AD)
    /// 饱和填充上的深色墨。绿底必须用它，绝不用白字。
    public static let onAccent      = Color(hex: 0x080D14)

    /// `UiSink` 的 banner 字符串 → 语义色。
    public static func banner(_ raw: String) -> Color {
        switch raw {
        case "alert":   return critical
        case "warning": return warning
        case "muted":   return textTertiary
        default:        return info
        }
    }

    /// `visual_overlay.mode` → 环境层色相，对齐 `CprCoachOverlay` 的六个 hue。
    ///
    /// 放在 UI 层而非 `FirstAidLiveCore`：`Color` 是 SwiftUI 类型，
    /// Core 必须保持可在 macOS 上 `swift test` 的纯逻辑。
    public static func overlay(_ mode: String?) -> Color {
        switch CoachPresentation.normalizeOverlayMode(mode) {
        case "hand_position_feedback": return Color(hex: 0xFBBF24)
        case "rate_feedback":          return Color(hex: 0x38BDF8)
        case "arm_posture_feedback":   return Color(hex: 0xF97316)
        case "aed_assistance":         return Color(hex: 0x22C55E)
        case "rescuer_assistance":     return Color(hex: 0xA78BFA)
        default:                       return Color(hex: 0x34D399)
        }
    }
}

public enum FASpace {
    public static let screen:  CGFloat = 22   // ScreenPadding
    public static let section: CGFloat = 18   // SectionGap
    public static let item:    CGFloat = 12   // ItemGap
    public static let tight:   CGFloat = 8    // TightGap
}

public enum FARadius {
    public static let card:   CGFloat = 30
    public static let chip:   CGFloat = 24
    public static let button: CGFloat = 22
}

public enum FASize {
    /// 触控底线。dp→pt 按 1:1 采纳；56 > Apple 的 44pt，刻意保留余量。
    public static let minTouch:       CGFloat = 56
    public static let primaryControl: CGFloat = 76
    public static let railBar:        CGFloat = 8
}

// MARK: - 字号

/// Android 的 sp 随系统字号缩放，iOS 的 `.system(size:)` 不会。
/// 用 `@ScaledMetric` 把 6 级 scale 接上 Dynamic Type，并统一给出行距。
public struct FATextStyle: ViewModifier {
    private let weight: Font.Weight
    private let lineHeight: CGFloat
    @ScaledMetric private var size: CGFloat

    init(size: CGFloat, weight: Font.Weight, lineHeight: CGFloat, relativeTo: Font.TextStyle) {
        self.weight = weight
        self.lineHeight = lineHeight
        self._size = ScaledMetric(wrappedValue: size, relativeTo: relativeTo)
    }

    public func body(content: Content) -> some View {
        content
            .font(.system(size: size, weight: weight))
            .lineSpacing(max(0, lineHeight - size))
    }
}

public extension View {
    /// 62/68 Black —— EyesOff 主指令与入口品牌标题，仅此两处。
    func faDisplayHero() -> some View { modifier(FATextStyle(size: 62, weight: .black,    lineHeight: 68, relativeTo: .largeTitle)) }
    /// 34/42 ExtraBold —— Coach / Glanceable 主指令、纠正卡告警态。
    func faHeadline()    -> some View { modifier(FATextStyle(size: 34, weight: .heavy,    lineHeight: 42, relativeTo: .title)) }
    /// 23/30 SemiBold —— 卡片标题、按钮文字、纠正卡平静态。
    func faTitle()       -> some View { modifier(FATextStyle(size: 23, weight: .semibold, lineHeight: 30, relativeTo: .title3)) }
    /// 17/26 Regular —— 正文、次要指令。
    func faBody()        -> some View { modifier(FATextStyle(size: 17, weight: .regular,  lineHeight: 26, relativeTo: .body)) }
    /// 12/16 SemiBold —— 标签、chip、指标格标题。
    func faLabel()       -> some View { modifier(FATextStyle(size: 12, weight: .semibold, lineHeight: 16, relativeTo: .caption)) }
    /// 46/52 Black —— 大数字（倒计时秒数、按压计数）。
    func faMetric()      -> some View { modifier(FATextStyle(size: 46, weight: .black,    lineHeight: 52, relativeTo: .largeTitle)) }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >>  8) & 0xFF) / 255,
            blue:  Double( hex        & 0xFF) / 255,
            opacity: alpha
        )
    }
}
#endif
```

### 2.3 对 Android 令牌的两处刻意偏离

| 偏离 | 原因 |
|---|---|
| 所有卡片加 **1pt `cardStroke` 描边**；纠正卡改用 **2pt 语义色描边**表达升级 | 实测 `Scrim` 对 `background` 的对比度是 **1.00:1**、`ScrimSoft` 是 **1.05:1**。Android 的纠正卡靠 `ScrimSoft → Scrim` 切换表达「平静 → 告警」——这个通道在视觉上**物理不存在**。改由描边颜色（progress → warning → critical）承载。 |
| 进度轨未激活段加 1pt 描边 | `surfaceVariant` 对底 1.29:1，日光下不可见，救援者只看到几根绿条而不知分母。 |

---

## 3. 屏幕结构

`Coach/CoachRootView.swift`（新建，替代 `LiveCoachView` 成为入口）

> `LiveCoachView.swift` 移植完成后**整个删除**。它的 `HandoverReportSheet` 先迁到独立文件。
> `SinkDemoView` 不依赖它（它驱动的是 `DispatchViewModel` + `DemoActionCatalog`），可独立保留。

```swift
public struct CoachRootView: View {
    @ObservedObject var viewModel: LiveSessionViewModel
    @ObservedObject var metrics: CprMetricsSource
    @State private var showingReport = false
    @State private var inputExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var mode: AttentionMode {
        CoachPresentation.attentionMode(
            stage: viewModel.ui.stage,
            overlayMode: viewModel.ui.visualOverlayMode
        )
    }
    private var flowStarted: Bool { viewModel.ui.stage != .s0Init }

    public var body: some View {
        ZStack {
            FAColor.background.ignoresSafeArea()

            // 1) 相机全屏铺底。注意 `isCprStage` 覆盖 S4–S8（不是 S6/S7）。
            if viewModel.cameraRunning, viewModel.ui.stage.isCprStage, let cam = viewModel.camera {
                CameraStageLayer(session: cam.session).ignoresSafeArea()
            }

            // 2) 环境呼吸层。EyesOff 抑制（见 §6 A6）、Reduce Motion 抑制、未开始抑制。
            if flowStarted, mode != .eyesOff, !reduceMotion {
                CoachAmbienceCanvas(
                    tint: FAColor.overlay(viewModel.ui.visualOverlayMode),
                    arrow: viewModel.ui.correctionArrow,
                    showsSweep: CoachPresentation.showsRateSweep(viewModel.ui.visualOverlayMode)
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            // 3) 主体四选一
            Group {
                if !flowStarted {
                    EntryBody(onStart: viewModel.start)
                } else {
                    switch mode {
                    case .coach:      CoachBody(vm: viewModel)
                    case .eyesOff:    EyesOffBody(vm: viewModel, metrics: metrics)
                    case .glanceable: GlanceableBody(vm: viewModel)
                    }
                }
            }
            .padding(.horizontal, FASpace.screen)
        }
        // 4) 浮动 chrome 用 safeAreaInset，不用 Android 那个硬编码的 132dp 天沟。
        //    系统自动把高度传播进内容内边距，输入框展开变高也永不压住指令。
        .safeAreaInset(edge: .top, spacing: FASpace.item) {
            if flowStarted { CoachTopBar(vm: viewModel, metrics: metrics) }
        }
        .safeAreaInset(edge: .bottom, spacing: FASpace.item) {
            VoiceDock(vm: viewModel, inputExpanded: $inputExpanded)
        }
        // 5) 错误挂最外层 overlay，与内容 ZStack 的声明顺序脱钩。
        .overlay(alignment: .top) { ErrorBannerHost(vm: viewModel) }
        .preferredColorScheme(.dark)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            ScreenBrightness.restore()
        }
        .onChange(of: viewModel.ui.stage) { _, new in ScreenBrightness.apply(for: new) }
        .alert(
            CoachPresentation.toolTitle(viewModel.pendingToolDetail?.type ?? ""),
            isPresented: genericToolBinding
        ) {
            Button("确认") { viewModel.confirmPendingTool() }
            Button("取消", role: .cancel) { viewModel.pendingToolDetail = nil }
        } message: {
            Text(toolDetailMessage)
        }
        .sheet(item: emergencyCallBinding) { tool in
            EmergencyCallSheet(briefing: tool.briefing, demoDetail: tool.detail) {
                viewModel.pendingToolDetail = nil
            }
        }
        .sheet(item: reportBinding) { HandoverReportSheet(report: $0) }
    }
}
```

### 三个注意力模式主体

```swift
// Coach —— 评估 / 呼叫 / 准备阶段
struct CoachBody: View {
    var body: some View {
        VStack(spacing: FASpace.section) {
            InstructionSlot(text: vm.ui.mainText, style: .headline)
            Spacer(minLength: 0)
            if vm.ui.stage == .s3CheckBreathing {
                BreathingCountdownRing(secondsTotal: 10, resetKey: vm.ui.stage)
            }
            Spacer(minLength: 0)
            ResponseStrip(text: vm.secondaryOrTags, speaking: vm.isSpeaking)
        }
    }
}

// EyesOff —— S7 + CPR 类 overlay。手在胸口，眼在患者。
struct EyesOffBody: View {
    var body: some View {
        VStack(spacing: FASpace.section) {
            InstructionSlot(text: vm.ui.mainText, style: .displayHero)
            if let bpm = vm.ui.metronomeBpm {
                MetronomeBeatView(source: vm.metronome, bpm: bpm)   // 复用，唯一节拍源
            }
            CprQualityReadout(metrics: metrics.metrics, stage: vm.ui.stage)
            CprCorrectionHint(metrics: metrics.metrics)             // 无真信号 → 整体不渲染
        }
    }
}

// Glanceable —— S8 或 rescuer/aed overlay。底部贴合拇指区。
struct GlanceableBody: View {
    var body: some View {
        VStack(spacing: FASpace.section) {
            Spacer(minLength: 0)
            InstructionSlot(text: vm.ui.mainText, style: .headline)
            if vm.isAedAssistance { AedChecklistCard() }
            ResponseStrip(text: vm.secondaryOrTags, speaking: vm.isSpeaking)
        }
    }
}
```

**布局硬约束**：三个模式的 `InstructionSlot` 用**相同的固定 frame 与居中对齐**。Android 里 Coach 左对齐、另两个居中，且 `SpaceBetween` 会让指令随数据到达上下滑动 —— 救援者每次抬眼都要重新定位目标。iOS 统一居中 + 固定槽位 + `minHeight` 占位。

---

## 4. 组件清单

路径前缀 `ios/Packages/FirstAidLive/Sources/`。

### 纯逻辑（`FirstAidLiveCore/`，macOS 可 `swift test`）

| 组件 | 文件 | 数据输入 | 优先级 | 量 |
|---|---|---|---|---|
| `AttentionMode` + `CoachPresentation` | `CoachPresentation.swift` | `AgentStage`, overlayMode | P0 | S |
| `CprLiveMetrics` | `CprLiveMetrics.swift` | `CprQuality` | P0 | S |

### 设计系统 / chrome（`FirstAidLiveUI/`）

| 组件 | 文件 | 视觉规格 | 优先级 | 量 |
|---|---|---|---|---|
| `FAColor/FASpace/FARadius/FASize/FATextStyle` | `DesignSystem/FADesign.swift` | §2.2 | P0 | S |
| `CoachTopBar` | `Coach/CoachTopBar.swift` | `VStack(8)`：Row(感知 chip + Spacer + 阶段词 `faLabel` + `ElapsedTimeLabel`)，下方 `StageProgressRail` | P0 | S |
| `StageProgressRail` | `Coach/StageProgressRail.swift` | 9 段 `HStack(spacing:4)`；每段 8pt 高 `Capsule` + `faLabel` 中文；已过=`progress`，未过=`surfaceVariant` **+1pt 描边**；当前段标签加粗 | P0 | S |
| `SourceBadgeChip` | `Coach/StatusChips.swift` | 胶囊：8pt 圆点 + `faLabel`，accent@18% 底 + 1pt accent@50% 描边 | P0 | S |
| `ErrorBannerHost` | `Coach/ErrorBannerHost.swift` | `critical@18%` 底 + 1pt `critical` 描边 + `chip` 圆角；8pt 红点 + `faBody`（2 行）+ 56pt 关闭命中区 | P0 | S |
| `ElapsedTimeLabel` | `Coach/ElapsedTimeLabel.swift` | `Text(since, style: .timer).monospacedDigit()` — 系统驱动，不触发 SwiftUI 重求值 | P1 | S |

### 主体

| 组件 | 文件 | 视觉规格 | 优先级 | 量 |
|---|---|---|---|---|
| `EntryBody` | `Coach/EntryBody.swift` | 居中：`faDisplayHero` 品牌名 + `faBody` 说明 + `PrimaryActionButton("开始急救")` | P0 | S |
| `InstructionSlot` | `Coach/InstructionSlot.swift` | 三档字号；`lineLimit(3)` + `minimumScaleFactor(0.6)`（**先缩后截**，绝不中途截断临床指令）；固定 `frame(minHeight:)` | P0 | S |
| `CoachBody`/`EyesOffBody`/`GlanceableBody` | `Coach/CoachBodies.swift` | §3 | P0 | M |
| `ResponseStrip` | `Coach/ResponseStrip.swift` | `scrim` 底 + `card` 圆角 + 1pt 描边；`faBody` 3 行；说话时前置 `SpeakingIndicator`（绿点 alpha 0.35↔1.0 / 650ms） | P0 | S |
| `CprQualityReadout` | `Coach/CprQualityReadout.swift` | `scrimSoft` 底 + `card` 圆角 + 1pt 描边；三等分格：位置 / 频率(`次/分`，下方标目标带 `100–120`) / 质量(`%` + 语义词 好·稳·调) | P0 | M |
| `CprCorrectionHint` | `Coach/CprCorrectionHint.swift` | `HStack`：`HintGlyph`(平静 56pt / 告警 76pt) + 文字(平静 `faTitle` / 告警 `faHeadline`)；**底色恒为 `scrimSoft`，升级靠 2pt 描边换色** | P0 | M |
| `HintGlyph` | 同上 | `Canvas`：十字准星圆环 + 方向箭头；**良好=实心点，待纠正=空心环**（形状通道，供色盲） | P0 | S |
| `CameraStageLayer` | `Coach/CameraStageLayer.swift` | 复用 `CameraPreviewView`；`.ignoresSafeArea()` + 上下 `LinearGradient` 到 `scrim` 保文字可读 | P0 | S |
| `CameraPermissionPrompt` | `Coach/CameraStageLayer.swift` | 未授权时的「开启摄像头」卡片，`surface` 底 + `PrimaryActionButton` | **P0** | S |
| `CoachAmbienceCanvas` | `Coach/CoachAmbienceCanvas.swift` | `Canvas` 全屏；中心 (w/2, h·0.43)，`baseRadius = min·0.12`；三层同心 + rate 类加 270° 扫弧；脉冲 0.78↔1.22 / 545ms autoreverse | P1 | M |
| `BreathingCountdownRing` | `Coach/BreathingCountdownRing.swift` | 190pt 方框；`Circle().trim` 8pt 圆头描边；色 lerp 绿→琥珀→红（阈值 0.5）；中心 `faMetric` 秒数；`.animation(.linear(duration:1))` **平滑扫过**（Android 是 36° 跳变） | P1 | S |
| `AedChecklistCard` | `Coach/AedChecklistCard.swift` | `surface` 底 + `card` 圆角；6 行**扁平清单**（不做三态，见 §6 A2）；`不要触碰` 子串恒为 `critical` 加粗 | P1 | S |

### 底部坞

| 组件 | 文件 | 视觉规格 | 优先级 | 量 |
|---|---|---|---|---|
| `VoiceDock` | `Coach/VoiceDock.swift` | `scrim` 底 + `card` 圆角 + 1pt 描边。折叠行：语音按钮 `weight(1)`×76pt（未开始=`progress`「开始急救」/ 聆听中=`critical`「停止聆听」/ 其他=`info`「开启语音」）+ `VoiceLevelDot` + **「镜头」chip** + 「输入」chip。展开行：`TextField` + 发送 + 收起 | P0 | M |
| `PrimaryActionButton` | `Coach/PrimaryActionButton.swift` | 满宽 × 76pt，`button` 圆角，`progress` 底 + **`onAccent` 深墨**（绝不白字） | P0 | S |
| `EmergencyEscapeRow` | `Coach/EmergencyEscapeRow.swift` | 「拨打 120」`critical@28%`+描边、「急救员到达」slate；均 ≥56pt；后者用 `LongPressGesture(minimumDuration:0.8)` + 环形进度，防误触 | P1 | S |
| `VoiceLevelDot` | `Coach/VoiceDock.swift` | 34pt 容器，内圆 14→24pt 随电平；说话中紫 / 聆听中绿 / 关闭灰 | P2 | S |

### 模态

| 组件 | 文件 | 改动 | 优先级 | 量 |
|---|---|---|---|---|
| `EmergencyCallSheet`（改造） | `EmergencyCallSheet.swift` | 标题反转为诚实态 + `Link(tel://120)` 满宽主按钮 + `presentationDetents([.medium,.large])` | P0 | S |
| `HandoverReportSheet`（迁出） | `Coach/HandoverReportSheet.swift` | 从 `LiveCoachView.swift` 迁出；保留双 tab + `ShareLink`；加 `.fileExporter` | P1 | S |
| `PrewarmOverlay` | `Coach/PrewarmOverlay.swift` | 对齐 Android `ModelBootstrapOverlay`：`--nlu` 下 `prewarm()` 可能阻塞数十秒，现在**零 UI** | P1 | S |
| `PoseSkeletonOverlay` | — | 需 `resizeAspectFill` 裁切补偿 + 新 `PoseFrame` 发布通道 | **P2 / 大概率不做** | M |

---

## 5. 数据补齐

### 5.1 `LiveUiState` 增 4 字段 —— 最便宜、解锁最多的一处

`UiSink.swift:44-55` **每轮都投递** `visual_overlay` / `fallback` / `fallback_reason`，而 `LiveUiState.applying` 从来不读。注意力模式、纠正箭头、兜底态三件事全卡在这一处。

```swift
public struct LiveUiState: Equatable, Sendable {
    // ... 现有 11 字段 ...

    /// `visual_overlay.mode`。`AttentionMode` 选择器的唯一输入。
    public var visualOverlayMode: String?
    /// `visual_overlay.correction_arrow`：left | right | up | down。
    public var correctionArrow: String?
    /// 本轮引擎无话可说，`UiSink` 替换成了兜底文案。
    public var isFallback: Bool
    public var fallbackReason: String?
}
```

> ⚠️ **`isFallback` 是非可选存储属性，而 `LiveUiState.swift:60-84` 是显式 `init` 不是 memberwise。**
> 必须同步给 `init` 加 `isFallback: Bool = false` 形参并赋值，否则编译报
> "return from initializer without initializing all stored properties"。
> 另三个是 optional `var`，默认 nil，可不动 init。

`applying(uiPayload:stage:)` 内新增（放在 `primaryButton` 之后）：

```swift
let overlay = payload["visual_overlay"]
next.visualOverlayMode = overlay?["mode"]?.stringValue
next.correctionArrow   = overlay?["correction_arrow"]?.stringValue
next.isFallback        = payload["fallback"]?.boolValue ?? false
next.fallbackReason    = payload["fallback_reason"]?.stringValue
```

`uiPayload == nil` 的提前返回**保持不变** —— 被节流的一轮仍保留上一条 overlay 模式。这是对的：注意力模式不该因一次静默轮而抖动。

### 5.2 `FirstAidLiveCore/CoachPresentation.swift`（新建，纯逻辑）

```swift
import FirstAidDomain

public enum AttentionMode: Equatable, Sendable { case coach, eyesOff, glanceable }

public enum CoachPresentation {

    /// 历史别名折叠：cpr_quality_feedback 与 rate_feedback 同义。
    public static func normalizeOverlayMode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return raw == "cpr_quality_feedback" ? "rate_feedback" : raw
    }

    private static let eyesOffModes: Set<String> = [
        "cpr_loop", "continue_compressions", "rate_feedback",
        "arm_posture_feedback", "hand_position_feedback",
    ]
    private static let glanceableModes: Set<String> = ["rescuer_assistance", "aed_assistance"]

    /// 顺序不可换：Glanceable 先判且不要求阶段 —— S7 中途来了 AED 必须切走。
    /// EyesOff 同时要求 S7 + 已知 CPR 模式；未知模式静默落回 Coach。
    public static func attentionMode(stage: AgentStage, overlayMode: String?) -> AttentionMode {
        let m = normalizeOverlayMode(overlayMode)
        if stage == .s8Assistance || (m.map(glanceableModes.contains) ?? false) { return .glanceable }
        if stage == .s7CprLoop, m.map(eyesOffModes.contains) ?? false { return .eyesOff }
        return .coach
    }

    public static func showsRateSweep(_ mode: String?) -> Bool {
        ["rate_feedback", "continue_compressions", "cpr_loop"]
            .contains(normalizeOverlayMode(mode) ?? "")
    }

    /// 顶栏阶段词。修掉 `LiveCoachView.swift:294` 直接吐 rawValue（屏上显示 `S7_CPR_LOOP`）。
    public static func stageLabel(_ stage: AgentStage) -> String {
        switch stage {
        case .s0Init:           return "待命"
        case .s1SceneSafe:      return "安全"
        case .s2CheckResponse:  return "反应"
        case .s3CheckBreathing: return "呼吸"
        case .s4SuspectedArrest: return "判定"
        case .s5CallEmergency:  return "呼叫"
        case .s6CprReady:       return "准备"
        case .s7CprLoop:        return "按压"
        case .s8Assistance:     return "协助"
        case .s9Handover:       return "交接"
        case .monitorResponse, .monitorBreathing: return "观察"
        }
    }

    /// 进度轨 9 段，对应 S1–S9。
    /// 顺带修掉 Android 索引 4/5 都叫「呼叫」造成的两段同名。
    public static let railLabels = ["安全","反应","呼吸","判定","呼叫","准备","按压","协助","交接"]

    /// ⚠️ 不要用 `AgentStage.ordered.firstIndex` —— `ordered` 从 `.s0Init` 起算，
    /// 而 `railLabels` 只覆盖 S1–S9。直接用 `ordered` 会整体错位一格，
    /// 且 `.s9Handover` 得到 9 → `railLabels[9]` 越界崩溃。
    ///
    /// 返回 1…9 表示 S1–S9；0 表示尚未开始；-1 表示 MONITOR_*（离轨观察）。
    public static func railIndex(_ stage: AgentStage) -> Int {
        switch stage {
        case .s0Init:            return 0
        case .s1SceneSafe:       return 1
        case .s2CheckResponse:   return 2
        case .s3CheckBreathing:  return 3
        case .s4SuspectedArrest: return 4
        case .s5CallEmergency:   return 5
        case .s6CprReady:        return 6
        case .s7CprLoop:         return 7
        case .s8Assistance:      return 8
        case .s9Handover:        return 9
        case .monitorResponse, .monitorBreathing: return -1
        }
    }

    public enum QualityTone: Equatable, Sendable { case good, steady, adjust, pending }

    /// nil = 整个读数区隐藏。S6–S8 且无分 → `.pending`（显示「检测中」，绝不显示 0）。
    public static func qualityTone(score: Double?, stage: AgentStage) -> QualityTone? {
        guard let score else {
            return (stage == .s6CprReady || stage == .s7CprLoop || stage == .s8Assistance)
                ? .pending : nil
        }
        if score >= 80 { return .good }
        if score >= 60 { return .steady }
        return .adjust
    }

    public static func toneWord(_ t: QualityTone) -> String {
        switch t {
        case .good:    return "好"
        case .steady:  return "稳"
        case .adjust:  return "调"
        case .pending: return "检测中"
        }
    }

    /// 通用工具弹窗标题。修掉把 `share_recorded_video` 原样当标题显示。
    public static func toolTitle(_ type: String) -> String {
        switch type {
        case "share_recorded_video", "share_video": return "分享录像"
        case "generate_handover_report":            return "生成交接报告"
        default:                                    return "需要确认"
        }
    }
}
```

### 5.3 打通视觉管线 —— `CprLiveMetrics` + `CprMetricsSource`

现状：`LiveSessionViewModel.swift:180` 每帧算出完整的 18 键 `CprQuality`，喂给 reducer 后**整个丢弃**。三格指标和纠正提示所需的数据一个不缺，只是没有发布通道。

`FirstAidLiveCore/CprLiveMetrics.swift`

```swift
import FirstAidVisionMath

/// `CprQuality` 中 UI 实际需要的窄投影。
/// 不透传全 18 字段是为了让 `Equatable` 比较便宜 —— 它每 200ms 触发一次视图求值。
public struct CprLiveMetrics: Equatable, Sendable {
    public var rateBpm: Double?
    public var handPosition: WireHandPosition?
    public var armStraight: Bool?
    public var totalCompressions: Int
    public var qualityScore: Int?
    public var visionReady: Bool

    public init(_ q: CprQuality) {
        rateBpm           = q.compressionRate
        handPosition      = q.handPosition
        armStraight       = q.armStraight
        totalCompressions = q.totalCompressions
        qualityScore      = q.qualityScore
        visionReady       = q.visionReady
    }
}
```

`FirstAidLiveUI/CprMetricsSource.swift`

```swift
#if os(iOS)
import FirstAidLiveCore
import FirstAidVisionMath
import SwiftUI

/// 与 `MetronomeBeatSource` 同一先例：独立的 ObservableObject，
/// 这样 5Hz 的指标更新只重算指标格，不带着相机预览一起重绘。
@MainActor
public final class CprMetricsSource: ObservableObject {
    /// 5Hz。比 reducer 的 2Hz 快（手位纠正要在手还没移开时落屏），
    /// 比相机的 30Hz 慢（SwiftUI 不需要，电池也不需要）。
    public static let publishIntervalMs: Int64 = 200

    @Published public private(set) var metrics: CprLiveMetrics?

    /// ⚠️ 必须是 `Int64?` 而不是 `Int64 = .min`。
    /// `nowMs - Int64.min` 会溢出并 trap。`CprQualityGate.swift:24,48-55`
    /// 用 `Int64?` + `guard let` 正是为了绕开这个。
    private var lastPublishedAtMs: Int64?

    public init() {}

    public func publish(_ quality: CprQuality, nowMs: Int64) {
        guard let last = lastPublishedAtMs else {
            lastPublishedAtMs = nowMs
            metrics = CprLiveMetrics(quality)
            return
        }
        // `nowMs < last` 是时钟回拨，按到期处理而不是把闸门锁死。
        guard nowMs < last || nowMs - last >= Self.publishIntervalMs else { return }
        lastPublishedAtMs = nowMs
        metrics = CprLiveMetrics(quality)
    }

    /// 相机关闭时必须清空：留着上一帧读数，等于对着已不存在的信号做纠正。
    public func clear() {
        metrics = nil
        lastPublishedAtMs = nil
    }
}
#endif
```

`LiveSessionViewModel` 接线（3 处）：

```swift
// 1) 新增属性，放在 `public let camera` 旁
public let cprMetrics = CprMetricsSource()

// 2) LiveSessionViewModel.swift:180 —— 插在 track 之后、gate 之前
guard let quality = metrics.track(frame: frame, atMs: Double(nowMs)) else { return }
cprMetrics.publish(quality, nowMs: nowMs)                    // ← 新增
guard qualityGate.shouldSubmit(quality, nowMs: nowMs) else { return }

// 3) disableCamera() 内
cprMetrics.clear()                                            // ← 新增
```

### 5.4 视图便利属性（补齐 §3 用到但不存在的成员）

`LiveSessionViewModel` 增：

```swift
/// 会话开始时刻，供 `ElapsedTimeLabel` 使用。
/// 刻意不解析 `SessionState.startedAt` 的 ISO 串 —— 那需要
/// `ISO8601Millis.epochMs(fromISO:)`（`Clock.swift:72`），
/// 而裸 `ISO8601DateFormatter()` 不接受毫秒，会恒返回 nil。
/// 本地打点是 2 行，且够用。
@Published public private(set) var sessionStartedAt: Date?

/// 教练正在播报。`ResponseStrip` 的 speaking 输入。
public var isSpeaking: Bool { ui.micState == .speaking }

/// 次要文案，空时退回状态标签拼接。
public var secondaryOrTags: String {
    ui.secondaryText.isEmpty ? ui.statusTags.joined(separator: " · ") : ui.secondaryText
}

/// AED 协助态。与 Android 同口径：阶段或 overlay 任一命中。
public var isAedAssistance: Bool {
    ui.stage == .s8Assistance
        || CoachPresentation.normalizeOverlayMode(ui.visualOverlayMode) == "aed_assistance"
}

/// `ErrorBannerHost` 的关闭钮需要一个清除口 —— 现在 `micProblem` /
/// `cameraProblem` 都是 `private(set)`，外部无法清除。
public func dismissProblems() {
    micProblem = nil
    cameraProblem = nil
}
```

`start()` 内补一行 `sessionStartedAt = Date()`。

### 5.5 `HandoverReport` 需要 `Identifiable`

`sheet(item:)` 要求 `Identifiable`，而 `HandoverReportGenerator.HandoverReport` 只声明了 `Codable, Equatable, Sendable`（`HandoverReportGenerator.swift:19`）。用视图层包装，不动 Core：

```swift
private struct ReportBox: Identifiable {
    let id = UUID()
    let report: HandoverReportGenerator.HandoverReport
}
```

（现有 `LiveCoachView.swift:59` 用的是 `sheet(isPresented:)`，`handoverReport` 为 nil 时会弹出**空白 sheet**。换 `sheet(item:)` 顺带修掉。）

### 5.6 明确**不做**的数据项（引擎缺口，非接线缺口）

| 项 | 状态 | 结论 |
|---|---|---|
| 按压**深度** | `CprMetricsTracker.swift:37` 明写「单目姿态无尺度，深度永不估计」 | 不做任何深度 UI |
| 胸廓**回弹** | 全仓 grep `recoil` 零命中 | 不做 |
| **CCF**（按压占比） | 无累加器；`interruptionSeconds` 是瞬时值且在置信门控帧被清零 | 不做 |
| **30:2 循环 / 2 分钟轮换** | `cycleTimestamps` 是 private，无轮次概念 | 不做 |
| **GPS 坐标**（120 卡片） | 全仓无 `CoreLocation` | 改诚实文案「位置未获取，请口述地址与门牌」 |
| **网络连接** chip | iOS 全端上设备，无 transport | **重定义为「感知就绪」chip**，输入 `CprLiveMetrics.visionReady` |

> Android 也没有深度/回弹/CCF 的 UI —— 这些不是移植差距，是引擎边界。任何相关控件都会是**编造**。

---

## 6. 交互优化

### 采纳

| # | 优化 | 落点 |
|---|---|---|
| **A1** | **不移植 EyesOff 的假数据 ticker。** Android 在 S7 无真信号时用 850ms ticker 编造手位/频率并**触发红色纠正箭头**——会指挥救援者按一个不存在的测量移手。iOS 改为：`metrics == nil \|\| !visionReady \|\| rateBpm == nil` → 指标格「检测中」、纠正卡**整体不渲染**。任何脚本波形只能挂在 `--demo` 启动参数后（沿用 `SelfTestRunner` 已有的 `ProcessInfo.arguments` 门）。 | `CprQualityReadout` / `CprCorrectionHint` |
| **A2** | **AED 卡片改扁平清单**，删掉 active/completed/pending 三态。Android 的 `currentStep = 1` 是硬编码，导致永远高亮第 1 步，并把第 4 步「不要触碰患者」渲染成"已完成"的暗灰。iOS 无 AED 步进状态，宁可不暗示追踪。红色 `不要触碰` 内联高亮保留（与状态无关）。 | `AedChecklistCard` |
| **A3** | **120 卡片层级反转 + 真拨号。** 主标题改「演示模式 · 未拨打 120」，`已模拟接通` 降为 `faBody`；新增满宽 `Link(destination: URL(string:"tel://120")!)`。 | `EmergencyCallSheet` |
| **A4** | **120 卡片用 detents**：`.presentationDetents([.medium,.large])` + `.presentationBackgroundInteraction(.enabled(upThrough:.medium))`。medium 高度下播报稿可读，同时指令与节拍环仍可见可点——**单人施救者必须能一边念稿一边按压**。 | `EmergencyCallSheet` |
| **A5** | 保留 `isIdleTimerDisabled`（Android 缺这个，按压中会锁屏）；新增 S6 进入时 `UIScreen.main.brightness = 1.0`，会话结束还原。近黑配色 + 半透明填充在日光下是最坏情况。 | `ScreenBrightness` |
| **A6** | **EyesOff 抑制环境呼吸层。** Android 的 545ms 环境脉冲与 110bpm 的 BeatPulse 同频但异相且会漂移，救援者可能锁到装饰层上。节奏通道由 `MetronomeBeatView` 独占——它已与 `LiveHapticSink.onTick` 同源。 | `CoachRootView` |
| **A7** | **对比度修正**：所有卡片加 1pt 描边；纠正卡升级信号改用 2pt 描边换色；进度轨未激活段加描边。（实测 `Scrim`=1.00:1、`ScrimSoft`=1.05:1，Android 靠遮罩浓度表达升级的通道物理不存在。） | `FADesign` + 各卡片 |
| **A8** | 触控回到 56pt 底线；「急救员到达」改 `LongPressGesture(0.8s)` + 环形进度，与「拨打 120」**按种类分离**而非按位置分离。 | `EmergencyEscapeRow` |
| **A9** | **不做 PiP，改全屏相机。** 「拖出屏幕不可恢复」整类 bug 随之消失。⚠️ 注意这**不带来**自取景能力：`CprPoseCamera.swift:104` 硬接 `position: .back`，全屏后置拍到的是患者不是施救者。前后摄切换不在 3 天范围内。 | `CameraStageLayer` |
| **A10** | 保留 `ShareLink` + 双 tab，新增 `.fileExporter`。**不移植** Android 的「保存到本地」——它与「关闭」是同一段代码，静默丢弃复苏记录。 | `HandoverReportSheet` |
| **A11** | **先缩后截**：指令文字 `minimumScaleFactor(0.6)` + `lineLimit(3)`，字号经 `@ScaledMetric` 接 Dynamic Type。顺带修掉现存两处固定磅值（`LiveCoachView.swift:159` 的 34pt、`EmergencyCallSheet.swift:121` 的 22pt）。 | `FATextStyle` / `InstructionSlot` |
| **A12** | **指令槽位固定**：三模式统一居中 + 固定 frame，`ResponseStrip`/指标区用 `minHeight` 占位。消除 Android `SpaceBetween` + 空态提前返回造成的上下漂移与 Coach↔EyesOff 左右跳变。 | `InstructionSlot` / `CoachBodies` |
| **A13** | 错误层提到最外层 `.overlay(alignment:.top)`，与内容 ZStack 声明顺序脱钩。 | `ErrorBannerHost` |
| **A14** | **用 `.safeAreaInset` 取代 132pt 天沟。** 系统自动传播 chrome 高度，输入框展开变高也永不压住指令，也不需要 `cpr_new` 那套 `coachDockBottomInset(expanded:)` 分支。 | `CoachRootView` |
| **A15** | 移植 v1 无障碍模型：卡片 `.accessibilityElement(children:.combine)`、指令 `.accessibilityAddTraits(.updatesFrequently)`、进度轨 `.accessibilityValue("第 N 步，共 9 步")`、错误用 `AccessibilityNotification.Announcement`。**iOS 特有加一条**：播报必须 gate 在 `ui.micState != .speaking`，否则 VoiceOver 会与教练 TTS 抢话。 | 全组件 |
| **A16** | **Reduce Motion**：为真时环境层完全不挂载，`MetronomeBeatView` 的 `scaleEffect` 换成 opacity 阶跃（0.35→1.0，同一拍点）。节奏信息必须留下，只去掉几何位移。 | `CoachRootView` / `MetronomeBeatView` |
| **A17** | **色盲通道**：`HintGlyph` 良好=实心点 / 待纠正=空心环；质量分旁显示语义词（好·稳·调）；频率格下方标目标带 `100–120`。三项数据都已算出，只是被丢弃。 | `HintGlyph` / `CprMetricCell` |
| **A18** | 绿底一律深墨 `onAccent`（8.91:1），不用白字（3.30:1 不过 AA）。 | `PrimaryActionButton` |
| **A19** | 进度轨第 4/5 段改名「判定」/「呼叫」，消除两段同名与 VoiceOver 连读重复。 | `railLabels` |
| **A20** | 倒计时环平滑扫过 `.animation(.linear(duration:1))`（Android 是 36°/秒跳变）。 | `BreathingCountdownRing` |
| **A21** | 停止泄露引擎标识符：阶段词走 `stageLabel`，工具弹窗标题走 `toolTitle`。 | `CoachPresentation` |
| **A22** | 通用工具弹窗补**确认路径**。现在 `LiveCoachView.swift:43-53` 只有一个「好」按钮，`ToolSink` 的确认语义丢失；Android 的 `ToolConfirmationDialog` 是确认/取消两路。 | `CoachRootView` |
| **A23** | **`--nlu` 预热要有 UI。** `ContentView.swift:26-30` 的 `await prewarm()` 可阻塞数十秒且零反馈；对齐 Android `ModelBootstrapOverlay`。 | `PrewarmOverlay` |

### 否决

| 否决项 | 理由 |
|---|---|
| 重建 `CHHapticEngine` 节拍模式 | 这是 Android 的缺口（它只有 `performHapticFeedback(LongPress)`），不是 iOS 的。`LiveHapticSink` 已持有 `CHHapticEngine` 并发 `onTick`。 |
| ActivityKit Live Activity / 灵动岛 | 价值高但不在 3 天内：需新建 widget extension target，而本仓 `.xcodeproj` 由 xcodegen 生成，加 target 要改 `project.yml` 并重新生成 + 处理签名。列为 M5 首选项。 |
| 姿态骨架覆盖层 | 需 `resizeAspectFill` 裁切补偿 + 新开 `PoseFrame` 发布通道。降 P2；若 Day 3 有余量，只做单点胸口准星，不做全骨架。 |
| 深度 / 回弹 / CCF / 循环轮次 UI | 引擎不产出，且不是接线能补（§5.6）。 |
| 120 卡片显示 GPS 坐标 | 全仓无 `CoreLocation`，需新增 provider + Info.plist + 权限流程。 |
| 移植 `DemoInjectionDrawer` | 生产构建不应存在能注入假协议状态的路径。现有 `SinkDemoView` 已够用。 |
| 移植 `cpr_new` 的 `EmergencyPalette` / `CprComponents.kt` 家族 | 该家族在 Android 上除 `StatusBanner` 外全是死代码，且与 `CoachPalette` 构成同名 `GuidanceCard` 重载陷阱。 |

---

## 7. 落地顺序（3 天，每天结束可演示）

> **排序原则**：`CoachRootView` 一旦写出就硬引用全部三个 body、相机层、环境层、`ScreenBrightness`。
> 所以 **Day 1 上午先落一批空壳**（`EmptyView` 占位 + 正确签名），Day 1 下午起逐个填实。
> 否则 Day 1 的文件根本编译不过。

### Day 0（30 分钟，先扫雷）

1. 在 `FirstAidLiveUI/` 建 `DesignSystem/` 与 `Coach/` 两个目录。SPM 自动纳入，无需改 `project.yml`。
2. 一次性建**全部**组件文件的空壳：正确的 `struct` 名、`init` 签名、`body` 返回 `EmptyView()`。
3. `swift build` 通过后再动内容。

### Day 1 — 令牌 + 数据接线 + Coach 模式

**上午（纯逻辑，`swift test` 可验，不用模拟器）**

4. `CoachPresentation.swift` + 单测：12 个阶段 → 标签 / `railIndex`；6 条注意力模式分支（含 S7+未知模式落 Coach、S7+aed 落 Glanceable、S9 的 `railIndex == 9` 不越界）。
5. `LiveUiState` 增 4 字段 + **同步改显式 `init`** + `applying` 读 `visual_overlay`/`fallback` + 回归测（旧 payload 不变）。
6. `CprLiveMetrics.swift`；`CprMetricsSource.swift`（注意 `Int64?`）；`LiveSessionViewModel` 三处接线 + §5.4 便利属性 + `sessionStartedAt`。

**下午（视觉）**

7. `FADesign.swift` 全量。
8. `ScreenBrightness`（`CoachRootView` Day 1 就会调它）。
9. `CoachRootView` 骨架 + `.safeAreaInset` chrome + `EntryBody` + `CoachBody`。
10. `CoachTopBar` / `StageProgressRail` / `SourceBadgeChip` / `ErrorBannerHost`。
11. `InstructionSlot` / `ResponseStrip` / `PrimaryActionButton` / `VoiceDock`（折叠态，**含「镜头」chip**）。
12. `ContentView` 换成 `CoachRootView`，**并删掉 `NavigationStack` / `navigationTitle` / `navigationBarTitleDisplayMode`** —— 全屏 `safeAreaInset` 布局会渲染到系统导航栏底下。「Sink 自检」入口改为长按品牌标题进入，或直接留给 `--demo` 参数。

> **Day 1 结束可演示**：全新暗色救援屏，S0→S9 纯点击走通，顶部中文阶段词 + 9 段进度轨，不再出现 `S7_CPR_LOOP`。

### Day 2 — EyesOff + Glanceable + 真实感知

13. `CameraStageLayer` + `CameraPermissionPrompt`（**这条是 EyesOff 能否出数的前提**：`VoiceDock` 的「镜头」chip 是 `enableCamera()` 的唯一调用点，Android 的 `ControlChip("镜头")` 不能漏）。删掉旧的 108×144 内嵌预览。
14. `EyesOffBody`：`InstructionSlot(displayHero)` + 复用 `MetronomeBeatView` + `CprQualityReadout` + `CprCorrectionHint` + `HintGlyph`。
15. `CprCorrectionHint` 优先级（照抄 Android，逐条对齐）：
    手位 `left`/`right` → critical；`rateBpm < 100` / `> 120` → warning；
    **`armStraight == false`（不是 `!armStraight`，nil 必须落回平静态）** → warning；否则 progress「按压良好」。
16. 空信号处理（A1）：格子「检测中」、纠正卡不渲染、感知 chip 显示「仅采集」。
17. `GlanceableBody` + `AedChecklistCard`（扁平）。
18. `VoiceDock` 展开态 + `EmergencyEscapeRow`（长按结束）。
19. `CoachAmbienceCanvas`（Coach/Glanceable 才挂载）。

> **Day 2 结束可演示**：真人对着后置相机做按压，S7 自动切 EyesOff，62pt 主指令 + 节拍环 + 三格**真实**指标 + 单条纠正提示；AED 到了切 Glanceable。

### Day 3 — 模态、无障碍、韧性、收口

20. `EmergencyCallSheet` 改造：标题反转 + `tel://120` + detents（A3/A4）。
21. `HandoverReportSheet` 迁出 + `ReportBox` + `sheet(item:)` + `.fileExporter`（A10 / §5.5）。
22. 通用工具弹窗：`toolTitle` + 确认/取消两路（A21/A22）。
23. `BreathingCountdownRing` + 平滑扫过（A20）。
24. `PrewarmOverlay`（A23）。
25. 无障碍全量（A15）；Reduce Motion（A16）；色盲形状/语义词/目标带（A17）。
26. 回归：`scripts/ios/swiftTest.sh` 全绿 + 真机 `--self-test` + 手动走一遍 S0→S9。
27. **删除 `LiveCoachView.swift`。**

> **Day 3 结束可演示**：完整端到端，含 120 半高卡片（按压指令仍可见）、可导出交接报告、VoiceOver 可用、Reduce Motion 可用。

**若 Day 3 有余量**（按此顺序取用）：`VoiceLevelDot` → 胸口准星单点覆盖层 → `PoseSkeletonOverlay` 全骨架。

---

## 8. 验收清单

- [ ] 屏上任何位置都不出现 `S7_CPR_LOOP` / `share_recorded_video` 这类引擎标识符
- [ ] S3 进入时出现 10 秒呼吸倒计时环，秒数平滑扫过
- [ ] S7 + `cpr_loop` 模式自动切 EyesOff，主指令 62pt
- [ ] 相机未开时三格显示「检测中」，**纠正卡不出现**（不得出现编造的红色箭头）
- [ ] 相机开启后三格显示真实频率，且与 `--self-test` 日志中的 `compression_rate` 一致
- [ ] 进度轨在 S9 不崩溃（`railIndex == 9`，`railLabels` 只有 9 个元素）
- [ ] 120 卡片在 medium detent 下，主指令与节拍环仍可见可点
- [ ] 输入框展开后，底部坞变高但主指令不被遮挡
- [ ] VoiceOver 打开时，教练播报期间不抢话
- [ ] Reduce Motion 打开时，节拍仍以透明度阶跃呈现
- [ ] `scripts/ios/swiftTest.sh` 全绿（**Day 0 先跑一次记下基线数字**，Day 3 对比）
