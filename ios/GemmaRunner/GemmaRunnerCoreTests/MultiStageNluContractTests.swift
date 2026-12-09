import Foundation
import Testing
@testable import GemmaRunnerCore

@Suite("Multi-stage Gemma NLU contract")
struct MultiStageNluContractTests {
    private var nluOn: EdgeGemmaFeatureFlags {
        EdgeGemmaFeatureFlags(enabled: true, nluEnabled: true)
    }

    @Test("Every approved stage prompt fits 512 tokens at the 60-character cap")
    func allStagePromptsFit() throws {
        let policy = try GemmaStageNluPolicy.loadBundled()
        for (stageName, stagePolicy) in policy.stages {
            let prompt = SeamPromptBuilder.nluPrompt(
                stage: stageName,
                transcript: String(repeating: "患", count: 60),
                policy: stagePolicy,
                noMatchLabel: policy.noMatchLabel
            )
            #expect(
                PromptTokenGuard.estimateTokenCount(prompt) <= EngineBudget.nluPromptTokenBudget,
                "\(stageName) prompt over budget"
            )
            #expect(prompt.contains(stagePolicy.promptFocus))
            for intent in stagePolicy.intents {
                #expect(prompt.contains("\(intent.label)=\(intent.description)"))
            }
        }
    }

    @Test("Prompt contains only the current stage labels")
    func promptIsStageScoped() throws {
        let policy = try GemmaStageNluPolicy.loadBundled()
        let s2 = try #require(policy.stage(named: "S2_CHECK_RESPONSE"))
        let prompt = SeamPromptBuilder.nluPrompt(
            stage: "S2_CHECK_RESPONSE",
            transcript: "叫拍后没有动静",
            policy: s2,
            noMatchLabel: policy.noMatchLabel
        )

        #expect(prompt.contains("patient_unresponsive"))
        #expect(prompt.contains("patient_responsive"))
        #expect(!prompt.contains("no_normal_breathing"))
        #expect(!prompt.contains("emergency_called"))
    }

    @Test("Guard accepts an exact label and a fenced exact label")
    func guardAcceptsOnlyExactLabels() {
        let allowed = ["patient_unresponsive", "patient_responsive"]
        #expect(NluResponseGuard.validate(rawText: "patient_unresponsive", allowedIntents: allowed).accepted)
        #expect(NluResponseGuard.validate(rawText: "```\npatient_unresponsive\n```", allowedIntents: allowed).accepted)
    }

    @Test(arguments: [
        "结论是 patient_unresponsive",
        "patient_unresponsive because no response",
        "{\"intent\":\"patient_unresponsive\"}",
        "patient_unresponsive\npatient_responsive",
        "patient_unresponsive / patient_responsive",
        "tool_actions: patient_unresponsive",
    ])
    func guardRejectsExplanationsJsonMultipleLabelsAndDangerousTokens(raw: String) {
        let decision = NluResponseGuard.validate(
            rawText: raw,
            allowedIntents: ["patient_unresponsive", "patient_responsive"]
        )
        #expect(!decision.accepted)
    }

    @Test("The none label is a no-match rather than a business intent")
    func noneIsNoMatch() {
        let decision = NluResponseGuard.validate(
            rawText: "none",
            allowedIntents: ["patient_unresponsive", "patient_responsive"],
            noMatchLabel: "none"
        )
        #expect(!decision.accepted)
        #expect(decision.reasons == ["no_match"])
    }

    @Test("Engine attributes disabled, invalid, stage-disabled, no-match and guard rejection")
    func engineOutcomesAreAttributed() async {
        let disabled = GemmaNLUEngine(
            runner: RecordingRunner(results: []), flags: .DISABLED
        )
        let disabledResult = await disabled.resolveIntent(
            LiveNluRequest(transcript: "没有反应", stage: "S2_CHECK_RESPONSE")
        )
        #expect(disabledResult.outcome == .disabled)

        let active = GemmaNLUEngine(
            runner: RecordingRunner(results: [
                EdgeInferenceResult(ok: true, text: "none", latencyMs: 50),
                EdgeInferenceResult(ok: true, text: "解释 patient_unresponsive", latencyMs: 60),
            ]),
            flags: nluOn
        )
        let invalid = await active.resolveIntent(LiveNluRequest(transcript: " ", stage: "S2_CHECK_RESPONSE"))
        #expect(invalid.outcome == .invalidRequest)
        let stageDisabled = await active.resolveIntent(LiveNluRequest(transcript: "问题", stage: "S4_SUSPECTED_ARREST"))
        #expect(stageDisabled.outcome == .stageDisabled)
        let noMatch = await active.resolveIntent(LiveNluRequest(transcript: "不确定", stage: "S2_CHECK_RESPONSE"))
        #expect(noMatch.outcome == .noMatch)
        let rejected = await active.resolveIntent(LiveNluRequest(transcript: "完全没动静", stage: "S2_CHECK_RESPONSE"))
        #expect(rejected.outcome == .guardRejected)
        #expect(rejected.reason == "intent_not_matched")
    }

    @Test("Coordinator cache keys isolate the same transcript across stages")
    func coordinatorCacheIsStageAware() async throws {
        let coordinator = NluCoordinator()
        let transcript = "可以了"
        let s2Key = try #require(await coordinator.beginResolve(transcript, stage: "S2_CHECK_RESPONSE", nowMs: 0))
        let s6Key = try #require(await coordinator.beginResolve(transcript, stage: "S6_CPR_READY", nowMs: 0))

        #expect(s2Key == "S2_CHECK_RESPONSE\u{001F}可以了")
        #expect(s6Key == "S6_CPR_READY\u{001F}可以了")
        await coordinator.completeResolve(
            key: s2Key,
            match: FastIntentMatch(intent: "patient_responsive", confidence: 0.7),
            nowMs: 1
        )
        await coordinator.completeResolve(
            key: s6Key,
            match: FastIntentMatch(intent: "continue_cpr", confidence: 0.7),
            nowMs: 1
        )

        let s2 = await coordinator.cachedIntent(transcript, stage: "S2_CHECK_RESPONSE", nowMs: 2)
        let s6 = await coordinator.cachedIntent(transcript, stage: "S6_CPR_READY", nowMs: 2)
        let s7 = await coordinator.cachedIntent(transcript, stage: "S7_CPR_LOOP", nowMs: 2)
        #expect(s2?.intent == "patient_responsive")
        #expect(s6?.intent == "continue_cpr")
        #expect(s7 == nil)
    }
}
