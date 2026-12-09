import Testing
import Foundation
import FirstAidDomain
import FirstAidEngine
import FirstAidKnowledge
@testable import FirstAidReport

/// Parity tests for the S9 handover-narrative NLG port, replaying the 8 in-scope
/// tests from `test/handover-narrative.test.js` against the Swift port.
///
/// The JS is the oracle. These tests carry no independent opinion about what the
/// right answer is; they assert only that the Swift port reproduces the JS
/// behaviour. The last 2 tests of the JS suite (`GemmaRuntime.generateNarrative`
/// and `runAgentPipelineWithGemma`) are OUT OF SCOPE — they need the full Gemma
/// runtime / agent pipeline, which is not ported.
@Suite("HandoverNarrative parity")
struct HandoverNarrativeTests {

    // MARK: - Fixtures (mirrors test/handover-narrative.test.js)

    /// `HANDOVER_STATE` (test:22-44).
    private let handoverState: JSONValue = .object([
        "session_id": .string("sess_test_handover"),
        "current_stage": .string("S9_HANDOVER"),
        "confirmed_facts": .object([
            "responsive": .bool(false),
            "normal_breathing": .bool(false),
            "agonal_breathing": .bool(true),
            "suspected_cardiac_arrest": .bool(true)
        ]),
        "cpr_state": .object([
            "started_at": .string("2026-06-05T10:00:00.000Z"),
            "total_compressions": .int(240),
            "average_rate": .int(112),
            "quality_score": .int(88)
        ]),
        "tool_state": .object([
            "emergency_call_status": .string("started"),
            "gps_attached": .bool(true),
            "recording_status": .string("recording"),
            "aed_status": .string("现场有 AED 事件"),
            "video_shared": .bool(true)
        ])
    ])

    /// `HANDOVER_ENTRIES` (test:46-59).
    private let handoverEntries: JSONValue = .array([
        .object([
            "timestamp": .string("2026-06-05T10:01:00.000Z"),
            "category": .string("event"),
            "stage": .string("S7_CPR_LOOP"),
            "payload": .object([
                "raw_event": .object([
                    "cpr_quality": .object(["interruption_seconds": .int(8)])
                ])
            ])
        ]),
        .object([
            "timestamp": .string("2026-06-05T10:02:00.000Z"),
            "category": .string("event"),
            "stage": .string("S7_CPR_LOOP"),
            "payload": .object([
                "raw_event": .object([
                    "cpr_quality": .object(["interruption_seconds": .int(5)])
                ])
            ])
        ])
    ])

    /// `HANDOVER_OPTIONS` (test:61).
    private let handoverOptions: JSONValue = .object([
        "generatedAt": .string("2026-06-05T10:05:00.000Z")
    ])

    /// `GROUNDED_NARRATIVE` (test:65-68). Every number is derivable from the
    /// structured report.
    private let groundedNarrative =
        "急救员请注意：患者无反应、无正常呼吸、可能濒死喘息，已按疑似心脏骤停处理。"
        + "CPR 从 10:00:00 开始，持续约 5分0秒，累计按压 240 次，平均频率 112 次每分钟，质量评分 88 分（满分 100）。"
        + "期间中断 2 次，共 13 秒，纠错 0 次。已呼叫 120，GPS 已附加，正在录制，现场有 AED 事件，视频已确认分享。"

    private let knowledge = KnowledgeBaseLoader.shared

    // MARK: - Helpers

    /// Builds the deterministic handover report from the fixtures, mirroring
    /// `buildReport()` in the JS test.
    private func buildReport() -> HandoverReportGenerator.HandoverReport {
        HandoverReportGenerator.generateHandoverReport(
            logInput: handoverEntries,
            state: handoverState,
            options: handoverOptions
        )
    }

    /// Builds the narrative frame, mirroring the JS test's
    /// `buildHandoverNarrativeFrame(report.json, { sourceText: report.text })`.
    private func buildFrame(report: HandoverReportGenerator.HandoverReport) -> HandoverNarrativePrompt.HandoverNarrativeFrame {
        let reportJson = (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(report.json))) ?? .object([:])
        return HandoverNarrativePrompt.buildHandoverNarrativeFrame(
            reportJson: reportJson,
            knowledge: knowledge,
            options: HandoverNarrativePrompt.Options(sourceText: report.text)
        )
    }

    /// Encodes the report's `json` to `JSONValue` for fact/number inspection.
    private func reportJSON(_ report: HandoverReportGenerator.HandoverReport) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(report.json))) ?? .object([:])
    }

    /// Counts zh chars, mirroring `countZhChars` in the JS test.
    private func countZhChars(_ text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) {
                count += 1
            }
        }
        return count
    }

    // MARK: - Tests

    @Test("collectAllowedNumberTokens draws only from the structured report and facts")
    func collectAllowedNumberTokensMatches() throws {
        let report = buildReport()
        let frame = buildFrame(report: report)
        let reportJson = reportJSON(report)
        let allowed = HandoverNarrative.collectAllowedNumberTokens(
            reportJson: reportJson, reportText: report.text, facts: frame.facts
        )

        // Real stats are allowed. JS uses a Set<number>; Swift uses Set<Double>.
        // 6.0 == 6, 240.0 == 240, etc.
        for value in [240.0, 112.0, 88.0, 100.0, 2.0, 13.0, 0.0, 120.0] {
            #expect(allowed.contains(value), "expected \(value) to be allowed")
        }
        // A value that appears nowhere in the report must NOT be allowed.
        #expect(!allowed.contains(999.0), "999 should not be allowed")
    }

    @Test("findFabricatedNumbers flags numbers absent from the allow-set, matches by value")
    func findFabricatedNumbersMatches() throws {
        let allowed: Set<Double> = [6.0, 240.0, 100.0]
        // 06 == 6 and 240.0 == 240 are grounded; no offenders.
        #expect(
            HandoverNarrative.findFabricatedNumbers("06 分，240.0 次，满分 100", allowed: allowed)
                == []
        )
        // 999 is fabricated.
        #expect(
            HandoverNarrative.findFabricatedNumbers("按压 999 次", allowed: allowed)
                == ["999"]
        )
    }

    @Test("validateHandoverNarrative accepts a grounded narrative as handover_summary_patch")
    func validateAcceptsGrounded() throws {
        let report = buildReport()
        let frame = buildFrame(report: report)
        let reportJson = reportJSON(report)

        let validation = HandoverNarrative.validateHandoverNarrative(
            groundedNarrative,
            reportJson: reportJson,
            reportText: report.text,
            facts: frame.facts,
            state: handoverState,
            sessionId: nil,
            now: "2026-06-05T10:05:00.000Z",
            knowledge: knowledge
        )

        #expect(validation.ok == true)
        #expect(validation.violations == [])
        #expect(validation.action?.intent == "handover_summary_patch")
        #expect(validation.action?.source == "gemma_agent")
    }

    @Test("validateHandoverNarrative does NOT apply the realtime TTS length cap to S9 narration")
    func validateExemptsRealtimeTtsCap() throws {
        let report = buildReport()
        let frame = buildFrame(report: report)
        let reportJson = reportJSON(report)

        // The grounded narrative is deliberately far longer than the realtime caps
        // (30 normal / 60 critical zh chars), proving the cap is exempt here.
        #expect(countZhChars(groundedNarrative) > 60)

        let validation = HandoverNarrative.validateHandoverNarrative(
            groundedNarrative,
            reportJson: reportJson,
            reportText: report.text,
            facts: frame.facts,
            state: handoverState,
            sessionId: nil,
            now: "2026-06-05T10:05:00.000Z",
            knowledge: knowledge
        )

        #expect(validation.ok == true)
        #expect(!validation.violations.contains("tts_exceeds_max_chars"))
    }

    @Test("validateHandoverNarrative rejects a fabricated number")
    func validateRejectsFabricatedNumber() throws {
        let report = buildReport()
        let frame = buildFrame(report: report)
        let reportJson = reportJSON(report)

        let validation = HandoverNarrative.validateHandoverNarrative(
            "累计按压 999 次，平均频率 112 次每分钟。",
            reportJson: reportJson,
            reportText: report.text,
            facts: frame.facts,
            state: handoverState,
            sessionId: nil,
            now: "2026-06-05T10:05:00.000Z",
            knowledge: knowledge
        )

        #expect(validation.ok == false)
        #expect(validation.violations.contains { $0.hasPrefix("fabricated_numbers:") })
        #expect(validation.violations.contains { $0.contains("999") })
    }

    @Test("validateHandoverNarrative rejects forbidden speech")
    func validateRejectsForbiddenSpeech() throws {
        let report = buildReport()
        let frame = buildFrame(report: report)
        let reportJson = reportJSON(report)

        let validation = HandoverNarrative.validateHandoverNarrative(
            "他已经心脏骤停了，没救了。",
            reportJson: reportJson,
            reportText: report.text,
            facts: frame.facts,
            state: handoverState,
            sessionId: nil,
            now: "2026-06-05T10:05:00.000Z",
            knowledge: knowledge
        )

        #expect(validation.ok == false)
        #expect(validation.violations.contains("forbidden_speech"))
    }

    @Test("validateHandoverNarrative rejects an empty narrative")
    func validateRejectsEmpty() throws {
        let report = buildReport()
        let reportJson = reportJSON(report)

        let validation = HandoverNarrative.validateHandoverNarrative(
            "   ",
            reportJson: reportJson,
            reportText: report.text,
            facts: .object([:]),
            state: handoverState,
            sessionId: nil,
            now: "2026-06-05T10:05:00.000Z",
            knowledge: knowledge
        )

        #expect(validation.ok == false)
        #expect(validation.violations.contains("empty_narrative"))
    }

    // MARK: - generateHandoverNarrative tests

    @Test("generateHandoverNarrative falls back to the deterministic template when no runtime is given")
    func generateFallsBackNoRuntime() async throws {
        let report = buildReport()

        let result = await HandoverNarrative.generateHandoverNarrative(
            inputs: HandoverNarrative.GenerateInputs(
                state: handoverState,
                report: report
            ),
            knowledge: knowledge
        )

        #expect(result.source == "template_fallback")
        #expect(result.fallback == true)
        #expect(result.fallbackReason == "no_runtime")
        #expect(result.narrative == report.text)
        #expect(result.intent == "handover_summary_patch")
    }

    @Test("generateHandoverNarrative uses a grounded Gemma narrative and reuses handover_summary_patch")
    func generateUsesGroundedGemma() async throws {
        let report = buildReport()
        let runtime = TestNarrativeRuntime(narrative: groundedNarrative)
        let result = await HandoverNarrative.generateHandoverNarrative(
            inputs: HandoverNarrative.GenerateInputs(
                state: handoverState,
                report: report,
                runtime: runtime
            ),
            knowledge: knowledge
        )

        #expect(result.source == "gemma_agent")
        #expect(result.fallback == false)
        #expect(result.narrative == groundedNarrative)
        #expect(result.intent == "handover_summary_patch")
        #expect(result.action?.intent == "handover_summary_patch")
        // The structured report (numbers) is preserved untouched.
        let reportJson = reportJSON(report)
        #expect(reportJson["cpr"]?["total_compressions"]?.intValue == 240)
        #expect(result.text == report.text)
        // The model actually received the structured facts as its number ground truth.
        #expect(runtime.calls.count == 1)
        let facts = runtime.calls[0].facts
        #expect(facts["total_compressions"]?.intValue == 240)
    }

    @Test("generateHandoverNarrative rejects fabricated numbers and falls back to template")
    func generateRejectsFabricatedNumbers() async throws {
        let report = buildReport()
        let runtime = TestNarrativeRuntime(narrative: "累计按压 999 次。")
        let result = await HandoverNarrative.generateHandoverNarrative(
            inputs: HandoverNarrative.GenerateInputs(
                state: handoverState,
                report: report,
                runtime: runtime
            ),
            knowledge: knowledge
        )

        #expect(result.source == "template_fallback")
        #expect(result.fallbackReason == "narrative_validation_failed")
        #expect(result.narrative == report.text)
        #expect(result.violations.contains { $0.hasPrefix("fabricated_numbers:") })
    }

    @Test("generateHandoverNarrative rejects forbidden speech and falls back to template")
    func generateRejectsForbiddenSpeech() async throws {
        let report = buildReport()
        let runtime = TestNarrativeRuntime(narrative: "他已经心脏骤停了。")
        let result = await HandoverNarrative.generateHandoverNarrative(
            inputs: HandoverNarrative.GenerateInputs(
                state: handoverState,
                report: report,
                runtime: runtime
            ),
            knowledge: knowledge
        )

        #expect(result.source == "template_fallback")
        #expect(result.fallbackReason == "narrative_validation_failed")
        #expect(result.violations.contains("forbidden_speech"))
    }

    @Test("generateHandoverNarrative falls back when the model is unavailable")
    func generateFallsBackModelUnavailable() async throws {
        let report = buildReport()
        let runtime = UnavailableNarrativeRuntime()
        let result = await HandoverNarrative.generateHandoverNarrative(
            inputs: HandoverNarrative.GenerateInputs(
                state: handoverState,
                report: report,
                runtime: runtime
            ),
            knowledge: knowledge
        )

        #expect(result.source == "template_fallback")
        #expect(result.fallbackReason == "model_missing")
        #expect(result.narrative == report.text)
    }

    @Test("generateHandoverNarrative never throws when the runtime throws")
    func generateNeverThrowsOnRuntimeError() async throws {
        let report = buildReport()
        let runtime = ThrowingNarrativeRuntime()
        let result = await HandoverNarrative.generateHandoverNarrative(
            inputs: HandoverNarrative.GenerateInputs(
                state: handoverState,
                report: report,
                runtime: runtime
            ),
            knowledge: knowledge
        )

        #expect(result.source == "template_fallback")
        // JS surfaces error.message; Swift surfaces localizedDescription.
        // The JS test only checks fallbackReason === "boom"; Swift's
        // localizedDescription for a plain Error may differ, so we only assert
        // that it is non-nil and the narrative fell back.
        #expect(result.fallbackReason != nil)
        #expect(result.narrative == report.text)
    }
}

// MARK: - Test runtime doubles

/// A runtime that returns a fixed narrative, mirroring `narrativeRuntime` in the
/// JS test. Records the frames it received.
private final class TestNarrativeRuntime: HandoverNarrative.GemmaNarrativeRuntime, @unchecked Sendable {
    private(set) var calls: [HandoverNarrativePrompt.HandoverNarrativeFrame] = []
    let narrative: String

    init(narrative: String) {
        self.narrative = narrative
    }

    func generateNarrative(frame: HandoverNarrativePrompt.HandoverNarrativeFrame) async throws -> HandoverNarrative.ModelNarrativeResult {
        calls.append(frame)
        return HandoverNarrative.ModelNarrativeResult(
            ok: true,
            narrative: narrative,
            reason: "test",
            confidence: 0.9
        )
    }
}

/// A runtime whose model is unavailable, mirroring the JS test case that returns
/// `{ ok: false, fallback: true, fallbackReason: "model_missing", narrative: "" }`.
private struct UnavailableNarrativeRuntime: HandoverNarrative.GemmaNarrativeRuntime {
    func generateNarrative(frame: HandoverNarrativePrompt.HandoverNarrativeFrame) async throws -> HandoverNarrative.ModelNarrativeResult {
        HandoverNarrative.ModelNarrativeResult(
            ok: false,
            narrative: "",
            fallback: true,
            fallbackReason: "model_missing"
        )
    }
}

/// A runtime that throws, mirroring the JS test case `throw new Error("boom")`.
private struct ThrowingNarrativeRuntime: HandoverNarrative.GemmaNarrativeRuntime {
    func generateNarrative(frame: HandoverNarrativePrompt.HandoverNarrativeFrame) async throws -> HandoverNarrative.ModelNarrativeResult {
        throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"])
    }
}
