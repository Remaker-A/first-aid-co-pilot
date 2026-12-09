import Testing
import FirstAidDomain
@testable import FirstAidLiveCore

/// Pins the two suppression rules and the one deliberate hole in them.
///
/// Written against the Kotlin original (`LiveAsrFinalGate.kt`) rather than
/// against this port's own behaviour: every constant below (4000 ms, 0.8, S2 +
/// `patient_unresponsive`) is quoted from there, so a drift in either direction
/// turns these red.
@Suite("ASR final gate")
struct AsrFinalGateTests {

    /// `shouldAccept` is `mutating` -- it has to be, the duplicate window is
    /// state -- and swift-testing's `#expect` macro rewrites its argument into a
    /// closure taking an immutable copy, so calling it inline does not compile.
    /// Every call is therefore bound to a local first.
    private func accept(
        _ gate: inout AsrFinalGate,
        _ text: String,
        mic: MicState = .listening,
        stage: AgentStage = .s2CheckResponse,
        at nowMs: Int64 = 0,
        intent: Intent? = nil,
        confidence: Double? = nil
    ) -> Bool {
        gate.shouldAccept(
            text: text, micState: mic, stage: stage,
            nowMs: nowMs, intent: intent, confidence: confidence
        )
    }

    @Test("Blank and whitespace-only results are dropped")
    func blankIsRejected() {
        var gate = AsrFinalGate()
        let empty = accept(&gate, "")
        let spaces = accept(&gate, "   ")
        // Punctuation alone normalises to empty, so it is blank too.
        let punctuation = accept(&gate, "。。。")
        #expect(!empty)
        #expect(!spaces)
        #expect(!punctuation)
    }

    @Test("The same text inside the 4s window is suppressed, and accepted after it")
    func duplicateWindow() {
        var gate = AsrFinalGate()
        let first = accept(&gate, "他没有反应", at: 1_000)
        let inWindow = accept(&gate, "他没有反应", at: 3_000)
        // Exactly at the boundary is still a duplicate (`<=` in the Kotlin).
        let atBoundary = accept(&gate, "他没有反应", at: 5_000)
        let afterWindow = accept(&gate, "他没有反应", at: 5_001)
        #expect(first)
        #expect(!inWindow)
        #expect(!atBoundary)
        #expect(afterWindow)
    }

    @Test("Punctuation and case differences do not defeat duplicate detection")
    func normalisationCollapsesRepeats() {
        var gate = AsrFinalGate()
        let first = accept(&gate, "他没有反应")
        // The recogniser re-finalising with terminal punctuation is the exact
        // case this normalisation exists for.
        let withPeriod = accept(&gate, "他没有反应。", at: 500)
        let withSpaces = accept(&gate, " 他没有反应 ", at: 800)
        #expect(first)
        #expect(!withPeriod)
        #expect(!withSpaces)
    }

    @Test("A different utterance is never suppressed by the window")
    func differentTextPasses() {
        var gate = AsrFinalGate()
        let first = accept(&gate, "他没有反应")
        let second = accept(&gate, "他没有呼吸", stage: .s3CheckBreathing, at: 100)
        #expect(first)
        #expect(second)
    }

    @Test("Results arriving while the coach speaks are dropped -- that is the coach hearing itself")
    func playbackBlocks() {
        var gate = AsrFinalGate()
        let duringPlayback = accept(&gate, "看他的胸口", mic: .speaking, stage: .s3CheckBreathing)
        // A rejected result must not become the duplicate incumbent, or the
        // rescuer genuinely saying it a moment later would also be dropped.
        let afterPlayback = accept(&gate, "看他的胸口", stage: .s3CheckBreathing, at: 100)
        #expect(!duringPlayback)
        #expect(afterPlayback)
    }

    @Test("A confident unresponsive report at S2 bypasses the playback block")
    func criticalBypass() {
        var gate = AsrFinalGate()
        let bypassed = accept(
            &gate, "他没有反应", mic: .speaking,
            intent: .patientUnresponsive, confidence: 0.8
        )
        #expect(bypassed)
    }

    @Test("The bypass is narrow: wrong stage, wrong intent, or low confidence all still block")
    func criticalBypassIsNarrow() {
        var gate = AsrFinalGate()
        // Just below the 0.8 floor.
        let lowConfidence = accept(
            &gate, "他没有反应", mic: .speaking,
            intent: .patientUnresponsive, confidence: 0.79
        )
        // Right intent, wrong stage.
        let wrongStage = accept(
            &gate, "他没有反应", mic: .speaking, stage: .s3CheckBreathing,
            intent: .patientUnresponsive, confidence: 0.95
        )
        // Right stage, different intent.
        let wrongIntent = accept(
            &gate, "没有呼吸", mic: .speaking,
            intent: .noNormalBreathing, confidence: 0.95
        )
        // No confidence reported at all is treated as 0, not as "trust it".
        let noConfidence = accept(
            &gate, "他没有反应", mic: .speaking,
            intent: .patientUnresponsive, confidence: nil
        )
        #expect(!lowConfidence)
        #expect(!wrongStage)
        #expect(!wrongIntent)
        #expect(!noConfidence)
    }

    @Test("A backwards clock jump does not suppress a legitimate result")
    func clockSkew() {
        var gate = AsrFinalGate()
        let first = accept(&gate, "他没有反应", at: 10_000)
        let afterJump = accept(&gate, "他没有反应", at: 9_000)
        #expect(first)
        #expect(afterJump)
    }

    @Test("reset clears the incumbent so a new session starts clean")
    func resetClears() {
        var gate = AsrFinalGate()
        let first = accept(&gate, "他没有反应")
        gate.reset()
        let afterReset = accept(&gate, "他没有反应", at: 100)
        #expect(first)
        #expect(afterReset)
    }
}
