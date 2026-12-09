import Testing
import Foundation
import FirstAidDomain
@testable import FirstAidRouting

/// Replays `routing_fixtures.json` -- output recorded from the real
/// `src/voice/*.js` -- against the Swift port and asserts equality.
///
/// The JS is the oracle. These tests carry no independent opinion about what the
/// right answer is; they assert only that the two implementations agree. The
/// readable, opinionated assertions live in `BreathingNluTests` and
/// `RoutingSafetyTests`.
@Suite("Routing parity")
struct RoutingParityTests {

    let fixtures = RoutingFixtures.loaded

    /// The rule table order, checked before anything else.
    ///
    /// Every rule scores 0.9, so `rule_index` is the only discriminator and the
    /// declaration order in `FastIntentClassifier.rules` *is* the classifier. A
    /// reorder here would otherwise show up as a handful of confusing intent
    /// mismatches rather than as the ordering bug it is.
    @Test("rule table order matches src/voice/stt.js")
    func ruleOrderMatchesJS() {
        let swift = FastIntentClassifier.rules.map(\.intent.rawValue)
        #expect(swift == fixtures.ruleOrder)
    }

    /// The two orderings that have been live bugs, asserted on the table directly
    /// so a regression names the constraint it broke.
    @Test("ask_emergency_call precedes emergency_called")
    func askBeforeCalled() throws {
        let order = FastIntentClassifier.rules.map(\.intent)
        let ask = try #require(order.firstIndex(of: .askEmergencyCall))
        let called = try #require(order.firstIndex(of: .emergencyCalled))
        #expect(
            ask < called,
            """
            \u{8981}\u{4E0D}\u{8981}\u{6253}120 matches both rules; if emergency_called wins, \
            a question is recorded as a placed call and S5 advances to S6 with nobody dialled
            """
        )
    }

    @Test("ROSC rules follow the responsive and breathing rules")
    func roscRulesComeLast() throws {
        let order = FastIntentClassifier.rules.map(\.intent)
        let responsive = try #require(order.firstIndex(of: .patientResponsive))
        let normal = try #require(order.firstIndex(of: .normalBreathing))
        let recovered = try #require(order.firstIndex(of: .patientRecovered))
        let signs = try #require(order.firstIndex(of: .signsOfLife))
        #expect(recovered > responsive && recovered > normal)
        #expect(signs > responsive && signs > normal)
    }

    @Test("classifyIntent matches the JS oracle", arguments: RoutingFixtures.loaded.classification)
    func classificationMatches(fixture: RoutingFixtures.ClassificationCase) {
        let result = FastIntentClassifier.classify(fixture.transcript)

        #expect(result.intent?.rawValue == fixture.intentRaw, "intent for \(fixture)")
        #expect(
            IntentAliases.normalize(result.intent)?.rawValue == fixture.intentNormalized,
            "normalized intent for \(fixture)"
        )
        #expect(result.score == fixture.score, "score for \(fixture)")

        #expect(result.candidates.count == fixture.candidates.count, "candidate count for \(fixture)")
        for (got, want) in zip(result.candidates, fixture.candidates) {
            #expect(got.intent.rawValue == want.intentRaw, "candidate intent for \(fixture)")
            #expect(
                IntentAliases.normalize(got.intent)?.rawValue == want.intentNormalized,
                "candidate normalized intent for \(fixture)"
            )
            #expect(got.score == want.score, "candidate score for \(fixture)")
            #expect(got.ruleIndex == want.ruleIndex, "candidate rule_index for \(fixture)")
        }

        #expect(
            FastIntentClassifier.isResponseCheckQuestion(fixture.transcript)
                == fixture.isResponseCheckQuestion,
            "isResponseCheckQuestion for \(fixture)"
        )
    }

    /// Candidates come back ordered by `rule_index` ascending, which is what the JS
    /// sort collapses to when every score is equal. Checked separately from the
    /// value comparison so a sort regression is not mistaken for a pattern change.
    @Test("candidates are ordered by rule index")
    func candidatesAreOrdered() {
        for fixture in fixtures.classification {
            let indices = FastIntentClassifier.classify(fixture.transcript).candidates.map(\.ruleIndex)
            #expect(indices == indices.sorted(), "unsorted candidates for \(fixture)")
        }
    }
}
