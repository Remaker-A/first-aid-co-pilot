import Testing
import Foundation
import FirstAidDomain
import FirstAidKnowledge
@testable import FirstAidRouting

/// Port of `EdgeTinyNluResolverTest.kt`.
///
/// Written as readable assertions rather than a fixture replay because there is no
/// JavaScript implementation to record: the Kotlin classifier and this test file
/// are the specification. Each test keeps the Kotlin's name and its reasoning.
@Suite("Breathing NLU")
struct BreathingNluTests {

    let resolver = BreathingNluClassifier()
    let s3 = AgentStage.s3CheckBreathing

    func resolve(_ transcript: String, stage: AgentStage? = nil) -> BreathingNluResolution? {
        resolver.resolve(transcript: transcript, stage: stage ?? s3)
    }

    @Test("absent breathing maps to no_normal_breathing")
    func absentBreathingMapsToNoNormalBreathing() {
        // 他没有呼吸 / 他没气了 / 停止呼吸
        for transcript in [
            "\u{4ED6}\u{6CA1}\u{6709}\u{547C}\u{5438}",
            "\u{4ED6}\u{6CA1}\u{6C14}\u{4E86}",
            "\u{505C}\u{6B62}\u{547C}\u{5438}",
        ] {
            #expect(resolve(transcript)?.intent == .noNormalBreathing, "\(transcript)")
        }
    }

    /// The safety case the Kotlin test flags explicitly.
    ///
    /// "\u{6CA1}\u{6B63}\u{5E38}\u{547C}\u{5438}" (no normal breathing) contains
    /// "\u{6B63}\u{5E38}\u{547C}\u{5438}" (normal breathing). If `PRESENT_NORMAL` were
    /// evaluated first the app would conclude the patient is breathing fine and CPR
    /// would never start. `needsClarification` must also be false: a downgrade to
    /// clarification here stalls the protocol on an unambiguous statement.
    @Test("negated normal breathing is no_normal_breathing, not normal")
    func negatedNormalBreathingIsNoNormalBreathingNotNormal() throws {
        let result = try #require(resolve("\u{6CA1}\u{6B63}\u{5E38}\u{547C}\u{5438}"))
        #expect(result.intent == .noNormalBreathing)
        #expect(result.needsClarification == false)
    }

    /// The ordering constraint that makes the case above work, asserted on the rule
    /// chain directly so a reorder fails with the reason rather than the symptom.
    @Test("absent-normal rule precedes present-normal rule")
    func absentNormalPrecedesPresentNormal() throws {
        let intents = BreathingNluClassifier.rules.map(\.intent)
        let absent = try #require(intents.firstIndex(of: .noNormalBreathing))
        let present = try #require(intents.firstIndex(of: .normalBreathing))
        #expect(
            absent < present,
            """
            \u{6CA1}\u{6B63}\u{5E38}\u{547C}\u{5438} contains \u{6B63}\u{5E38}\u{547C}\u{5438}; \
            reversing these reads 'no normal breathing' as 'has normal breathing' and blocks CPR
            """
        )
    }

    /// The question rule must precede every statement rule, or "\u{6709}\u{547C}\u{5438}\u{5417}"
    /// (is he breathing?) is read as an assertion that he is.
    @Test("question rule precedes all statement rules")
    func questionRuleComesFirst() {
        #expect(BreathingNluClassifier.rules.first?.intent == .clarifyBreathing)
        #expect(BreathingNluClassifier.rules.first?.needsClarification == true)
    }

    @Test("absent chest movement maps to normal_breathing_absent")
    func absentChestMovementMapsToNormalBreathingAbsent() {
        // 胸口没有起伏
        #expect(
            resolve("\u{80F8}\u{53E3}\u{6CA1}\u{6709}\u{8D77}\u{4F0F}")?.intent == .normalBreathingAbsent
        )
    }

    @Test("present breathing maps to normal_breathing")
    func presentBreathingMapsToNormalBreathing() {
        // 他有正常呼吸
        #expect(
            resolve("\u{4ED6}\u{6709}\u{6B63}\u{5E38}\u{547C}\u{5438}")?.intent == .normalBreathing
        )
    }

    @Test("present chest movement maps to normal_breathing_present")
    func presentChestMovementMapsToNormalBreathingPresent() {
        // 胸口有起伏
        #expect(
            resolve("\u{80F8}\u{53E3}\u{6709}\u{8D77}\u{4F0F}")?.intent == .normalBreathingPresent
        )
    }

    @Test("agonal phrases map to agonal_breathing")
    func agonalPhraseMapsToAgonalBreathing() {
        // 只是偶尔喘一下 / 疑似濒死呼吸
        for transcript in [
            "\u{53EA}\u{662F}\u{5076}\u{5C14}\u{5598}\u{4E00}\u{4E0B}",
            "\u{7591}\u{4F3C}\u{6FD2}\u{6B7B}\u{547C}\u{5438}",
        ] {
            #expect(resolve(transcript)?.intent == .agonalBreathing, "\(transcript)")
        }
    }

    @Test("a breathing question asks for clarification")
    func breathingQuestionAsksForClarification() throws {
        // 有呼吸吗
        let result = try #require(resolve("\u{6709}\u{547C}\u{5438}\u{5417}"))
        #expect(result.intent == .clarifyBreathing)
        #expect(result.needsClarification == true)
    }

    /// The Kotlin's `staysStageScopedAndNeverEmitsArrestIntent`.
    ///
    /// Two claims. Outside S3 the resolver declines outright -- the hot path has
    /// already committed deterministically and a late breathing opinion would
    /// contradict it. And the output is always inside the stage's allow list, which
    /// is what makes `suspected_cardiac_arrest` unreachable: naming the arrest is
    /// the state machine's decision, weighing responsiveness and breathing
    /// together. An NLU that could emit it would be diagnosing.
    @Test("stays stage-scoped and never emits an arrest intent")
    func staysStageScopedAndNeverEmitsArrestIntent() throws {
        // 他没有呼吸 at S2 -> nil
        #expect(resolve("\u{4ED6}\u{6CA1}\u{6709}\u{547C}\u{5438}", stage: .s2CheckResponse) == nil)

        for stage in AgentStage.allCases where stage != .s3CheckBreathing {
            #expect(
                resolve("\u{4ED6}\u{6CA1}\u{6709}\u{547C}\u{5438}", stage: stage) == nil,
                "resolver answered at \(stage.rawValue)"
            )
        }

        let allowed = Set(KnowledgeBaseLoader.shared.nluAllowedIntents(stage: s3))
        #expect(!allowed.isEmpty)
        #expect(!allowed.contains(Intent.suspectedCardiacArrest.rawValue))

        // 他没有呼吸 / 没正常呼吸 / 他有正常呼吸 / 只是偶尔喘一下
        for transcript in [
            "\u{4ED6}\u{6CA1}\u{6709}\u{547C}\u{5438}",
            "\u{6CA1}\u{6B63}\u{5E38}\u{547C}\u{5438}",
            "\u{4ED6}\u{6709}\u{6B63}\u{5E38}\u{547C}\u{5438}",
            "\u{53EA}\u{662F}\u{5076}\u{5C14}\u{5598}\u{4E00}\u{4E0B}",
        ] {
            let result = try #require(resolve(transcript), "\(transcript)")
            #expect(allowed.contains(result.intent.rawValue), "\(transcript)")
            #expect(result.intent != .suspectedCardiacArrest, "\(transcript)")
        }
    }

    /// Nothing the classifier can produce, at any stage, is the arrest intent --
    /// swept over the whole corpus rather than the four Kotlin phrases.
    @Test("no corpus input produces suspected_cardiac_arrest")
    func neverEmitsArrestOverTheWholeCorpus() {
        for fixture in RoutingFixtures.loaded.breathingNlu {
            let intent = resolver.classify(fixture.transcript)?.intent
            #expect(intent != .suspectedCardiacArrest, "\(fixture.transcript)")
        }
    }
}
