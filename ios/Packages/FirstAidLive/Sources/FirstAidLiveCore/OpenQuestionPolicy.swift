import Foundation
import FirstAidDomain
import FirstAidKnowledge
import FirstAidRouting

/// The six deliberately narrow domains supported by feature C in v1.
public enum OpenQuestionCategory: String, CaseIterable, Codable, Sendable {
    case cause
    case bystanderRoles = "bystander_roles"
    case aedAssistance = "aed_assistance"
    case waitingForEms = "waiting_for_ems"
    case notifyFamily = "notify_family"
    case rescuerDistress = "rescuer_distress"
}

/// A read-only answer decision. Nothing here can be converted into a perception
/// event, intent, session fact, stage transition, or tool action.
public struct OpenQuestionPlan: Equatable, Sendable {
    public let questionID: String
    public let question: String
    public let stage: AgentStage
    public let category: OpenQuestionCategory?
    public let ruleAnswer: String
    public let supplementFocus: String
    public let allowedAnchors: [String]
    public let forbiddenTerms: [String]
    public let modelEligible: Bool
    public let isCprLive: Bool
    public let createdAtMs: Int64
    public let speechExpiresAtMs: Int64
    public let visibleExpiresAtMs: Int64

    public init(
        questionID: String,
        question: String,
        stage: AgentStage,
        category: OpenQuestionCategory?,
        ruleAnswer: String,
        supplementFocus: String,
        allowedAnchors: [String],
        forbiddenTerms: [String],
        modelEligible: Bool,
        isCprLive: Bool,
        createdAtMs: Int64,
        speechExpiresAtMs: Int64,
        visibleExpiresAtMs: Int64
    ) {
        self.questionID = questionID
        self.question = question
        self.stage = stage
        self.category = category
        self.ruleAnswer = ruleAnswer
        self.supplementFocus = supplementFocus
        self.allowedAnchors = allowedAnchors
        self.forbiddenTerms = forbiddenTerms
        self.modelEligible = modelEligible
        self.isCprLive = isCprLive
        self.createdAtMs = createdAtMs
        self.speechExpiresAtMs = speechExpiresAtMs
        self.visibleExpiresAtMs = visibleExpiresAtMs
    }
}

/// Pure policy gate for controlled open questions.
///
/// A deterministic intent always wins. In particular, the existing `ask_*`
/// routes are never answered twice and clinical facts never enter this channel.
public struct OpenQuestionPolicy: Sendable {
    public struct Table: Sendable {
        struct CategoryRule: Sendable {
            let category: OpenQuestionCategory
            let priority: Int
            let stages: Set<AgentStage>
            let triggers: [String]
            let questionRequired: Bool
            let ruleAnswer: String
            let cprRuleAnswer: String
            let supplementFocus: String
            let allowedAnchors: [String]
            let forbiddenTerms: [String]
        }

        let visibleTtlMs: Int64
        let speechTtlMs: Int64
        let questionMarkers: [String]
        let diagnosticTerms: [String]
        let outOfScopeTerms: [String]
        let globalForbiddenTerms: [String]
        let fallbackAnswer: String
        let cprFallbackAnswer: String
        let stageSteps: [AgentStage: String]
        let categories: [CategoryRule]

        public static let shared = Table(raw: loadRaw())

        public var isAvailable: Bool {
            Set(categories.map(\.category)) == Set(OpenQuestionCategory.allCases)
        }

        public var authoredCategories: [OpenQuestionCategory] {
            categories.map(\.category)
        }

        init(raw: JSONValue?) {
            let policy = raw?["policy"] ?? .object([:])
            visibleTtlMs = Int64(policy["visible_ttl_ms"]?.intValue ?? 15_000)
            speechTtlMs = Int64(policy["speech_ttl_ms"]?.intValue ?? 5_000)
            questionMarkers = Self.strings(policy["question_markers"])
            diagnosticTerms = Self.strings(policy["diagnostic_terms"])
            outOfScopeTerms = Self.strings(policy["out_of_scope_terms"])
            globalForbiddenTerms = Self.strings(policy["global_forbidden_terms"])

            let fallback = raw?["safe_fallback"] ?? .object([:])
            fallbackAnswer = fallback["rule_answer"]?.stringValue
                ?? "{current_step}，不能判断时保持120通话。"
            cprFallbackAnswer = fallback["cpr_rule_answer"]?.stringValue
                ?? "继续按压，不能判断的问题交给120急救人员。"

            var steps: [AgentStage: String] = [:]
            for (rawStage, value) in raw?["stage_steps"]?.objectValue ?? [:] {
                guard let stage = AgentStage(rawValue: rawStage),
                      let text = value.stringValue, !text.isEmpty else { continue }
                steps[stage] = text
            }
            stageSteps = steps

            var parsed: [CategoryRule] = []
            for (rawCategory, value) in raw?["categories"]?.objectValue ?? [:] {
                guard let category = OpenQuestionCategory(rawValue: rawCategory),
                      let answer = value["rule_answer"]?.stringValue,
                      let cprAnswer = value["cpr_rule_answer"]?.stringValue,
                      let focus = value["supplement_focus"]?.stringValue else { continue }
                parsed.append(CategoryRule(
                    category: category,
                    priority: value["priority"]?.intValue ?? 1_000,
                    stages: Set(Self.strings(value["stages"]).compactMap(AgentStage.init(rawValue:))),
                    triggers: Self.strings(value["triggers"]).map(Self.normalize),
                    questionRequired: value["question_required"]?.boolValue ?? true,
                    ruleAnswer: answer,
                    cprRuleAnswer: cprAnswer,
                    supplementFocus: focus,
                    allowedAnchors: Self.strings(value["allowed_anchors"]).map(Self.normalize),
                    forbiddenTerms: Self.strings(value["forbidden_terms"])
                ))
            }
            categories = parsed.sorted { lhs, rhs in
                lhs.priority == rhs.priority
                    ? lhs.category.rawValue < rhs.category.rawValue
                    : lhs.priority < rhs.priority
            }
        }

        static func strings(_ value: JSONValue?) -> [String] {
            value?.arrayValue?.compactMap(\.stringValue).filter { !$0.isEmpty } ?? []
        }

        static func normalize(_ value: String) -> String {
            value.lowercased().filter { !$0.isWhitespace && !$0.isNewline }
        }

        static func loadRaw() -> JSONValue? {
            let bundle = KnowledgeBaseLoader.resourceBundle
            let url = bundle.url(
                forResource: "open_question_answers",
                withExtension: "json",
                subdirectory: "knowledge"
            ) ?? bundle.url(forResource: "open_question_answers", withExtension: "json")
            guard let url, let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(JSONValue.self, from: data)
        }
    }

    private let table: Table

    public init(table: Table = .shared) {
        self.table = table
    }

    public func plan(
        question: String,
        stage: AgentStage,
        resolved: ResolvedIntent,
        questionID: String,
        nowMs: Int64
    ) -> OpenQuestionPlan? {
        // The deterministic layer owns every recognised fact, flow command, and
        // fixed question. Feature C cannot override or supplement any of them.
        guard resolved.intent == nil else { return nil }

        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = Table.normalize(trimmed)

        let category = matchingCategory(normalized)
        let looksLikeQuestion = table.questionMarkers.contains { normalized.contains(Table.normalize($0)) }
        let distressStatement = category?.category == .rescuerDistress
        guard looksLikeQuestion || distressStatement else { return nil }

        // `AgentStage.isCprStage` also includes S4-S6, where compressions are
        // only imminent. Saying “继续按压” there would falsely claim they have
        // started and could distract from the 120/preparation step.
        let isCprLive = stage == .s7CprLoop || stage == .s8Assistance
        let isUnsafeScope = table.diagnosticTerms.contains { normalized.contains(Table.normalize($0)) }
            || table.outOfScopeTerms.contains { normalized.contains(Table.normalize($0)) }

        guard !isUnsafeScope,
              let category,
              category.stages.contains(stage),
              !category.questionRequired || looksLikeQuestion else {
            return fallback(
                questionID: questionID,
                question: trimmed,
                stage: stage,
                isCprLive: isCprLive,
                nowMs: nowMs
            )
        }

        let currentStep = table.stageSteps[stage] ?? "先按当前急救指令操作"
        let answerTemplate = isCprLive ? category.cprRuleAnswer : category.ruleAnswer
        let answer = answerTemplate.replacingOccurrences(of: "{current_step}", with: currentStep)
        return OpenQuestionPlan(
            questionID: questionID,
            question: trimmed,
            stage: stage,
            category: category.category,
            ruleAnswer: answer,
            supplementFocus: category.supplementFocus,
            allowedAnchors: category.allowedAnchors,
            forbiddenTerms: table.globalForbiddenTerms + category.forbiddenTerms,
            modelEligible: table.isAvailable,
            isCprLive: isCprLive,
            createdAtMs: nowMs,
            speechExpiresAtMs: nowMs + table.speechTtlMs,
            visibleExpiresAtMs: nowMs + table.visibleTtlMs
        )
    }

    private func matchingCategory(_ normalized: String) -> Table.CategoryRule? {
        table.categories.first { rule in
            rule.triggers.contains { normalized.contains($0) }
        }
    }

    private func fallback(
        questionID: String,
        question: String,
        stage: AgentStage,
        isCprLive: Bool,
        nowMs: Int64
    ) -> OpenQuestionPlan {
        let currentStep = table.stageSteps[stage] ?? "先按当前急救指令操作"
        let answer = (isCprLive ? table.cprFallbackAnswer : table.fallbackAnswer)
            .replacingOccurrences(of: "{current_step}", with: currentStep)
        return OpenQuestionPlan(
            questionID: questionID,
            question: question,
            stage: stage,
            category: nil,
            ruleAnswer: answer,
            supplementFocus: "",
            allowedAnchors: [],
            forbiddenTerms: table.globalForbiddenTerms,
            modelEligible: false,
            isCprLive: isCprLive,
            createdAtMs: nowMs,
            speechExpiresAtMs: nowMs + table.speechTtlMs,
            visibleExpiresAtMs: nowMs + table.visibleTtlMs
        )
    }
}
