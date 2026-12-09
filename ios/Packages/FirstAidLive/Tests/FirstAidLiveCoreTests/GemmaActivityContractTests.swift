import Testing
import FirstAidDomain

@testable import FirstAidLiveCore

@Suite("Gemma live activity contracts")
struct GemmaActivityContractTests {
    @Test("Intent candidate carries stage-aware disposition and expiry")
    func candidateContract() {
        let candidate = GemmaIntentCandidate(
            id: "candidate-1",
            transcript: " 和120那边已经保持通话了 ",
            stage: .s5CallEmergency,
            intent: .emergencyCalled,
            disposition: .confirm,
            confidence: 0.82,
            latencyMs: 411,
            createdAtMs: 1_000,
            expiresAtMs: 9_000
        )

        #expect(candidate.id == "candidate-1")
        #expect(candidate.stage == .s5CallEmergency)
        #expect(candidate.intent == .emergencyCalled)
        #expect(candidate.disposition == .confirm)
        #expect(candidate.expiresAtMs - candidate.createdAtMs == 8_000)
    }

    @Test("Pending confirmation owns the candidate and prompt")
    func pendingConfirmationContract() {
        let candidate = makeCandidate()
        let pending = PendingGemmaConfirmation(
            id: "pending-1",
            candidate: candidate,
            prompt: "我理解为已经与 120 保持通话，对吗？",
            expiresAtMs: candidate.expiresAtMs
        )

        #expect(pending.candidate.id == candidate.id)
        #expect(pending.expiresAtMs == 9_000)
    }

    @Test("Unified event represents a confirmation-required stage intent")
    func activityEventContract() {
        let event = GemmaActivityEvent(
            id: "activity-1",
            timestampMs: 1_500,
            kind: .stageIntent,
            stage: .s5CallEmergency,
            status: .confirmationRequired,
            latencyMs: 411,
            label: "emergency_called",
            disposition: .confirm,
            reason: nil
        )

        #expect(event.kind == .stageIntent)
        #expect(event.status == .confirmationRequired)
        #expect(event.disposition == .confirm)
    }

    @Test("Confirmed Gemma event is fully attributed and scored one")
    func confirmedEventContract() {
        let event = PerceptionEventFactory(
            sessionID: "session-1",
            clock: MutableClock(epochMs: 1_000),
            idGenerator: SequentialIDGenerator()
        ).userConfirmedGemma(candidate: makeCandidate(), confirmationMethod: "voice")

        #expect(event.source == .userConfirmedGemma)
        #expect(event.userInput?.intent == .emergencyCalled)
        #expect(event.userInput?.confidence == 1.0)
        #expect(event.metadata["gemma_candidate_id"]?.stringValue == "candidate-1")
        #expect(event.metadata["gemma_model_intent"]?.stringValue == "emergency_called")
        #expect(event.metadata["gemma_original_transcript"]?.stringValue == "和120保持通话了")
        #expect(event.metadata["gemma_confirmation_method"]?.stringValue == "voice")
    }

    private func makeCandidate() -> GemmaIntentCandidate {
        GemmaIntentCandidate(
            id: "candidate-1",
            transcript: "和120保持通话了",
            stage: .s5CallEmergency,
            intent: .emergencyCalled,
            disposition: .confirm,
            confidence: 0.8,
            latencyMs: 411,
            createdAtMs: 1_000,
            expiresAtMs: 9_000
        )
    }
}
