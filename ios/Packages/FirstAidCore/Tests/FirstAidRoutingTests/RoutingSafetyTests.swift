import Testing
import Foundation
import FirstAidDomain
@testable import FirstAidRouting

/// Named assertions for the properties the fixture replay would only report as an
/// anonymous index mismatch.
@Suite("Routing safety")
struct RoutingSafetyTests {

    /// The bug `verifyKotlinFastIntentRouter.mjs` was written to catch.
    @Test("asking whether to call 120 is not recorded as having called")
    func askingIsNotCalling() {
        // 要不要打120 / 需不需要打120 / 120要不要打 / 急救电话要不要打
        for transcript in [
            "\u{8981}\u{4E0D}\u{8981}\u{6253}120",
            "\u{9700}\u{4E0D}\u{9700}\u{8981}\u{6253}120",
            "120\u{8981}\u{4E0D}\u{8981}\u{6253}",
            "\u{6025}\u{6551}\u{7535}\u{8BDD}\u{8981}\u{4E0D}\u{8981}\u{6253}",
        ] {
            #expect(FastIntentClassifier.inferIntent(transcript) == .askEmergencyCall, "\(transcript)")
        }
        // 我已经打了120 / 拨打120 -- a real call still registers.
        for transcript in ["\u{6211}\u{5DF2}\u{7ECF}\u{6253}\u{4E86}120", "\u{62E8}\u{6253}120"] {
            #expect(FastIntentClassifier.inferIntent(transcript) == .emergencyCalled, "\(transcript)")
        }
    }

    /// "\u{8981}\u{4E0D}\u{8981}\u{6253}120" matches BOTH rules. The candidate list proves
    /// the collision is real and that the winner is decided by rule_index, not by
    /// one pattern happening not to match.
    @Test("the ask/called collision is resolved by rule order")
    func collisionIsResolvedByRuleOrder() {
        let result = FastIntentClassifier.classify("\u{8981}\u{4E0D}\u{8981}\u{6253}120")
        #expect(result.candidates.map(\.intent) == [.askEmergencyCall, .emergencyCalled])
        #expect(result.candidates[0].score == result.candidates[1].score)
        #expect(result.candidates[0].ruleIndex < result.candidates[1].ruleIndex)
        #expect(IntentResolver.isAmbiguous(result))
    }

    /// ROSC intents exist and do not steal phrases owned by earlier rules. Missing
    /// them means compressions continue on a patient who has regained circulation.
    @Test("ROSC phrases resolve without stealing earlier rules")
    func roscPhrasesResolve() {
        let cases: [(String, Intent)] = [
            ("\u{4ED6}\u{52A8}\u{4E86}", .signsOfLife),                       // 他动了
            ("\u{4ED6}\u{6709}\u{547C}\u{5438}\u{4E86}", .signsOfLife),       // 他有呼吸了
            ("\u{6709}\u{8109}\u{640F}", .signsOfLife),                       // 有脉搏
            ("\u{4ED6}\u{9192}\u{8FC7}\u{6765}\u{4E86}", .patientRecovered),  // 他醒过来了
            ("\u{6062}\u{590D}\u{610F}\u{8BC6}\u{4E86}", .patientRecovered),  // 恢复意识了
            // Shared wording stays with the earlier, more specific rules.
            ("\u{4ED6}\u{9192}\u{4E86}", .patientResponsive),                 // 他醒了
            ("\u{4ED6}\u{6709}\u{53CD}\u{5E94}\u{4E86}", .patientResponsive), // 他有反应了
            ("\u{4ED6}\u{6709}\u{6B63}\u{5E38}\u{547C}\u{5438}", .normalBreathing),
        ]
        for (transcript, expected) in cases {
            #expect(FastIntentClassifier.inferIntent(transcript) == expected, "\(transcript)")
        }
    }

    /// `step_done`'s negative lookbehind. ICU supports `(?<!...)` with a fixed-width
    /// alternative, so this translates directly -- but it is the one construct in the
    /// table that could have failed silently, degrading "\u{51C6}\u{5907}\u{597D}\u{4E86}"
    /// from a readiness signal into a per-step acknowledgement and stalling S6.
    @Test("step_done's negative lookbehind survives the ICU translation")
    func lookbehindSurvives() {
        #expect(FastIntentClassifier.inferIntent("\u{597D}\u{4E86}") == .stepDone)          // 好了
        #expect(FastIntentClassifier.inferIntent("\u{653E}\u{597D}\u{4E86}") == .stepDone)  // 放好了
        // 准备好了 / 我准备好了 / 准备好了开始吧 -> continue_cpr, and step_done must not
        // even appear as a candidate. Asserting only the winner would pass with the
        // lookbehind deleted, because continue_cpr sits at a lower rule_index and
        // wins the tie regardless -- masking the bug until an utterance that misses
        // continue_cpr reaches S6 and stalls there.
        for transcript in [
            "\u{51C6}\u{5907}\u{597D}\u{4E86}",
            "\u{6211}\u{51C6}\u{5907}\u{597D}\u{4E86}",
            "\u{51C6}\u{5907}\u{597D}\u{4E86}\u{5F00}\u{59CB}\u{5427}",
        ] {
            let result = FastIntentClassifier.classify(transcript)
            #expect(result.intent == .init("continue_cpr"), "\(transcript)")
            #expect(
                !result.candidates.contains { $0.intent == .stepDone },
                "step_done claimed \(transcript); the (?<!\u{51C6}\u{5907}) lookbehind is not working"
            )
        }
    }

    /// Only `no_normal_breathing` may be downgraded by the polar-question guard.
    /// Including `agonal_breathing` would delay CPR on the textbook presentation --
    /// "\u{597D}\u{50CF}\u{6CA1}\u{6709}\u{547C}\u{5438}\u{3001}\u{5076}\u{5C14}\u{5598}\u{4E00}\u{4E0B}".
    @Test("the uncertainty downgrade is scoped to no_normal_breathing")
    func downgradeIsScopedToBreathingAbsence() {
        #expect(IntentResolver.highRiskBreathingIntents == [.noNormalBreathing])

        // 我看不太清楚他有没有呼吸 -> downgraded
        #expect(IntentResolver.isUncertainBreathingClaim(
            text: "\u{6211}\u{770B}\u{4E0D}\u{592A}\u{6E05}\u{695A}\u{4ED6}\u{6709}\u{6CA1}\u{6709}\u{547C}\u{5438}",
            intent: .noNormalBreathing
        ))
        // The same hedge with an agonal reading -> not downgraded.
        #expect(!IntentResolver.isUncertainBreathingClaim(
            text: "\u{597D}\u{50CF}\u{6CA1}\u{6709}\u{547C}\u{5438}\u{3001}\u{5076}\u{5C14}\u{5598}\u{4E00}\u{4E0B}",
            intent: .agonalBreathing
        ))
        // The granular aliases are covered by the single canonical entry.
        #expect(IntentResolver.isUncertainBreathingClaim(
            text: "\u{6709}\u{6CA1}\u{6709}\u{547C}\u{5438}", intent: .breathingAbsent
        ))
        #expect(IntentResolver.isUncertainBreathingClaim(
            text: "\u{6709}\u{6CA1}\u{6709}\u{547C}\u{5438}", intent: .normalBreathingAbsent
        ))
    }

    /// The 0.05 margin, on both sides of the boundary. Written with the literal
    /// values rather than a tolerance because the JS comparison is exact: 0.9-0.85
    /// is 0.050000000000000044 and fails, 0.35-0.3 is 0.04999999999999999 and passes.
    @Test("the ambiguity margin is exactly the JS comparison")
    func ambiguityMarginBoundary() {
        func classification(_ scores: [Double]) -> IntentClassification {
            let intents: [Intent] = [.askEmergencyCall, .emergencyCalled, .stepDone]
            let candidates = scores.enumerated().map { index, score in
                IntentCandidate(intent: intents[index], score: score, ruleIndex: index)
            }
            return IntentClassification(
                intent: candidates.first?.intent, score: scores.first ?? 0, candidates: candidates
            )
        }

        #expect(!IntentResolver.isAmbiguous(classification([])))
        #expect(!IntentResolver.isAmbiguous(classification([0.9])))
        #expect(IntentResolver.isAmbiguous(classification([0.9, 0.9])))
        #expect(IntentResolver.isAmbiguous(classification([0.35, 0.3])))
        #expect(!IntentResolver.isAmbiguous(classification([0.9, 0.85])))
        #expect(!IntentResolver.isAmbiguous(classification([0.9, 0.8])))
        // Same intent twice is never ambiguous, however close the scores.
        let duplicate = IntentClassification(
            intent: .stepDone,
            score: 0.9,
            candidates: [
                IntentCandidate(intent: .stepDone, score: 0.9, ruleIndex: 0),
                IntentCandidate(intent: .stepDone, score: 0.9, ruleIndex: 1),
            ]
        )
        #expect(!IntentResolver.isAmbiguous(duplicate))
    }

    /// A response-check question is the agent's own prompt echoed back through the
    /// microphone. Classifying it would let the app answer itself and record "no
    /// response" as an observed fact.
    @Test("response-check questions classify to nil")
    func responseCheckQuestionsReturnNil() {
        for fixture in RoutingFixtures.loaded.classification where fixture.isResponseCheckQuestion {
            #expect(
                FastIntentClassifier.classify(fixture.transcript).intent == nil,
                "\(fixture.transcript) should suppress classification"
            )
            #expect(FastIntentClassifier.classify(fixture.transcript).candidates.isEmpty)
        }
        // The corresponding statements must still classify -- the guard is narrow.
        #expect(
            FastIntentClassifier.inferIntent("\u{6CA1}\u{6709}\u{53CD}\u{5E94}") == .patientUnresponsive
        )
    }

    /// A negated or hypothetical arrival must not mark the handover complete while
    /// the rescuer is still alone.
    @Test("negated paramedics arrival is vetoed")
    func paramedicsNegationVeto() {
        // 救护车还没到 / 120还没来 / 救护车在路上 / 医护还未到达
        for transcript in [
            "\u{6551}\u{62A4}\u{8F66}\u{8FD8}\u{6CA1}\u{5230}",
            "120\u{8FD8}\u{6CA1}\u{6765}",
            "\u{6551}\u{62A4}\u{8F66}\u{5728}\u{8DEF}\u{4E0A}",
            "\u{533B}\u{62A4}\u{8FD8}\u{672A}\u{5230}\u{8FBE}",
        ] {
            #expect(
                FastIntentClassifier.inferIntent(transcript) != .paramedicsArrived, "\(transcript)"
            )
            #expect(FastIntentClassifier.isParamedicsArrivalNegatedOrHypothetical(transcript))
        }
        // 救护车到了 / 120 到了 -- real arrivals still register.
        for transcript in ["\u{6551}\u{62A4}\u{8F66}\u{5230}\u{4E86}", "120 \u{5230}\u{4E86}"] {
            #expect(
                FastIntentClassifier.inferIntent(transcript) == .paramedicsArrived, "\(transcript)"
            )
        }
        // The subject gate: no EMS word means no veto, whatever the phrasing.
        #expect(!FastIntentClassifier.isParamedicsArrivalNegatedOrHypothetical(
            "\u{4ED6}\u{8FD8}\u{6CA1}\u{5230}"
        ))
    }

    /// The veto drops one candidate rather than the whole classification, so another
    /// rule in the same utterance can still win.
    @Test("the paramedics veto removes only its own candidate")
    func vetoIsCandidateScoped() {
        // 救护车还没到，他没有呼吸
        let result = FastIntentClassifier.classify(
            "\u{6551}\u{62A4}\u{8F66}\u{8FD8}\u{6CA1}\u{5230}\u{FF0C}\u{4ED6}\u{6CA1}\u{6709}\u{547C}\u{5438}"
        )
        #expect(!result.candidates.contains { $0.intent == .paramedicsArrived })
        #expect(result.intent == .noNormalBreathing)
    }
}
