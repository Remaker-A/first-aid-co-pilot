import Foundation
import Testing
@testable import GemmaRunnerCore

/// `NluResponseGuard` — ported from `EdgeGuidanceGuard.validateNluText`
/// (`:198-217`) + `firstMeaningfulLine` (`:334-340`). The gate order is
/// load-bearing and matches Android verbatim; these tests pin each gate and
/// include a mutation-first red case for the red-line.
@Suite("NLU response guard")
struct NluResponseGuardTests {

    // The closed set used throughout, from EdgeNluPolicy S3.
    private let allowed = [
        "no_normal_breathing", "normal_breathing",
        "normal_breathing_absent", "normal_breathing_present",
        "agonal_breathing", "clarify_breathing",
    ]

    // MARK: Gate 1 — empty allowedIntents

    @Test("An empty allow-list rejects with no_allowed_intents")
    func emptyAllowedIntentsRejectsWithNoAllowedIntents() {
        let d = NluResponseGuard.validate(rawText: "no_normal_breathing", allowedIntents: [])
        #expect(!d.accepted)
        #expect(d.reasons == ["no_allowed_intents"])
        #expect(d.intent == "")
    }

    // MARK: Gate 2 — suspected_cardiac_arrest red-line (checked on RAW text)

    @Test("The red-line rejects even when a valid label follows")
    func redLineRejectsEvenWhenValidLabelFollows() {
        // The red-line is on the raw output, before cleaning. A banned token
        // anywhere rejects even if a valid label is also present.
        let d = NluResponseGuard.validate(
            rawText: "suspected_cardiac_arrest no_normal_breathing", allowedIntents: allowed
        )
        #expect(!d.accepted)
        #expect(d.reasons == ["banned:suspected_cardiac_arrest"])
    }

    @Test("The red-line rejects a bare banned label")
    func redLineRejectsBareBannedLabel() {
        let d = NluResponseGuard.validate(rawText: "suspected_cardiac_arrest", allowedIntents: allowed)
        #expect(!d.accepted)
        #expect(d.reasons == ["banned:suspected_cardiac_arrest"])
    }

    /// Mutation-first: if the red-line branch were removed, a bare banned label
    /// would fall through to gate 4 (intent_not_matched) instead of the banned
    /// reason. This test proves the branch is present.
    @Test("A banned label does not fall through to intent_not_matched")
    func redLineMutationBareBannedLabelDoesNotFallThroughToIntentNotMatched() {
        let d = NluResponseGuard.validate(rawText: "suspected_cardiac_arrest", allowedIntents: allowed)
        #expect(!d.accepted)
        // If the red-line branch were deleted, reasons would be ["intent_not_matched"].
        #expect(d.reasons != ["intent_not_matched"])
        #expect(d.reasons == ["banned:suspected_cardiac_arrest"])
    }

    // MARK: Gate 3 — empty cleaned text

    @Test("Empty raw text rejects with empty")
    func emptyRawRejectsWithEmpty() {
        let d = NluResponseGuard.validate(rawText: "", allowedIntents: allowed)
        #expect(!d.accepted)
        #expect(d.reasons == ["empty"])
    }

    @Test("Punctuation-only text rejects with empty")
    func onlyPunctuationRejectsWithEmpty() {
        let d = NluResponseGuard.validate(rawText: "。 ， ：", allowedIntents: allowed)
        #expect(!d.accepted)
        #expect(d.reasons == ["empty"])
    }

    @Test("A bare code fence rejects with empty")
    func onlyCodeFenceRejectsWithEmpty() {
        let d = NluResponseGuard.validate(rawText: "``````", allowedIntents: allowed)
        #expect(!d.accepted)
        #expect(d.reasons == ["empty"])
    }

    // MARK: Gate 4 — strict exact match

    @Test("An exact match accepts at the label confidence")
    func exactMatchAcceptsNoNormalBreathing() {
        let d = NluResponseGuard.validate(rawText: "no_normal_breathing", allowedIntents: allowed)
        #expect(d.accepted)
        #expect(d.intent == "no_normal_breathing")
        #expect(abs(d.confidence - NluResponseGuard.nluLabelConfidence) < 1e-9)
        #expect(!d.needsClarification)
    }

    @Test("A case-changed label is rejected")
    func caseChangedLabelIsRejected() {
        let d = NluResponseGuard.validate(rawText: "NO_NORMAL_BREATHING", allowedIntents: allowed)
        #expect(!d.accepted)
        #expect(d.reasons == ["intent_not_matched"])
    }

    @Test("Explanation text containing a label is rejected")
    func substringExplanationIsRejected() {
        let d = NluResponseGuard.validate(
            rawText: "the patient shows no_normal_breathing now", allowedIntents: allowed
        )
        #expect(!d.accepted)
        #expect(d.reasons == ["intent_not_matched"])
    }

    @Test("An out-of-set label rejects with intent_not_matched")
    func unmatchedLabelRejectsWithIntentNotMatched() {
        let d = NluResponseGuard.validate(rawText: "cardiac_arrest", allowedIntents: allowed)
        #expect(!d.accepted)
        #expect(d.reasons == ["intent_not_matched"])
    }

    // MARK: Gate 5 — clarify prefix sets confidence 0.0 + needsClarification

    @Test("A clarify label carries zero confidence and needsClarification")
    func clarifyLabelSetsZeroConfidenceAndNeedsClarification() {
        let d = NluResponseGuard.validate(rawText: "clarify_breathing", allowedIntents: allowed)
        #expect(d.accepted)
        #expect(d.intent == "clarify_breathing")
        #expect(abs(d.confidence) < 1e-9)
        #expect(d.needsClarification)
    }

    @Test("A non-clarify label keeps the label confidence")
    func nonClarifyLabelKeepsLabelConfidence() {
        let d = NluResponseGuard.validate(rawText: "agonal_breathing", allowedIntents: allowed)
        #expect(d.accepted)
        #expect(abs(d.confidence - NluResponseGuard.nluLabelConfidence) < 1e-9)
        #expect(!d.needsClarification)
    }

    // MARK: Code-fence / quote stripping (firstMeaningfulLine)

    @Test("Code fences and quotes around the label are stripped")
    func stripsCodeFenceAndQuotesAroundLabel() {
        let d = NluResponseGuard.validate(
            rawText: "```\n\"no_normal_breathing\"\n```", allowedIntents: allowed
        )
        #expect(d.accepted)
        #expect(d.intent == "no_normal_breathing")
    }

    @Test("A second output line rejects the complete response")
    func multipleLinesAreRejected() {
        let d = NluResponseGuard.validate(
            rawText: "no_normal_breathing\n(this is the answer)", allowedIntents: allowed
        )
        #expect(!d.accepted)
    }

    @Test("CJK quotes and punctuation are stripped")
    func stripsCJKQuotesAndPunctuation() {
        // 「no_normal_breathing」 then fullwidth colon.
        let d = NluResponseGuard.validate(
            rawText: "「no_normal_breathing」：", allowedIntents: allowed
        )
        #expect(d.accepted)
        #expect(d.intent == "no_normal_breathing")
    }

    // MARK: Constant pins

    @Test("Constants match Android")
    func constantsMatchAndroid() {
        // EdgeGuidanceGuard.kt:349,352
        #expect(NluResponseGuard.suspectedCardiacArrest == "suspected_cardiac_arrest")
        #expect(abs(NluResponseGuard.nluLabelConfidence - 0.7) < 1e-9)
    }
}
