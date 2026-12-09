import Foundation
import FirstAidDomain
import FirstAidEngine
import FirstAidKnowledge

/// Port of `src/report/handoverNarrative.js`.
///
/// WD 第五点：S9 交接 / 复盘 NLG。
///
/// Gemma 把 `HandoverReportGenerator` 的结构化结果"叙述化"，但绝不能新增或篡改数字。
/// 两道独立的硬约束保证安全，再失败回退确定性模板：
///   1) 数字白名单护栏：叙述里出现的每个数字都必须能在结构化报告（json 数字字段 +
///      确定性报告全文 + 注入给模型的 facts）里找到，否则判定为编造 -> 回退模板。
///   2) ActionValidator：复用 `handover_summary_patch` intent，校验禁忌话术 / intent 白名单。
/// 任意一道不通过，或模型不可用，都回退到 `generateHandoverReport` 的确定性 text。
public enum HandoverNarrative {

    /// `DECIMAL_NUMBER_PATTERN = /\d+(?:\.\d+)?/g` (JS:18). Matches digit runs
    /// optionally followed by a decimal part.
    public static let decimalNumberPattern = #"\d+(?:\.\d+)?"#

    /// `REALTIME_ONLY_VIOLATION` (JS:24). The realtime TTS char cap is exempt in
    /// S9 narration — S9 is not on the first-response critical path.
    public static let realtimeOnlyViolation = "tts_exceeds_max_chars"

    /// `CORRUPT_TEXT_PATTERN = /�|锟斤拷/u` (JS:28). Matches Unicode replacement
    /// char and the typical GBK mojibake marker.
    public static let corruptTextPattern = #"�|锟斤拷"#

    // MARK: - Runtime protocol

    /// A model runtime that produces a handover narrative. Swift equivalent of the
    /// duck-typed `runtime` parameter JS accepts: an object with
    /// `async generateNarrative(frame)`.
    public protocol GemmaNarrativeRuntime: Sendable {
        func generateNarrative(frame: HandoverNarrativePrompt.HandoverNarrativeFrame) async throws -> ModelNarrativeResult
    }

    /// The result a `GemmaNarrativeRuntime` returns. Mirrors the JS shape
    /// `{ ok, narrative, reason, confidence, fallback, fallbackReason, violations }`.
    public struct ModelNarrativeResult: Sendable {
        public let ok: Bool
        public let narrative: String
        public let reason: String?
        public let confidence: Double?
        public let fallback: Bool
        public let fallbackReason: String?
        public let violations: [String]

        public init(
            ok: Bool,
            narrative: String,
            reason: String? = nil,
            confidence: Double? = nil,
            fallback: Bool = false,
            fallbackReason: String? = nil,
            violations: [String] = []
        ) {
            self.ok = ok
            self.narrative = narrative
            self.reason = reason
            self.confidence = confidence
            self.fallback = fallback
            self.fallbackReason = fallbackReason
            self.violations = violations
        }
    }

    // MARK: - Result types

    /// Output of `generateHandoverNarrative` (JS:33-103). Never throws.
    public struct HandoverNarrativeResult: Sendable {
        public let text: String
        public let json: JSONValue
        public let narrative: String
        public let intent: String
        public let source: String
        public let fallback: Bool
        public let fallbackReason: String?
        public let violations: [String]
        public let action: NormalizedAction?
        public let confidence: Double?

        public init(
            text: String,
            json: JSONValue,
            narrative: String,
            intent: String,
            source: String,
            fallback: Bool,
            fallbackReason: String?,
            violations: [String],
            action: NormalizedAction?,
            confidence: Double?
        ) {
            self.text = text
            self.json = json
            self.narrative = narrative
            self.intent = intent
            self.source = source
            self.fallback = fallback
            self.fallbackReason = fallbackReason
            self.violations = violations
            self.action = action
            self.confidence = confidence
        }
    }

    /// Output of `validateHandoverNarrative` (JS:107-158).
    public struct HandoverNarrativeValidation: Sendable {
        public let ok: Bool
        public let violations: [String]
        public let action: NormalizedAction?

        public init(ok: Bool, violations: [String], action: NormalizedAction?) {
            self.ok = ok
            self.violations = violations
            self.action = action
        }
    }

    // MARK: - Inputs

    /// Inputs to `generateHandoverNarrative`.
    public struct GenerateInputs {
        public let logInput: JSONValue?
        public let state: JSONValue
        public let options: JSONValue
        public let report: HandoverReportGenerator.HandoverReport?
        public let runtime: (any GemmaNarrativeRuntime)?
        public let sessionId: String?

        public init(
            logInput: JSONValue? = nil,
            state: JSONValue = .object([:]),
            options: JSONValue = .object([:]),
            report: HandoverReportGenerator.HandoverReport? = nil,
            runtime: (any GemmaNarrativeRuntime)? = nil,
            sessionId: String? = nil
        ) {
            self.logInput = logInput
            self.state = state
            self.options = options
            self.report = report
            self.runtime = runtime
            self.sessionId = sessionId
        }
    }

    // MARK: - generateHandoverNarrative (JS:33-103)

    /// Orchestrates the S9 narrative. Never throws; always resolves to a result
    /// whose `narrative` is safe to speak/show: either a validated Gemma narrative,
    /// or the deterministic template text.
    public static func generateHandoverNarrative(
        inputs: GenerateInputs,
        knowledge: KnowledgeBase = KnowledgeBaseLoader.shared,
        clock: Clock = SystemClock()
    ) async -> HandoverNarrativeResult {
        let resolvedReport = inputs.report
            ?? HandoverReportGenerator.generateHandoverReport(
                logInput: inputs.logInput ?? .object([:]),
                state: inputs.state,
                options: inputs.options
            )
        let reportJson = encodeToJSONValue(resolvedReport.json) ?? .object([:])
        let reportText = resolvedReport.text

        let resolvedSessionId = inputs.sessionId
            ?? reportJson["session_id"]?.stringValue
            ?? inputs.state["session_id"]?.stringValue
            ?? nil

        let frame = HandoverNarrativePrompt.buildHandoverNarrativeFrame(
            reportJson: reportJson,
            knowledge: knowledge,
            options: HandoverNarrativePrompt.Options(
                sourceText: reportText,
                sessionId: resolvedSessionId
            )
        )

        guard let runtime = inputs.runtime else {
            return templateFallbackResult(
                reportText: reportText,
                reportJson: reportJson,
                reason: "no_runtime",
                violations: []
            )
        }

        let modelResult: ModelNarrativeResult
        do {
            modelResult = try await runtime.generateNarrative(frame: frame)
        } catch {
            return templateFallbackResult(
                reportText: reportText,
                reportJson: reportJson,
                reason: error.localizedDescription,
                violations: []
            )
        }

        let narrative = pickModelNarrative(modelResult)
        if !modelResult.ok || modelResult.fallback || narrative.isEmpty {
            let reason = modelResult.fallbackReason
                ?? modelResult.reason
                ?? "gemma_unavailable"
            return templateFallbackResult(
                reportText: reportText,
                reportJson: reportJson,
                reason: reason,
                violations: modelResult.violations
            )
        }

        let validation = validateHandoverNarrative(
            narrative,
            reportJson: reportJson,
            reportText: reportText,
            facts: frame.facts,
            state: inputs.state,
            sessionId: resolvedSessionId,
            now: clock.nowISO8601(),
            knowledge: knowledge
        )

        if !validation.ok {
            return templateFallbackResult(
                reportText: reportText,
                reportJson: reportJson,
                reason: "narrative_validation_failed",
                violations: validation.violations
            )
        }

        let confidence: Double? = {
            guard let c = modelResult.confidence, c.isFinite else { return nil }
            return c
        }()

        return HandoverNarrativeResult(
            text: reportText,
            json: reportJson,
            narrative: narrative,
            intent: HandoverNarrativePrompt.handoverNarrativeIntent,
            source: "gemma_agent",
            fallback: false,
            fallbackReason: nil,
            violations: [],
            action: validation.action,
            confidence: confidence
        )
    }

    // MARK: - validateHandoverNarrative (JS:107-158)

    /// Runs BOTH hard guards: the number allow-set check and the ActionValidator
    /// (forbidden speech + `handover_summary_patch` intent).
    public static func validateHandoverNarrative(
        _ narrative: String,
        reportJson: JSONValue,
        reportText: String,
        facts: JSONValue,
        state: JSONValue,
        sessionId: String?,
        now: String,
        knowledge: KnowledgeBase = KnowledgeBaseLoader.shared
    ) -> HandoverNarrativeValidation {
        var violations: [String] = []
        let trimmed = narrative.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            return HandoverNarrativeValidation(ok: false, violations: ["empty_narrative"], action: nil)
        }

        let allowedNumbers = collectAllowedNumberTokens(
            reportJson: reportJson, reportText: reportText, facts: facts
        )
        let fabricated = findFabricatedNumbers(trimmed, allowed: allowedNumbers)
        if !fabricated.isEmpty {
            violations.append("fabricated_numbers:\(fabricated.joined(separator: ","))")
        }

        if let regex = try? NSRegularExpression(pattern: corruptTextPattern, options: []) {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if regex.firstMatch(in: trimmed, range: range) != nil {
                violations.append("corrupt_text")
            }
        }

        // Build the candidate and validator state.
        let resolvedSessionId = sessionId
            ?? reportJson["session_id"]?.stringValue
            ?? state["session_id"]?.stringValue
            ?? "sess_unknown"
        let candidate = toHandoverCandidate(
            narrative: trimmed,
            sessionId: resolvedSessionId,
            now: now
        )
        let stage = AgentStage(rawValue: HandoverNarrativePrompt.handoverNarrativeStage) ?? .s9Handover
        let validatorStateDict: [String: JSONValue] = [
            "current_stage": .string(HandoverNarrativePrompt.handoverNarrativeStage),
            "session_id": .string(resolvedSessionId),
            "allowed_intents": .array(knowledge.gemmaAllowedIntents(stage: stage).map { .string($0) })
        ]

        let actionValidation: ValidationResult
        do {
            let stateData = try JSONEncoder().encode(validatorStateDict)
            let decodedState = try JSONDecoder().decode(ValidatorState.self, from: stateData)
            let candidateData = try JSONEncoder().encode(candidate)
            let decodedCandidate = try JSONDecoder().decode(ActionCandidate.self, from: candidateData)
            actionValidation = ActionValidator.validate(
                candidate: decodedCandidate,
                state: decodedState,
                options: ValidationOptions(clock: SystemClock(), knowledge: knowledge)
            )
        } catch {
            // Should not happen for our synthetic input; treat as blocked.
            return HandoverNarrativeValidation(
                ok: false,
                violations: violations + ["normalization_error"],
                action: nil
            )
        }

        // Enforce every ActionValidator guard EXCEPT the realtime-only length cap.
        let blockingViolations = actionValidation.violations.filter { $0 != realtimeOnlyViolation }
        violations.append(contentsOf: blockingViolations)

        if !violations.isEmpty {
            return HandoverNarrativeValidation(
                ok: false,
                violations: violations,
                action: actionValidation.ok ? actionValidation.action : nil
            )
        }

        // No blocking violations remain. When validateAction failed ONLY due to the
        // intentionally-ignored length cap, its `.action` is a blocked fallback we
        // must not surface, so rebuild the validated handover action from the candidate.
        let action: NormalizedAction
        if actionValidation.ok {
            action = actionValidation.action
        } else {
            do {
                let stateData = try JSONEncoder().encode(validatorStateDict)
                let decodedState = try JSONDecoder().decode(ValidatorState.self, from: stateData)
                let candidateData = try JSONEncoder().encode(candidate)
                let decodedCandidate = try JSONDecoder().decode(ActionCandidate.self, from: candidateData)
                action = ActionValidator.normalize(
                    candidate: decodedCandidate,
                    state: decodedState,
                    options: ValidationOptions(clock: SystemClock(), knowledge: knowledge)
                )
            } catch {
                return HandoverNarrativeValidation(
                    ok: false,
                    violations: ["normalization_error"],
                    action: nil
                )
            }
        }

        return HandoverNarrativeValidation(ok: true, violations: [], action: action)
    }

    // MARK: - collectAllowedNumberTokens (JS:169-175)

    /// Builds the set of numeric values Gemma is allowed to mention. Sources, by
    /// design, are exactly the structured report:
    ///   - numeric-typed fields anywhere in the report JSON (skip strings so ISO
    ///     timestamps / ids do not silently widen the allow-set),
    ///   - every digit run in the deterministic report text,
    ///   - the curated facts injected into the model prompt (numbers AND the digits
    ///     inside curated strings like the computed CPR duration).
    public static func collectAllowedNumberTokens(
        reportJson: JSONValue, reportText: String, facts: JSONValue
    ) -> Set<Double> {
        var allowed = Set<Double>()
        collectNumbers(reportJson, into: &allowed, includeStringDigits: false)
        addDigitRuns(reportText, into: &allowed)
        collectNumbers(facts, into: &allowed, includeStringDigits: true)
        return allowed
    }

    // MARK: - findFabricatedNumbers (JS:180-193)

    /// Returns the raw numeric tokens in the narrative that are NOT present in the
    /// allow-set. Comparison is by numeric value so "06" and "6" match, and "110"
    /// and "110.0" match.
    public static func findFabricatedNumbers(
        _ narrative: String, allowed: Set<Double>
    ) -> [String] {
        var offenders: [String] = []
        guard let regex = try? NSRegularExpression(pattern: decimalNumberPattern, options: []) else {
            return offenders
        }
        let text = narrative
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        regex.enumerateMatches(in: text, range: range) { match, _, _ in
            guard let match = match,
                  let r = Range(match.range, in: text) else { return }
            let token = String(text[r])
            guard let value = Double(token), value.isFinite else { return }
            if !allowed.contains(value) {
                offenders.append(token)
            }
        }
        return offenders
    }

    // MARK: - Private helpers

    /// `toHandoverCandidate` (JS:195-219). Builds the candidate action dict that
    /// gets fed to `ActionValidator.validate`.
    private static func toHandoverCandidate(
        narrative: String, sessionId: String, now: String?
    ) -> [String: JSONValue] {
        var candidate: [String: JSONValue] = [
            "session_id": .string(sessionId),
            "stage": .string(HandoverNarrativePrompt.handoverNarrativeStage),
            "intent": .string(HandoverNarrativePrompt.handoverNarrativeIntent),
            "source": .string("gemma_agent"),
            "priority": .string("normal"),
            "tts": .object([
                "text": .string(narrative),
                "tone": .string("calm_firm"),
                "speed": .string("normal"),
                "interrupt_policy": .string("queue")
            ]),
            "ui": .object([
                "main_text": .string("交接报告"),
                "secondary_text": .string("向急救员交接关键信息")
            ]),
            "reason_codes": .array([.string("handover_narrative")]),
            "log_event": .object([
                "type": .string(HandoverNarrativePrompt.handoverNarrativeIntent),
                "detail": .string("gemma_handover_narrative")
            ])
        ]
        if let now = now {
            candidate["timestamp"] = .string(now)
        }
        return candidate
    }

    /// `templateFallbackResult` (JS:221-234).
    private static func templateFallbackResult(
        reportText: String,
        reportJson: JSONValue,
        reason: String,
        violations: [String]
    ) -> HandoverNarrativeResult {
        HandoverNarrativeResult(
            text: reportText,
            json: reportJson,
            narrative: reportText,
            intent: HandoverNarrativePrompt.handoverNarrativeIntent,
            source: "template_fallback",
            fallback: true,
            fallbackReason: reason,
            violations: violations,
            action: nil,
            confidence: nil
        )
    }

    /// `pickModelNarrative` (JS:236-248). Picks `narrative` then `text`, trimmed.
    private static func pickModelNarrative(_ modelResult: ModelNarrativeResult) -> String {
        let candidate = modelResult.narrative
        return candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `collectNumbers` (JS:250-277). Recurses into the JSON value, collecting
    /// numbers. For strings, only adds digit runs when `includeStringDigits` is
    /// true (facts pass true; reportJson passes false).
    private static func collectNumbers(
        _ value: JSONValue, into set: inout Set<Double>, includeStringDigits: Bool
    ) {
        switch value {
        case .int(let i):
            set.insert(Double(i))
        case .double(let d) where d.isFinite:
            set.insert(d)
        case .string(let s):
            if includeStringDigits {
                addDigitRuns(s, into: &set)
            }
        case .array(let items):
            for item in items {
                collectNumbers(item, into: &set, includeStringDigits: includeStringDigits)
            }
        case .object(let dict):
            for item in dict.values {
                collectNumbers(item, into: &set, includeStringDigits: includeStringDigits)
            }
        case .null, .bool:
            break
        case .double:
            // NaN / infinity — skip, matching JS Number.isFinite guard.
            break
        }
    }

    /// `addDigitRuns` (JS:279-290). Extracts all `\d+(?:\.\d+)?` matches from text.
    private static func addDigitRuns(_ text: String, into set: inout Set<Double>) {
        guard let regex = try? NSRegularExpression(pattern: decimalNumberPattern, options: []) else { return }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        regex.enumerateMatches(in: text, range: range) { match, _, _ in
            guard let match = match,
                  let r = Range(match.range, in: text) else { return }
            let token = String(text[r])
            guard let value = Double(token), value.isFinite else { return }
            set.insert(value)
        }
    }

    /// Encodes an `Encodable` to `JSONValue` via a Data round-trip.
    private static func encodeToJSONValue<T: Encodable>(_ value: T) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
