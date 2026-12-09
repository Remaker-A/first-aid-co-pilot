#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// A secondary read-only surface. Its visual hierarchy is deliberately below
/// the reducer-owned instruction and it contains no action button.
struct OpenQuestionCard: View {
    let state: OpenQuestionCardState

    var body: some View {
        VStack(alignment: .leading, spacing: FASpace.tight) {
            HStack(spacing: FASpace.tight) {
                Image(systemName: "questionmark.bubble.fill")
                    .foregroundStyle(FAColor.info)
                Text("急救问答")
                    .faLabel()
                    .foregroundStyle(FAColor.textSecondary)
                Spacer(minLength: 0)
                Text(status)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(FAColor.textTertiary)
            }
            Text("你问：\(state.question)")
                .font(.caption)
                .foregroundStyle(FAColor.textSecondary)
                .lineLimit(2)
            Text(state.ruleAnswer)
                .faBody()
                .foregroundStyle(FAColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let supplement = state.supplement, !supplement.isEmpty {
                Text(supplement)
                    .faBody()
                    .foregroundStyle(FAColor.progress)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(FASpace.item)
        .faCard()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("急救问答，\(state.displayAnswer)")
    }

    private var status: String {
        switch state.phase {
        case .ruleAnswer: return "规则先答"
        case .supplementing: return "Gemma 本地补充中"
        case .supplemented: return "已补充"
        case .degraded: return "安全降级"
        }
    }
}
#endif
