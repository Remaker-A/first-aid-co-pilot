import Testing

@testable import FirstAidLiveCore

@Suite("Terminal partial candidate")
struct TerminalPartialCandidateTests {
    private let candidate = TerminalPartialCandidate(minimumStableMs: 1_000)

    @Test("an empty terminal recovers a partial stable for exactly one second")
    func recoversAtBoundary() throws {
        let final = try #require(
            candidate.final(
                turnID: 1,
                terminalText: "",
                lastPartial: " 现场安全 ",
                lastPartialChangedAtMs: 1_000,
                endpointAtMs: 2_000,
                confidence: 0.99
            )
        )

        #expect(final.text == "现场安全")
        #expect(final.confidence == nil)
        #expect(final.origin == .terminalPartialRecovery)
    }

    @Test("999 milliseconds is not stable enough to recover")
    func rejectsBelowBoundary() {
        let final = candidate.final(
            turnID: 2,
            terminalText: "",
            lastPartial: "现场",
            lastPartialChangedAtMs: 1_001,
            endpointAtMs: 2_000,
            confidence: nil
        )

        #expect(final == nil)
    }

    @Test("an empty or unstamped partial never becomes a final")
    func rejectsMissingEvidence() {
        #expect(
            candidate.final(
                turnID: 3,
                terminalText: "",
                lastPartial: "  ",
                lastPartialChangedAtMs: 1_000,
                endpointAtMs: 2_000,
                confidence: nil
            ) == nil
        )
        #expect(
            candidate.final(
                turnID: 4,
                terminalText: "",
                lastPartial: "现场安全",
                lastPartialChangedAtMs: nil,
                endpointAtMs: 2_000,
                confidence: nil
            ) == nil
        )
        #expect(
            candidate.final(
                turnID: 5,
                terminalText: "",
                lastPartial: "现场安全",
                lastPartialChangedAtMs: 1_000,
                endpointAtMs: nil,
                confidence: nil
            ) == nil
        )
    }

    @Test("a nonempty Apple terminal always wins as a system final")
    func terminalTextWins() throws {
        let final = try #require(
            candidate.final(
                turnID: 6,
                terminalText: " 现场安全。 ",
                lastPartial: "现场",
                lastPartialChangedAtMs: nil,
                endpointAtMs: nil,
                confidence: 0.88
            )
        )

        #expect(final.text == "现场安全。")
        #expect(final.confidence == 0.88)
        #expect(final.origin == .systemFinal)
    }
}
