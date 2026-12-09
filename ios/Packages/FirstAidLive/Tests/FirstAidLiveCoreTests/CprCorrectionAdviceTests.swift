import FirstAidVisionMath
import Testing

@testable import FirstAidLiveCore

/// The clinical priority order for compression corrections.
///
/// These are the rules that decide what a rescuer is told mid-compression, so
/// they are pinned here rather than left to be inspected on a phone.
@Suite("CPR correction advice")
struct CprCorrectionAdviceTests {

    /// A reading good enough to coach from: vision ready and a real rate.
    private func reading(
        rate: Double? = 110,
        hand: WireHandPosition? = .center,
        armStraight: Bool? = true
    ) -> CprLiveMetrics {
        CprLiveMetrics(
            rateBpm: rate,
            handPosition: hand,
            armStraight: armStraight,
            qualityScore: 85,
            visionReady: true
        )
    }

    // MARK: - The refusal to invent

    /// The safety property this whole type exists for. Android fills a silent
    /// vision channel with an 850ms demo ticker and then draws a red arrow
    /// against the numbers it just made up.
    @Test("No advice without a usable reading")
    func noAdviceWithoutReading() {
        // Vision not ready: the joints were not confidently seen.
        #expect(
            CprCorrectionAdvice.advice(
                for: CprLiveMetrics(rateBpm: 110, handPosition: .left, visionReady: false)
            ) == nil
        )
        // Ready, but no rate recovered yet.
        #expect(
            CprCorrectionAdvice.advice(
                for: CprLiveMetrics(rateBpm: nil, handPosition: .left, visionReady: true)
            ) == nil
        )
        // Nothing at all.
        #expect(CprCorrectionAdvice.advice(for: CprLiveMetrics()) == nil)
    }

    /// A hand that is badly placed still produces no advice if the frame was not
    /// trustworthy -- the placement reading came from the same gated frame.
    @Test("An untrusted frame suppresses even an alarming reading")
    func untrustedFrameSuppressesAlarm() {
        let metrics = CprLiveMetrics(
            rateBpm: 40, handPosition: .left, armStraight: false, visionReady: false
        )
        #expect(CprCorrectionAdvice.advice(for: metrics) == nil)
    }

    // MARK: - Priority order

    @Test("Placement outranks rate and posture")
    func placementWins() {
        // Everything is wrong at once; only the hand position is reported.
        let metrics = reading(rate: 40, hand: .left, armStraight: false)
        let advice = CprCorrectionAdvice.advice(for: metrics)
        #expect(advice?.kind == .handTooFarLeft)
        #expect(advice?.severity == .alert)
    }

    @Test("Rate outranks posture")
    func rateBeatsPosture() {
        let metrics = reading(rate: 60, hand: .center, armStraight: false)
        #expect(CprCorrectionAdvice.advice(for: metrics)?.kind == .rateTooSlow)
    }

    @Test("Posture is reported once placement and rate are fine")
    func posture() {
        let metrics = reading(rate: 110, hand: .center, armStraight: false)
        let advice = CprCorrectionAdvice.advice(for: metrics)
        #expect(advice?.kind == .armBent)
        #expect(advice?.severity == .adjust)
    }

    // MARK: - Directions

    @Test("Hand corrections point the way back to centre")
    func handArrows() {
        #expect(CprCorrectionAdvice.advice(for: reading(hand: .left))?.arrow == .right)
        #expect(CprCorrectionAdvice.advice(for: reading(hand: .right))?.arrow == .left)
        #expect(CprCorrectionAdvice.advice(for: reading(hand: .tooHigh))?.arrow == .down)
        #expect(CprCorrectionAdvice.advice(for: reading(hand: .tooLow))?.arrow == .up)
    }

    /// The engine can see session history a single frame cannot, so its arrow
    /// wins -- but only the arrow, never the message.
    @Test("The engine arrow overrides the derived one")
    func engineArrowWins() {
        let advice = CprCorrectionAdvice.advice(for: reading(hand: .left), engineArrow: "up")
        #expect(advice?.arrow == .up)
        #expect(advice?.kind == .handTooFarLeft)
    }

    @Test("An unrecognised engine arrow falls back to the derived one")
    func unknownEngineArrowIgnored() {
        #expect(
            CprCorrectionAdvice.advice(for: reading(hand: .left), engineArrow: "sideways")?.arrow
                == .right
        )
        #expect(CprCorrectionAdvice.advice(for: reading(hand: .left), engineArrow: nil)?.arrow == .right)
    }

    // MARK: - Rate band

    @Test("The rate band is inclusive at both ends")
    func rateBandEdges() {
        #expect(CprCorrectionAdvice.advice(for: reading(rate: 100))?.kind == .good)
        #expect(CprCorrectionAdvice.advice(for: reading(rate: 120))?.kind == .good)
        #expect(CprCorrectionAdvice.advice(for: reading(rate: 99))?.kind == .rateTooSlow)
        #expect(CprCorrectionAdvice.advice(for: reading(rate: 121))?.kind == .rateTooFast)
    }

    /// Rounding happens before the comparison, so 120.4 is still in band.
    @Test("The rate is rounded before it is judged")
    func rateRounds() {
        #expect(CprCorrectionAdvice.advice(for: reading(rate: 120.4))?.kind == .good)
        #expect(CprCorrectionAdvice.advice(for: reading(rate: 120.6))?.kind == .rateTooFast)
    }

    // MARK: - The nil-is-not-false rule

    /// An arm that was never seen is not an arm that is bent. Writing
    /// `!armStraight` here would coach a rescuer whose elbow was simply out of
    /// frame, on every single frame it stayed out.
    @Test("An unseen arm raises no posture correction")
    func nilArmIsNotBent() {
        let metrics = reading(rate: 110, hand: .center, armStraight: nil)
        #expect(CprCorrectionAdvice.advice(for: metrics)?.kind == .good)
    }

    /// Likewise an unseen hand position must not be read as centred *or* wrong;
    /// it simply does not contribute.
    @Test("An unseen hand position falls through to the next check")
    func nilHandFallsThrough() {
        let metrics = reading(rate: 60, hand: nil, armStraight: true)
        #expect(CprCorrectionAdvice.advice(for: metrics)?.kind == .rateTooSlow)
    }

    // MARK: - Good

    @Test("A good reading is calm and has no arrow")
    func goodIsCalm() {
        let advice = CprCorrectionAdvice.advice(for: reading())
        #expect(advice?.kind == .good)
        #expect(advice?.severity == .calm)
        #expect(advice?.arrow == nil)
        #expect(advice?.message == "按压良好")
    }

    @Test("Every kind has a non-empty message")
    func everyKindSpeaks() {
        let kinds: [CprCorrectionAdvice.Kind] = [
            .handTooFarLeft, .handTooFarRight, .handTooHigh, .handTooLow,
            .rateTooSlow, .rateTooFast, .armBent, .good,
        ]
        for kind in kinds {
            let advice = CprCorrectionAdvice(kind: kind, arrow: nil, severity: .adjust)
            #expect(!advice.message.isEmpty, "\(kind) has no message")
        }
    }
}
