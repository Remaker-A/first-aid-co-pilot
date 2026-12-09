import Foundation
import FirstAidDomain

/// The loaded, validated knowledge base: Gemma's per-stage intent envelope, the
/// safety phrase whitelist, and the NLU slot configuration.
///
/// Ported from `src/knowledge/knowledgeBase.js`, reading the same JSON files from
/// `Bundle.module` instead of `node:fs`. The files are synced verbatim by
/// `scripts/ios/syncSharedAssets.sh` and must never be edited under `ios/`.
///
/// One deliberate divergence from the Node core: it degrades to empty tables when a
/// file is missing or malformed (`loadJson` returns null on any throw). Here that is
/// a `fatalError` at load time. An empty intent whitelist does not fail closed -- it
/// silently changes what the validator permits, which is a safety property. Crashing
/// on launch is recoverable; a permissive validator discovered mid-CPR is not.
public struct KnowledgeBase: Sendable {
    public let knowledgeVersion: String

    /// Intents always permitted regardless of stage.
    public let globalIntents: [String]
    /// Control intents such as `defer_to_rule_feedback` and `fallback_template`.
    public let specialIntents: [String]
    /// Per-stage Gemma intent whitelist, already unioned with global + special.
    public let allowedIntentsByStage: [String: [String]]
    public let forbiddenIntents: [String]

    /// Tier-2 authority envelope: which intents Gemma may originate autonomously
    /// versus only reword.
    public let gemmaDecisionScopeByStage: [String: GemmaDecisionScope]

    public let safetyPhrasesByStage: [String: [String]]
    public let forbiddenPhrases: [String]
    public let validatorRules: JSONValue
    public let nluSlots: JSONValue
    public let nluConfidenceFloors: [String: Double]
    public let nluStageConfigs: [String: JSONValue]
    public let nluEscalationMarkers: [String: [String]]

    public struct GemmaDecisionScope: Sendable, Equatable {
        public let autonomy: [String]
        public let restricted: [String]
    }

    /// Intent scope, mirroring `getGemmaIntentScope`.
    public enum IntentScope: String, Sendable {
        case autonomy
        case restricted
    }

    /// Fallback classifier for intents absent from the explicit scope table.
    ///
    /// Mirrors `AUTONOMY_INTENT_PATTERN`. Anything not matching is `restricted`, so
    /// the default is the conservative one.
    static let autonomyIntentPattern = try! NSRegularExpression(
        pattern: "^(reassure_rescuer|encourage_rescuer|calm_rescuer|answer_[a-z0-9_]+_question|explain_[a-z0-9_]+)$"
    )
}

// MARK: - Accessors

extension KnowledgeBase {
    /// Gemma's permitted intents at `stage`. Empty for an unknown stage, matching
    /// the Node core -- and an empty whitelist means the validator rejects
    /// everything, which is the safe direction.
    public func gemmaAllowedIntents(stage: AgentStage) -> [String] {
        allowedIntentsByStage[stage.rawValue] ?? []
    }

    public func isGemmaIntentAllowed(_ intent: Intent, stage: AgentStage) -> Bool {
        gemmaAllowedIntents(stage: stage).contains(intent.rawValue)
    }

    public func isIntentForbidden(_ intent: Intent) -> Bool {
        forbiddenIntents.contains(intent.rawValue)
    }

    public func safetyPhrases(stage: AgentStage) -> [String] {
        safetyPhrasesByStage[stage.rawValue] ?? []
    }

    /// Whether Gemma may originate this intent or only reword an existing action.
    /// Port of `getGemmaIntentScope`, including the regex fallback.
    public func gemmaIntentScope(stage: AgentStage, intent: Intent) -> IntentScope {
        let raw = intent.rawValue
        guard !raw.isEmpty else { return .restricted }

        if let scope = gemmaDecisionScopeByStage[stage.rawValue] {
            if scope.autonomy.contains(raw) { return .autonomy }
            if scope.restricted.contains(raw) { return .restricted }
        }

        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        let matches = Self.autonomyIntentPattern.firstMatch(in: raw, range: range) != nil
        return matches ? .autonomy : .restricted
    }

    public func nluStageConfig(stage: AgentStage) -> JSONValue? {
        nluStageConfigs[stage.rawValue]
    }

    /// NLU intents permitted at `stage`. Distinct from the Gemma whitelist: this
    /// governs the edge NLU layer, which is stage-scoped much more tightly.
    public func nluAllowedIntents(stage: AgentStage) -> [String] {
        guard let config = nluStageConfig(stage: stage),
              let intents = config["allowed_intents"]?.arrayValue else { return [] }
        return intents.compactMap(\.stringValue)
    }
}
