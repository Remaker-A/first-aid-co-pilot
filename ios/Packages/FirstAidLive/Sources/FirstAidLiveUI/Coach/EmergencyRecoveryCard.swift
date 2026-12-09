#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// The deliberate interruption between a recovered file and a live medical
/// workflow. It is intentionally not an alert: the rescuer needs to read the
/// last phase and make an explicit choice, without any audio/camera/metronome
/// starting in the background.
struct EmergencyRecoveryCard: View {
    let candidate: EmergencyRecoveryCandidate
    let onContinue: () -> Void
    let onReassess: () -> Void
    let onAbandon: () -> Void

    var body: some View {
        VStack(spacing: FASpace.section) {
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: FASpace.item) {
                Text("发现未完成的急救")
                    .faDisplayHero()
                    .foregroundStyle(FAColor.textPrimary)

                Text("上次保存于 \(candidate.savedAt)")
                    .faBody()
                    .foregroundStyle(FAColor.textSecondary)

                Divider().overlay(FAColor.cardStroke)

                Label("上次阶段：\(CoachPresentation.stageLabel(candidate.stage))", systemImage: "cross.case")
                    .faBody()
                    .foregroundStyle(FAColor.textPrimary)
                ForEach(summary, id: \.self) { line in
                    Text(line)
                        .faBody()
                        .foregroundStyle(FAColor.textSecondary)
                }

                Text("继续前不会自动开启语音、摄像头、播报、拨号或节拍。")
                    .faLabel()
                    .foregroundStyle(FAColor.warning)
                    .padding(.top, FASpace.tight)
            }
            .padding(FASpace.section)
            .faCard()

            VStack(spacing: FASpace.item) {
                PrimaryActionButton(label: "继续急救", tint: FAColor.critical, action: onContinue)
                SecondaryActionButton(label: "情况已变 / 不确定", tint: FAColor.warning, action: onReassess)
                SecondaryActionButton(label: "放弃恢复（保留交接记录）", action: onAbandon)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, FASpace.screen)
        .accessibilityElement(children: .contain)
    }

    private var summary: [String] {
        var lines: [String] = []
        switch candidate.patientResponsive {
        case false: lines.append("已确认：患者无反应")
        case true: lines.append("已确认：患者有反应")
        case nil: break
        }
        switch candidate.normalBreathing {
        case false: lines.append("已确认：无正常呼吸")
        case true: lines.append("已确认：有正常呼吸")
        case nil: break
        }
        if candidate.cprStarted { lines.append("已记录：已开始 CPR") }
        if let call = candidate.emergencyCallStatus { lines.append("120：\(call)") }
        if let aed = candidate.aedStatus { lines.append("AED：\(aed)") }
        return lines.isEmpty ? ["未保存更多临床摘要"] : lines
    }
}
#endif
