import Testing
import FirstAidDomain
@testable import FirstAidLiveCore

@Suite("Gemma confirmation policy")
struct GemmaConfirmationPolicyTests {
    @Test(arguments: ["是", "对", "确认", "没错", "  没错。 "])
    func approvedVoiceVocabulary(text: String) {
        #expect(GemmaConfirmationPolicy.voiceDecision(for: text) == .confirm)
    }

    @Test(arguments: ["不是", "不对", "取消", "听错了", "  不对！ "])
    func rejectedVoiceVocabulary(text: String) {
        #expect(GemmaConfirmationPolicy.voiceDecision(for: text) == .reject)
    }

    @Test(arguments: ["好的", "可以", "继续", "我不知道", "对不起"])
    func unrelatedWordsAreNotConfirmation(text: String) {
        #expect(GemmaConfirmationPolicy.voiceDecision(for: text) == nil)
    }

    @Test("Confirmation expiry is inclusive at eight seconds")
    func expiryBoundary() {
        #expect(!GemmaConfirmationPolicy.isExpired(expiresAtMs: 9_000, nowMs: 8_999))
        #expect(GemmaConfirmationPolicy.isExpired(expiresAtMs: 9_000, nowMs: 9_000))
    }

    @Test("Prompt describes the model reading without replacing the instruction")
    func promptIsIntentSpecific() {
        let candidate = GemmaIntentCandidate(
            id: "c", transcript: "已经和120通话", stage: .s5CallEmergency,
            intent: .emergencyCalled, disposition: .confirm, confidence: 0.7,
            latencyMs: 100, createdAtMs: 1_000, expiresAtMs: 9_000
        )
        #expect(GemmaConfirmationPolicy.prompt(for: candidate).contains("120"))
    }
}
