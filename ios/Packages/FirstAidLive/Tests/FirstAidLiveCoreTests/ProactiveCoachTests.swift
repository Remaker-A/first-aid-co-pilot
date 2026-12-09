import FirstAidDomain
import Testing

@testable import FirstAidLiveCore

/// These cases pin the companion boundary: the coach is allowed to create only
/// low-priority, time-based cues in the live CPR loop. Technical corrections
/// remain the deterministic rule engine's responsibility.
@Suite("Proactive companion coach")
struct ProactiveCoachTests {

    private var goodCorrection: CprCorrectionAdvice {
        CprCorrectionAdvice(kind: .good, arrow: nil, severity: .calm)
    }

    private func snapshot(
        stage: AgentStage = .s7CprLoop,
        startedAtMs: Int64? = 0,
        nowMs: Int64,
        aedAvailable: Bool = false,
        visionReliable: Bool = true,
        correction: CprCorrectionAdvice? = nil,
        higherPriorityGuidanceAtMs: Int64? = nil
    ) -> ProactiveSnapshot {
        ProactiveSnapshot(
            stage: stage,
            cprStartedAtMs: startedAtMs,
            nowMs: nowMs,
            aedAvailable: aedAvailable,
            visionReliable: visionReliable,
            correction: correction,
            higherPriorityGuidanceAtMs: higherPriorityGuidanceAtMs
        )
    }

    @Test("AED collaboration cue is emitted once after thirty seconds")
    func aedCueIsOneShot() {
        var coach = ProactiveCoach()
        #expect(coach.evaluate(snapshot(nowMs: 29_999)) == nil)

        let first = coach.evaluate(snapshot(nowMs: 30_000))
        #expect(first?.kind == .aedReminder)
        #expect(first?.templateText == "如有旁人，请尽快取 AED；你继续按压。")
        coach.markDelivered(first!)

        #expect(coach.evaluate(snapshot(nowMs: 90_000)) == nil)
    }

    @Test("AED cue is suppressed when the AED has already arrived")
    func aedArrivalSuppressesCue() {
        var coach = ProactiveCoach()
        #expect(coach.evaluate(snapshot(nowMs: 30_000, aedAvailable: true)) == nil)
        #expect(coach.evaluate(snapshot(nowMs: 105_000, aedAvailable: true)) == nil)
    }

    @Test("Switch cue leads each two-minute compression cycle by fifteen seconds")
    func handSwitchIsOncePerCycle() {
        var coach = ProactiveCoach()
        let first = coach.evaluate(snapshot(nowMs: 105_000))
        #expect(first?.kind == .handSwitch)
        #expect(first?.templateText == "如有同伴，准备快速换手，尽量不停按压。")
        coach.markDelivered(first!)

        #expect(coach.evaluate(snapshot(nowMs: 119_000)) == nil)

        let second = coach.evaluate(snapshot(nowMs: 225_000))
        #expect(second?.kind == .handSwitch)
    }

    @Test("Missed AED and hand-switch windows expire instead of being backfilled")
    func timeBoundCuesAreNotReplayedLate() {
        var coach = ProactiveCoach()
        let aed = coach.evaluate(snapshot(nowMs: 30_000))
        #expect(aed?.isExpired(at: 38_000) == true)

        coach = ProactiveCoach()
        #expect(coach.evaluate(snapshot(nowMs: 38_001)) == nil)

        coach = ProactiveCoach()
        #expect(coach.evaluate(snapshot(nowMs: 113_001)) == nil)
        #expect(coach.evaluate(snapshot(nowMs: 225_000))?.kind == .handSwitch)
    }

    @Test("Backwards time never reopens a consumed cue cadence slot")
    func backwardsClockDoesNotReplayCue() {
        var coach = ProactiveCoach()
        #expect(coach.evaluate(snapshot(nowMs: 30_000))?.kind == .aedReminder)
        #expect(coach.evaluate(snapshot(nowMs: 10_000)) == nil)
        #expect(coach.evaluate(snapshot(nowMs: 30_001)) == nil)
    }

    @Test("Reassurance waits for forty-five seconds of reliable, correction-free CPR")
    func reassuranceRequiresStableWindow() {
        var coach = ProactiveCoach()
        #expect(coach.evaluate(snapshot(nowMs: 0, correction: goodCorrection)) == nil)
        #expect(coach.evaluate(snapshot(nowMs: 44_999, correction: goodCorrection)) == nil)

        let cue = coach.evaluate(snapshot(nowMs: 45_000, correction: goodCorrection))
        #expect(cue?.kind == .reassure)
        #expect(cue?.templateText == "保持这个节奏，继续按压。")
    }

    @Test("Unreliable vision never qualifies for a stable reassurance cue")
    func unreliableVisionSuppressesReassurance() {
        var coach = ProactiveCoach()
        #expect(
            coach.evaluate(snapshot(
                nowMs: 60_000,
                visionReliable: false,
                correction: nil
            )) == nil
        )
    }

    @Test("A deterministic technical correction resets reassurance and is never duplicated")
    func correctionSuppressesCompanion() {
        var coach = ProactiveCoach()
        #expect(coach.evaluate(snapshot(nowMs: 0, correction: goodCorrection)) == nil)

        let correction = CprCorrectionAdvice(
            kind: .rateTooFast, arrow: .down, severity: .adjust
        )
        #expect(
            coach.evaluate(snapshot(nowMs: 45_000, correction: correction)) == nil
        )
        #expect(coach.evaluate(snapshot(nowMs: 45_001, correction: goodCorrection)) == nil)
        #expect(coach.evaluate(snapshot(nowMs: 90_000, correction: goodCorrection)) == nil)
        #expect(coach.evaluate(snapshot(nowMs: 90_001, correction: goodCorrection))?.kind == .reassure)
    }

    @Test("Recent higher-priority guidance resets the stable reassurance window")
    func recentGuidanceSuppressesReassurance() {
        var coach = ProactiveCoach()
        #expect(coach.evaluate(snapshot(nowMs: 0, correction: goodCorrection)) == nil)
        #expect(
            coach.evaluate(snapshot(
                nowMs: 45_000,
                correction: goodCorrection,
                higherPriorityGuidanceAtMs: 20_000
            )) == nil
        )
        #expect(coach.evaluate(snapshot(nowMs: 45_001, correction: goodCorrection)) == nil)
        #expect(coach.evaluate(snapshot(nowMs: 90_000, correction: goodCorrection)) == nil)
        #expect(coach.evaluate(snapshot(nowMs: 90_001, correction: goodCorrection))?.kind == .reassure)
    }

    @Test("Leaving the CPR loop discards all proactive cues")
    func nonCprLoopNeverEmitsCue() {
        var coach = ProactiveCoach()
        #expect(coach.evaluate(snapshot(startedAtMs: nil, nowMs: 240_000)) == nil)
        #expect(coach.evaluate(snapshot(stage: .s8Assistance, nowMs: 240_000)) == nil)
        #expect(coach.evaluate(snapshot(stage: .s9Handover, nowMs: 240_000)) == nil)
        #expect(coach.evaluate(snapshot(stage: .monitorBreathing, nowMs: 240_000)) == nil)
    }
}
