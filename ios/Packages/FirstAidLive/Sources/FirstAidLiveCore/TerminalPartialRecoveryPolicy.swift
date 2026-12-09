import FirstAidDomain
import FirstAidRouting

/// Why a stable partial from an empty Apple terminal result was not allowed to
/// become a clinical turn.
public enum TerminalPartialRecoveryRejection: String, Equatable, Sendable {
    case noIntent = "no_intent"
    case needsClarification = "needs_clarification"
    case requiresModel = "requires_model"
    case unapprovedSource = "unapproved_source"
    case unapprovedResolution = "unapproved_resolution"
    case offStageIntent = "off_stage_intent"
}

public enum TerminalPartialRecoveryDecision: Equatable, Sendable {
    case accept
    case reject(TerminalPartialRecoveryRejection)
}

/// Fail-closed gate for the only partial transcript recovery allowed to reach
/// the existing ASR gate and reducer path.
///
/// The resolver still runs exactly once. Recovery is admitted only when its
/// result came from an audited deterministic path and is an answer to the
/// question currently on screen. Phonetic matching, the narrow breathing NLU,
/// Gemma, and unresolved/open questions are deliberately outside this envelope.
public enum TerminalPartialRecoveryPolicy {
    public static func evaluate(
        resolved: ResolvedIntent,
        stage: AgentStage,
        stageAnswers: StageAnswerScorer = .shared
    ) -> TerminalPartialRecoveryDecision {
        guard !resolved.escalated, resolved.fallbackReason == nil else {
            return .reject(.requiresModel)
        }
        guard let intent = resolved.intent else {
            return .reject(.noIntent)
        }
        guard !resolved.needsClarification else {
            return .reject(.needsClarification)
        }

        guard isApprovedSource(resolved.source) else {
            return .reject(.unapprovedSource)
        }
        guard isApprovedResolution(
            source: resolved.source,
            reason: resolved.escalationReason
        ) else {
            return .reject(.unapprovedResolution)
        }

        let allowed = Set(
            stageAnswers.answerIntents(stage: stage).compactMap(IntentAliases.normalize)
        )
        guard allowed.contains(IntentAliases.normalize(intent) ?? intent) else {
            return .reject(.offStageIntent)
        }
        return .accept
    }

    private static func isApprovedSource(_ source: IntentSource) -> Bool {
        switch source {
        case .regex, .stt, .normalizedRegex, .stageAnswer, .ruleFlowFastPath:
            return true
        case .phoneticFuzzy, .breathingNlu, .gemmaNlu, .nonassertiveGuard:
            return false
        }
    }

    private static func isApprovedResolution(
        source: IntentSource,
        reason: EscalationReason?
    ) -> Bool {
        switch (source, reason) {
        case (.regex, .nluDisabled),
             (.stt, .regexConfident),
             (.stt, .stageFastPath),
             (.normalizedRegex, .normalizedRegexFastPath),
             (.stageAnswer, .stageAnswerFastPath),
             (.ruleFlowFastPath, .flowFastPath):
            return true
        default:
            return false
        }
    }
}
