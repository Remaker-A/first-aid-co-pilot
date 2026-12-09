import Foundation
import Testing
@testable import GemmaRunnerCore

/// `EdgeNluPolicy` — ported from `EdgeGemmaAgent.kt:529-548`. v1 only the
/// breathing-check stage carries an on-device NLU policy, and the six-label
/// closed set must match Android verbatim so iOS and Android accept the same
/// labels.
@Suite("Edge NLU policy")
struct EdgeNluPolicyTests {

    @Test("S3_CHECK_BREATHING carries the six labels in Android order")
    func s3CheckBreathingHasTheSixLabelsInOrder() {
        let stage = EdgeNluPolicy.forStage("S3_CHECK_BREATHING")
        #expect(stage?.allowedIntents == [
            "no_normal_breathing",
            "normal_breathing",
            "normal_breathing_absent",
            "normal_breathing_present",
            "agonal_breathing",
            "clarify_breathing",
        ])
    }

    @Test("An unpolicied stage returns nil so the engine declines")
    func unknownStageReturnsNilSoEngineDeclines() {
        // No baked policy -> the engine treats it as "decline, the hot path
        // already answered this turn". Must be nil, not an empty policy.
        #expect(EdgeNluPolicy.forStage("S7_CPR_LOOP") == nil)
        #expect(EdgeNluPolicy.forStage("not_a_stage") == nil)
    }

    @Test("A nil stage returns nil")
    func nilStageReturnsNil() {
        #expect(EdgeNluPolicy.forStage(nil) == nil)
    }

    @Test("An empty stage returns nil")
    func emptyStageReturnsNil() {
        #expect(EdgeNluPolicy.forStage("") == nil)
    }

    // MARK: Mutation sensitivity — proves the policy actually constrains the engine

    @Test("The S3 set is exactly six labels and admits no action intents")
    func s3PolicyDoesNotAcceptArbitraryBreathingLabels() throws {
        // If someone widened the v1 set without intent, this goes red. The
        // closed set is exactly six labels; an invented label must be absent.
        let labels = try #require(EdgeNluPolicy.forStage("S3_CHECK_BREATHING")).allowedIntents
        #expect(labels.count == 6)
        #expect(!labels.contains("suspected_cardiac_arrest"))
        #expect(!labels.contains("cpr_start"))
        #expect(!labels.contains("call_emergency"))
    }
}
