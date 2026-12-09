import FirstAidDomain
import FirstAidRouting
import Testing

@testable import FirstAidLiveCore

@Suite("Terminal partial recovery policy")
struct TerminalPartialRecoveryPolicyTests {
    @Test("ordinary finals default to the system origin")
    func systemFinalIsTheDefaultOrigin() {
        let final = SpeechRecognitionFinal(
            turnID: 1, text: "现场安全", confidence: nil
        )

        #expect(final.origin == .systemFinal)
    }

    @Test("the current S1 deterministic answer may recover with NLU disabled")
    func acceptsCurrentStageRegexAnswerWithoutNlu() {
        let resolved = IntentResolver.resolve(
            transcript: "现场安全",
            stage: .s1SceneSafe,
            options: IntentResolver.Options()
        )

        #expect(resolved.intent == Intent("scene_safe"))
        #expect(resolved.source == .regex)
        #expect(resolved.escalationReason == .nluDisabled)
        #expect(
            TerminalPartialRecoveryPolicy.evaluate(
                resolved: resolved, stage: .s1SceneSafe
            ) == .accept
        )
    }

    @Test("the same deterministic intent is refused when the screen asks another question")
    func rejectsOffStageIntent() {
        let resolved = IntentResolver.resolve(
            transcript: "现场安全",
            stage: .s2CheckResponse,
            options: IntentResolver.Options()
        )

        #expect(resolved.intent == Intent("scene_safe"))
        #expect(
            TerminalPartialRecoveryPolicy.evaluate(
                resolved: resolved, stage: .s2CheckResponse
            ) == .reject(.offStageIntent)
        )
    }

    @Test("a turn that requires Gemma is refused even before model invocation")
    func rejectsModelRequiredResolution() {
        let resolved = IntentResolver.resolve(
            transcript: "他现在这个样子我也说不好",
            stage: .s1SceneSafe,
            options: IntentResolver.Options(intentNluEnabled: true)
        )

        #expect(resolved.escalated)
        #expect(
            TerminalPartialRecoveryPolicy.evaluate(
                resolved: resolved, stage: .s1SceneSafe
            ) == .reject(.requiresModel)
        )
    }

    @Test("a phonetic fuzzy hit is too permissive for an empty-terminal recovery")
    func rejectsPhoneticFuzzySource() {
        let intent = Intent("scene_safe")
        let classification = IntentClassification(
            intent: intent, score: 0.9,
            candidates: [IntentCandidate(intent: intent, score: 0.9, ruleIndex: 0)]
        )
        let resolved = ResolvedIntent(
            intent: intent,
            rawIntent: intent,
            slots: [:],
            confidence: 0.9,
            source: .phoneticFuzzy,
            needsClarification: false,
            escalated: false,
            classification: classification,
            rawClassification: classification,
            escalationReason: .phoneticFuzzyFastPath,
            fallbackReason: nil
        )

        #expect(
            TerminalPartialRecoveryPolicy.evaluate(
                resolved: resolved, stage: .s1SceneSafe
            ) == .reject(.unapprovedSource)
        )
    }
}
