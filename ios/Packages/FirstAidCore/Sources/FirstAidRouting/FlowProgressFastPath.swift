import Foundation
import FirstAidDomain

/// The stage-aware readiness fast path from `src/voice/intentResolver.js`.
///
/// At S6 the rescuer saying "\u{51C6}\u{5907}\u{597D}\u{4E86}" must flip S6 -> S7 and start
/// compressions immediately -- no model wait, no escalation. This is why
/// `step_done` in the fast intent table carries the `(?<!\u{51C6}\u{5907})\u{597D}\u{4E86}`
/// lookbehind: readiness belongs to this path, not to per-step coaching.
///
/// Kept out of `FastIntentClassifier` because it is stage-scoped and the table is
/// not: the same words at S2 are not a readiness signal.
extension IntentResolver {

    static let s6ReadyStart = RegexRule.compile(RoutingPatternSource.s6ReadyStart, ignoreCase: true)
    static let s5s6ShortAck = RegexRule.compile(RoutingPatternSource.s5s6ShortAck, ignoreCase: false)
    static let readinessReady = RegexRule.compile(RoutingPatternSource.readinessReady, ignoreCase: false)
    static let readinessCanStart = RegexRule.compile(RoutingPatternSource.readinessCanStart, ignoreCase: false)
    static let readinessImperative = RegexRule.compile(RoutingPatternSource.readinessImperative, ignoreCase: false)

    /// The `S6_READY_START_COMPACT_PHRASES` set: forms the anchored patterns below
    /// do not generate.
    static let readyStartCompactPhrases: Set<String> = [
        "\u{6211}\u{597D}\u{4E86}",                                     // 我好了
        "\u{6211}\u{4EEC}\u{597D}\u{4E86}",                             // 我们好了
        "\u{6211}\u{51C6}\u{5907}\u{597D}\u{4E86}",                     // 我准备好了
        "\u{6211}\u{4EEC}\u{51C6}\u{5907}\u{597D}\u{4E86}",             // 我们准备好了
        "\u{51C6}\u{5907}\u{597D}\u{4E86}\u{53EF}\u{4EE5}\u{5F00}\u{59CB}", // 准备好了可以开始
        "\u{51C6}\u{5907}\u{597D}\u{4E86}\u{5F00}\u{59CB}\u{5427}",     // 准备好了开始吧
        "\u{51C6}\u{5907}\u{597D}\u{4E86}\u{6309}\u{538B}",             // 准备好了按压
        "\u{53EF}\u{4EE5}\u{6309}\u{4E86}",                             // 可以按了
        "\u{53EF}\u{4EE5}\u{5F00}\u{59CB}\u{6309}\u{4E86}",             // 可以开始按了
        "\u{5F00}\u{59CB}\u{538B}\u{5427}",                             // 开始压吧
        "\u{5F00}\u{6309}\u{5427}",                                     // 开按吧
        "\u{6765}\u{5427}",                                             // 来吧
    ]

    /// Port of `resolveFlowProgressIntent`.
    ///
    /// The bare-acknowledgement branch ("\u{597D}", "\u{884C}", "\u{53EF}\u{4EE5}") is
    /// narrower than the readiness branch on purpose: it fires only at S5 and S6,
    /// where the agent has just asked a yes/no readiness question. The same word at
    /// S7 is the rescuer acknowledging coaching, not asking to start.
    static func flowProgressIntent(text: String, stage: AgentStage) -> Intent? {
        guard cprControlStages.contains(stage) else { return nil }
        if isReadinessStartUtterance(text) || s6ReadyStart.matches(text) {
            return .init("continue_cpr")
        }
        if stage == .s5CallEmergency || stage == .s6CprReady,
           s5s6ShortAck.matches(normalizeReadinessText(text)) {
            return .init("continue_cpr")
        }
        return nil
    }

    /// Port of `normalizeReadinessText`: trim, then strip trailing punctuation so
    /// "\u{597D}\u{4E86}\u{3002}" still reaches the anchored short-ack pattern.
    static func normalizeReadinessText(_ value: String) -> String {
        let trailing = CharacterSet(charactersIn: "\u{3002}\u{FF01}\u{FF1F}!,.\u{FF0C}\u{3001}")
            .union(.whitespacesAndNewlines)
        var text = Substring(value.jsTrimmed)
        while let last = text.unicodeScalars.last, trailing.contains(last) {
            text = text.dropLast()
        }
        return String(text)
    }

    /// Port of `isReadinessStartUtterance`.
    ///
    /// All three patterns are fully anchored (`^...$`), so they only fire on an
    /// utterance that is *entirely* a readiness statement. "\u{6211}\u{597D}\u{4E86}\u{FF0C}
    /// \u{4ED6}\u{6CA1}\u{6709}\u{547C}\u{5438}" must not be reduced to a start signal
    /// that discards the observation.
    ///
    /// A dialect note that is easy to get wrong: JS `$` matches only at end of
    /// input, while ICU's `$` also matches before a final line terminator. The
    /// anchors here are safe because `normalizeReadinessText` has already stripped
    /// trailing whitespace and newlines.
    static func isReadinessStartUtterance(_ value: String) -> Bool {
        let text = normalizeReadinessText(value).lowercased().whitespaceStripped
        return readyStartCompactPhrases.contains(text)
            || readinessReady.matches(text)
            || readinessCanStart.matches(text)
            || readinessImperative.matches(text)
    }
}
