import Testing
import Foundation
import FirstAidDomain
@testable import FirstAidRouting

/// Replays the `resolved` and `phonetic` sections of `routing_fixtures.json`.
@Suite("Resolver parity")
struct ResolverParityTests {

    let fixtures = RoutingFixtures.loaded

    @Test("resolveUserIntent matches the JS oracle", arguments: RoutingFixtures.loaded.resolved)
    func resolutionMatches(fixture: RoutingFixtures.ResolvedCase) throws {
        let stage = try #require(AgentStage(rawValue: fixture.stage))
        let label = "\(fixture.transcript.isEmpty ? "<empty>" : fixture.transcript) @ \(fixture.stage)"

        let resolved = IntentResolver.resolve(
            transcript: fixture.transcript,
            stage: stage,
            options: IntentResolver.Options(intentNluEnabled: false)
        )

        #expect(resolved.intent?.rawValue == fixture.intentNormalized, "intent for \(label)")
        #expect(
            resolved.classification.intent?.rawValue == fixture.classificationIntent,
            "classification intent for \(label)"
        )
        #expect(
            resolved.rawClassification.intent?.rawValue == fixture.intentRaw,
            "raw classification intent for \(label)"
        )
        #expect(resolved.confidence == fixture.confidence, "confidence for \(label)")
        #expect(resolved.source.rawValue == fixture.source, "source for \(label)")
        #expect(
            resolved.needsClarification == fixture.needsClarification,
            "needsClarification for \(label)"
        )
        #expect(resolved.escalated == fixture.escalated, "escalated for \(label)")
        #expect(
            resolved.escalationReason?.rawValue == fixture.escalationReason,
            "escalationReason for \(label)"
        )

        #expect(resolved.slots.count == fixture.slots.count, "slot count for \(label)")
        for (name, want) in fixture.slots {
            let got = try #require(resolved.slots[name], "missing slot \(name) for \(label)")
            #expect(got.value.value == want.value, "slot \(name) value for \(label)")
            #expect(got.confidence == want.confidence, "slot \(name) confidence for \(label)")
        }
    }

    /// The same corpus with the NLU gate open. This exercises `shouldEscalate` for
    /// real: with NLU off every case short-circuits on `nlu_disabled` and the
    /// interesting reasons are never reached.
    @Test("escalation decisions match the JS oracle", arguments: RoutingFixtures.loaded.resolved)
    func escalationMatches(fixture: RoutingFixtures.ResolvedCase) throws {
        let stage = try #require(AgentStage(rawValue: fixture.stage))
        let label = "\(fixture.transcript.isEmpty ? "<empty>" : fixture.transcript) @ \(fixture.stage)"
        let options = IntentResolver.Options(intentNluEnabled: true)

        let decision = IntentResolver.shouldEscalate(
            transcript: fixture.transcript, stage: stage, options: options
        )
        #expect(decision.escalate == fixture.escalation.escalate, "escalate for \(label)")
        #expect(decision.reason.rawValue == fixture.escalation.reason, "escalation reason for \(label)")

        let resolved = IntentResolver.resolve(
            transcript: fixture.transcript, stage: stage, options: options
        )
        #expect(
            resolved.intent?.rawValue == fixture.nluOn.intentNormalized,
            "nlu-on intent for \(label)"
        )
        #expect(resolved.source.rawValue == fixture.nluOn.source, "nlu-on source for \(label)")
        #expect(resolved.escalated == fixture.nluOn.escalated, "nlu-on escalated for \(label)")
        #expect(
            resolved.escalationReason?.rawValue == fixture.nluOn.escalationReason,
            "nlu-on escalation reason for \(label)"
        )
        // The JS reaches a real model here; this package has none, so the fixture
        // records what the JS does with no runtime injected -- the same fallback.
        #expect(
            resolved.fallbackReason?.rawValue == fixture.nluOn.fallbackReason,
            "nlu-on fallback reason for \(label)"
        )
    }

    @Test("phonetic matcher matches the JS oracle", arguments: RoutingFixtures.loaded.phonetic)
    func phoneticMatches(fixture: RoutingFixtures.PhoneticCase) throws {
        let stage = try #require(AgentStage(rawValue: fixture.stage))
        let label = "\(fixture.transcript.isEmpty ? "<empty>" : fixture.transcript) @ \(fixture.stage)"
        let match = PhoneticIntentMatcher.shared.resolve(transcript: fixture.transcript, stage: stage)

        guard let want = fixture.match else {
            #expect(match == nil, "expected no phonetic match for \(label), got \(String(describing: match))")
            return
        }
        let got = try #require(match, "expected a phonetic match for \(label)")
        #expect(got.intent.rawValue == want.intent, "phonetic intent for \(label)")
        #expect(got.score == want.score, "phonetic score for \(label)")
        #expect(got.keywordCost == want.keywordCost, "phonetic keyword cost for \(label)")
    }

    /// The alias table itself, straight from the fixture. Six entries folding into
    /// three canonical breathing intents plus the two response short forms.
    @Test("INTENT_ALIASES matches the JS table")
    func aliasTableMatches() {
        let swift = Dictionary(
            uniqueKeysWithValues: IntentAliases.table.map { ($0.key.rawValue, $0.value.rawValue) }
        )
        #expect(swift == fixtures.intentAliases)
    }
}
