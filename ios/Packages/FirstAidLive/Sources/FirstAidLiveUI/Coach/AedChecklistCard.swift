#if os(iOS)
import SwiftUI

/// The six AED steps, as a flat list.
///
/// **Deliberately not a stepper.** Android renders these with active / completed
/// / pending states driven by a hard-coded `currentStep = 1`, so step one is
/// permanently highlighted and — worse — step four, 「分析心律，所有人不要触碰
/// 患者」, renders in the dimmed "already done" treatment from the moment the
/// card appears. There is no AED step state on this platform either, and a
/// progress indicator that does not track progress is worse than none: it tells
/// the rescuer a safety step is behind them when it is not.
///
/// The 「不要触碰」 warning stays red regardless, because it is true at every
/// step, not at one of them.
struct AedChecklistCard: View {

    private static let steps = [
        "打开 AED 电源",
        "贴好两片电极片（按图示位置）",
        "插入电极插头",
        "分析心律，所有人不要触碰患者",
        "提示电击时按下电击键",
        "立即继续胸外按压",
    ]

    private static let warningPhrase = "不要触碰"

    var body: some View {
        VStack(alignment: .leading, spacing: FASpace.tight) {
            Text("AED 分步引导")
                .faLabel()
                .foregroundStyle(FAColor.textTertiary)

            ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: FASpace.tight) {
                    Text("\(index + 1)")
                        .faLabel()
                        .foregroundStyle(FAColor.textTertiary)
                        .frame(width: 16, alignment: .trailing)
                    Text(styled(step))
                        .faBody()
                        .foregroundStyle(FAColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(FASpace.item)
        .faCard(fill: FAColor.surface)
        .accessibilityElement(children: .combine)
    }

    /// Bolds and reddens the no-touch warning wherever it appears.
    private func styled(_ step: String) -> AttributedString {
        var attributed = AttributedString(step)
        if let range = attributed.range(of: Self.warningPhrase) {
            attributed[range].foregroundColor = FAColor.critical
            attributed[range].font = .system(size: 17, weight: .bold)
        }
        return attributed
    }
}
#endif
