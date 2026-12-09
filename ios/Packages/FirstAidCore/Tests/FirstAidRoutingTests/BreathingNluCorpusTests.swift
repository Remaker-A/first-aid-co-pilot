import Testing
import Foundation
import FirstAidDomain
@testable import FirstAidRouting

/// Every breathing rule with a matching input and a near-miss.
///
/// The near-misses carry the weight. "\u{6CA1}\u{6B63}\u{5E38}\u{547C}\u{5438}" versus
/// "\u{6B63}\u{5E38}\u{547C}\u{5438}" is one character apart and decides whether CPR
/// starts; a rule chain that gets the match right and the near-miss wrong looks
/// correct in a happy-path test and kills the patient in the field.
@Suite("Breathing NLU corpus")
struct BreathingNluCorpusTests {

    let resolver = BreathingNluClassifier()

    @Test("each rule's matching and near-miss inputs", arguments: RoutingFixtures.loaded.breathingNlu)
    func corpusCase(fixture: RoutingFixtures.BreathingCase) throws {
        let label = "\(fixture.transcript.isEmpty ? "<empty>" : fixture.transcript) [\(fixture.rule)]"
        let result = resolver.classify(fixture.transcript)

        guard let expected = fixture.expect else {
            #expect(result == nil, "expected no classification for \(label), got \(String(describing: result))")
            return
        }
        let got = try #require(result, "expected \(expected) for \(label)")
        #expect(got.intent.rawValue == expected, "intent for \(label)")
        if let needsClarification = fixture.needsClarification {
            #expect(got.needsClarification == needsClarification, "needsClarification for \(label)")
        }
    }

    /// Confidences are part of the contract: the coordinator compares them against
    /// a floor before adopting an observation, so a transcription slip here changes
    /// which turns are trusted.
    @Test("rule confidences match the Kotlin")
    func confidencesMatchKotlin() {
        let expected: [(Intent, Double, Bool)] = [
            (.clarifyBreathing, 0.42, true),
            (.agonalBreathing, 0.91, false),
            (.noNormalBreathing, 0.88, false),
            (.normalBreathingAbsent, 0.86, false),
            (.normalBreathing, 0.88, false),
            (.normalBreathingPresent, 0.84, false),
            (.clarifyBreathing, 0.45, true),
        ]
        #expect(BreathingNluClassifier.rules.count == expected.count)
        for (rule, want) in zip(BreathingNluClassifier.rules, expected) {
            #expect(rule.intent == want.0)
            #expect(rule.confidence == want.1, "confidence for \(rule.intent)")
            #expect(rule.needsClarification == want.2, "needsClarification for \(rule.intent)")
        }
    }

    /// The granular names are legal wire values, so both spellings must be reachable
    /// and the fold must be applied only where the reducer looks.
    @Test("granular breathing intents normalise to the canonical pair")
    func granularIntentsNormalise() throws {
        // 胸口没有起伏 -> normal_breathing_absent -> no_normal_breathing
        let absent = try #require(resolver.classify("\u{80F8}\u{53E3}\u{6CA1}\u{6709}\u{8D77}\u{4F0F}"))
        #expect(absent.intent == .normalBreathingAbsent)
        #expect(absent.normalizedIntent == .noNormalBreathing)

        // 胸口有起伏 -> normal_breathing_present -> normal_breathing
        let present = try #require(resolver.classify("\u{80F8}\u{53E3}\u{6709}\u{8D77}\u{4F0F}"))
        #expect(present.intent == .normalBreathingPresent)
        #expect(present.normalizedIntent == .normalBreathing)
    }

    /// The question rule is the only one fed whitespace-stripped text, matching the
    /// Kotlin's `compact`. Dictated speech arrives with spaces between characters
    /// often enough that this is not hypothetical.
    @Test("spaced-out question text still reaches the question rule")
    func spacedQuestionMatches() throws {
        // 有 没 有 呼吸
        let result = try #require(resolver.classify("\u{6709} \u{6CA1} \u{6709} \u{547C}\u{5438}"))
        #expect(result.intent == .clarifyBreathing)
        #expect(result.needsClarification == true)
    }
}
