import Foundation

/// Converts Speech.framework's terminal callback into either its real final or
/// a separately-labelled stable partial recovery candidate.
///
/// This type knows nothing about intents. It only proves the temporal boundary;
/// `TerminalPartialRecoveryPolicy` remains the authority on whether the recovered
/// text may reach clinical routing.
public struct TerminalPartialCandidate: Equatable, Sendable {
    public let minimumStableMs: Int64

    public init(minimumStableMs: Int = 1_000) {
        self.minimumStableMs = Int64(max(0, minimumStableMs))
    }

    public func final(
        turnID: UInt64,
        terminalText: String,
        lastPartial: String,
        lastPartialChangedAtMs: Int64?,
        endpointAtMs: Int64?,
        confidence: Double?
    ) -> SpeechRecognitionFinal? {
        let terminal = terminalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !terminal.isEmpty {
            return SpeechRecognitionFinal(
                turnID: turnID,
                text: terminal,
                confidence: confidence,
                origin: .systemFinal
            )
        }

        let partial = lastPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !partial.isEmpty,
              let lastPartialChangedAtMs,
              let endpointAtMs,
              endpointAtMs >= lastPartialChangedAtMs,
              endpointAtMs - lastPartialChangedAtMs >= minimumStableMs
        else { return nil }

        // Segment confidence belongs to the empty terminal transcription, not
        // the retained partial. Reporting it would make an unscored recovery look
        // clinically measured, so recovery confidence is deliberately nil.
        return SpeechRecognitionFinal(
            turnID: turnID,
            text: partial,
            confidence: nil,
            origin: .terminalPartialRecovery
        )
    }
}
