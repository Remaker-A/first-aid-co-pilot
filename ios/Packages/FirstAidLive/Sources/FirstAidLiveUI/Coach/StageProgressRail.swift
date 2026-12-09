#if os(iOS)
import FirstAidDomain
import FirstAidLiveCore
import SwiftUI

/// Nine segments, one per protocol stage, lit up to where the session has got to.
///
/// The point is the denominator. A rescuer who has been doing this for four
/// minutes needs to know whether they are near the end of a procedure or a
/// quarter of the way into one, and a single stage name cannot say that.
struct StageProgressRail: View {
    let stage: AgentStage

    private var index: Int { CoachPresentation.railIndex(stage) }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(Array(CoachPresentation.railLabels.enumerated()), id: \.offset) { offset, label in
                segment(label: label, isLit: offset < index, isCurrent: offset == index - 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("急救进度")
        .accessibilityValue(accessibilityValue)
    }

    private func segment(label: String, isLit: Bool, isCurrent: Bool) -> some View {
        VStack(spacing: 4) {
            Capsule()
                .fill(isLit ? FAColor.progress : FAColor.surfaceVariant)
                .frame(height: FASize.railBar)
                // `surfaceVariant` measures 1.29:1 against the background, which
                // in daylight means the unlit segments vanish and the rescuer
                // sees a few green bars floating with no scale behind them.
                .overlay(
                    Capsule().strokeBorder(
                        isLit ? Color.clear : FAColor.cardStroke, lineWidth: 1
                    )
                )

            Text(label)
                .faLabel()
                .fontWeight(isCurrent ? .black : .semibold)
                .foregroundStyle(isLit ? FAColor.progress : FAColor.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    /// Spoken rather than shown: the visual rail already says this, but VoiceOver
    /// gets no information from nine coloured bars.
    private var accessibilityValue: String {
        guard index > 0 else { return "尚未开始" }
        guard index <= CoachPresentation.railLabels.count else { return "观察中" }
        let name = CoachPresentation.railLabels[index - 1]
        return "第 \(index) 步，共 \(CoachPresentation.railLabels.count) 步，\(name)"
    }
}
#endif
