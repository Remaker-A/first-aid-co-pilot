import FirstAidDomain
import FirstAidRouting
import Testing
@testable import FirstAidLiveCore

/// The competition wording is intentionally outside every deterministic net.
/// If a future synonym-table expansion captures one of these phrases, the demo
/// would stop proving that Gemma performed the understanding step.
@Suite("Gemma fixed demo script contract")
struct DemoScriptContractTests {
    private let options = IntentResolver.Options(
        intentNluEnabled: true,
        paraphraseRecovery: .gemmaDemo
    )

    @Test(
        "the four NLU showcase utterances remain deterministic misses",
        arguments: [
            (AgentStage.s2CheckResponse, "我已经拍肩叫过他了，整个人还是毫无动静"),
            (AgentStage.s3CheckBreathing, "盯着胸口看了十秒，完全看不到规律起伏"),
            (AgentStage.s5CallEmergency, "和120那边已经保持通话了"),
            (AgentStage.s6CprReady, "双手都摆到胸口中间了，可以照着节拍来了"),
        ]
    )
    func showcasePhraseRequiresGemma(stage: AgentStage, transcript: String) {
        let result = IntentResolver.resolve(
            transcript: transcript,
            stage: stage,
            options: options
        )
        #expect(result.intent == nil, "\(stage.rawValue): \(result.intent?.rawValue ?? "nil")")
        #expect(result.escalated, "\(stage.rawValue) must reach Gemma")
        #expect(LiveNluTurnPolicy.shouldResolveInBackground(result))
    }
}
