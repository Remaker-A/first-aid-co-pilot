#if os(iOS)
import FirstAidDomain
import FirstAidLiveCore
import FirstAidVisionMath
import SwiftUI

/// Hand position, rate and quality, three across.
///
/// Every cell distinguishes "measured" from "not measured yet" and never shows a
/// zero for the latter. `CprQuality` reports nil below the confidence floor
/// precisely so the coach does not correct against a fabricated number, and a
/// readout that rendered nil as `0` would throw that away at the last step.
struct CprQualityReadout: View {
    let metrics: CprLiveMetrics?
    let stage: AgentStage

    var body: some View {
        if let tone = CoachPresentation.qualityTone(
            score: metrics?.qualityScore.map(Double.init), stage: stage
        ) {
            HStack(spacing: FASpace.tight) {
                CprMetricCell(
                    label: "位置",
                    value: handPositionText,
                    tint: handPositionTint
                )
                CprMetricCell(
                    label: "频率",
                    value: rateText,
                    suffix: "次/分",
                    footnote: CoachPresentation.targetRateText,
                    tint: rateTint
                )
                CprMetricCell(
                    label: "质量",
                    value: qualityText(tone),
                    suffix: metrics?.qualityScore == nil ? "" : "%",
                    // The word carries the same judgement as the colour, for a
                    // rescuer who cannot tell the green from the amber.
                    footnote: CoachPresentation.toneWord(tone),
                    tint: FAColor.tone(tone)
                )
            }
            .padding(.horizontal, FASpace.section)
            .padding(.vertical, FASpace.item)
            .faCard(fill: FAColor.scrimSoft)
        }
    }

    // MARK: - Cells

    private var handPositionText: String {
        guard let metrics, metrics.visionReady, let position = metrics.handPosition else {
            return "--"
        }
        switch position {
        case .center: return "居中"
        case .left: return "偏左"
        case .right: return "偏右"
        case .tooHigh: return "偏高"
        case .tooLow: return "偏低"
        }
    }

    private var handPositionTint: Color {
        guard let metrics, metrics.visionReady, let position = metrics.handPosition else {
            return FAColor.textTertiary
        }
        return position == .center ? FAColor.progress : FAColor.critical
    }

    private var rateText: String {
        guard let rate = metrics?.rateBpm else { return "--" }
        return String(Int(rate.rounded()))
    }

    private var rateTint: Color {
        guard let rate = metrics?.rateBpm else { return FAColor.textTertiary }
        return (100...120).contains(Int(rate.rounded())) ? FAColor.progress : FAColor.warning
    }

    private func qualityText(_ tone: CoachPresentation.QualityTone) -> String {
        guard let score = metrics?.qualityScore else {
            return tone == .pending ? "--" : "--"
        }
        return String(score)
    }
}

/// One labelled number.
struct CprMetricCell: View {
    let label: String
    let value: String
    var suffix: String = ""
    var footnote: String = ""
    var tint: Color = FAColor.textPrimary

    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .faLabel()
                .foregroundStyle(FAColor.textTertiary)

            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(value)
                    .faTitle()
                    .fontWeight(.bold)
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !suffix.isEmpty {
                    Text(suffix)
                        .faLabel()
                        .foregroundStyle(FAColor.textSecondary)
                }
            }

            if !footnote.isEmpty {
                Text(footnote)
                    .faLabel()
                    .foregroundStyle(FAColor.textTertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value == "--" ? "尚未测得" : "\(value)\(suffix)")
    }
}
#endif
