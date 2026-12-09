import FirstAidDomain
import Testing

@testable import FirstAidLiveCore

@Suite("CoachPresentation")
struct CoachPresentationTests {

    // MARK: - Attention mode

    @Test("S7 with a CPR overlay is eyes-off")
    func s7CprOverlayIsEyesOff() {
        for mode in [
            "cpr_loop", "continue_compressions", "rate_feedback",
            "arm_posture_feedback", "hand_position_feedback",
        ] {
            #expect(
                CoachPresentation.attentionMode(stage: .s7CprLoop, overlayMode: mode) == .eyesOff,
                "\(mode) at S7 should be eyes-off"
            )
        }
    }

    /// The legacy spelling has to reach the same layout as the current one, or a
    /// rule table that still emits it silently loses the 62pt headline.
    @Test("cpr_quality_feedback folds onto rate_feedback")
    func legacyRateAliasIsEyesOff() {
        #expect(
            CoachPresentation.attentionMode(stage: .s7CprLoop, overlayMode: "cpr_quality_feedback")
                == .eyesOff
        )
        #expect(CoachPresentation.normalizeOverlayMode("cpr_quality_feedback") == "rate_feedback")
    }

    /// The ordering rule: an AED arriving during compressions must win over the
    /// eyes-off layout, even though the session is still at S7.
    @Test("aed_assistance during S7 is glanceable, not eyes-off")
    func aedDuringCompressionsWinsOverEyesOff() {
        #expect(
            CoachPresentation.attentionMode(stage: .s7CprLoop, overlayMode: "aed_assistance")
                == .glanceable
        )
        #expect(
            CoachPresentation.attentionMode(stage: .s7CprLoop, overlayMode: "rescuer_assistance")
                == .glanceable
        )
    }

    @Test("S8 is glanceable whatever the overlay says")
    func s8IsAlwaysGlanceable() {
        #expect(CoachPresentation.attentionMode(stage: .s8Assistance, overlayMode: nil) == .glanceable)
        #expect(
            CoachPresentation.attentionMode(stage: .s8Assistance, overlayMode: "cpr_loop")
                == .glanceable
        )
    }

    /// An overlay the app has not been taught must not promote the screen to its
    /// most attention-hungry layout.
    @Test("unknown overlay at S7 falls back to coach")
    func unknownOverlayFallsBackToCoach() {
        #expect(
            CoachPresentation.attentionMode(stage: .s7CprLoop, overlayMode: "something_new")
                == .coach
        )
        #expect(CoachPresentation.attentionMode(stage: .s7CprLoop, overlayMode: nil) == .coach)
    }

    @Test("a CPR overlay outside S7 is not eyes-off")
    func cprOverlayOutsideS7IsCoach() {
        #expect(
            CoachPresentation.attentionMode(stage: .s6CprReady, overlayMode: "cpr_loop") == .coach
        )
    }

    @Test("every non-CPR stage is coach by default")
    func defaultIsCoach() {
        for stage in AgentStage.allCases where stage != .s7CprLoop && stage != .s8Assistance {
            #expect(
                CoachPresentation.attentionMode(stage: stage, overlayMode: nil) == .coach,
                "\(stage.rawValue) should default to coach"
            )
        }
    }

    @Test("rate sweep only for the rate-ish overlays")
    func rateSweepModes() {
        #expect(CoachPresentation.showsRateSweep("rate_feedback"))
        #expect(CoachPresentation.showsRateSweep("cpr_quality_feedback"))
        #expect(CoachPresentation.showsRateSweep("cpr_loop"))
        #expect(CoachPresentation.showsRateSweep("continue_compressions"))
        #expect(!CoachPresentation.showsRateSweep("hand_position_feedback"))
        #expect(!CoachPresentation.showsRateSweep(nil))
    }

    // MARK: - Stage naming

    /// The screen must never show an engine identifier. Twelve stages, twelve
    /// labels, none of which contain an underscore or a capital S followed by a
    /// digit.
    @Test("every stage has a human label")
    func everyStageHasALabel() {
        for stage in AgentStage.allCases {
            let label = CoachPresentation.stageLabel(stage)
            #expect(!label.isEmpty, "\(stage.rawValue) has no label")
            #expect(!label.contains("_"), "\(stage.rawValue) label leaks an identifier: \(label)")
            #expect(
                label.lowercased() != stage.rawValue.lowercased(),
                "\(stage.rawValue) label is the raw value"
            )
        }
    }

    /// The bug this guards: `AgentStage.ordered` starts at `.s0Init`, so using
    /// `firstIndex(of:)` returns 9 for S9 against a nine-element label array --
    /// an out-of-range crash at the final stage of a real resuscitation.
    @Test("railIndex stays inside railLabels for every stage")
    func railIndexNeverGoesOutOfRange() {
        for stage in AgentStage.allCases {
            let index = CoachPresentation.railIndex(stage)
            #expect(index <= CoachPresentation.railLabels.count, "\(stage.rawValue) -> \(index)")
            if index > 0 {
                // 1-based: index N means labels[0..<N] are lit.
                #expect(CoachPresentation.railLabels.indices.contains(index - 1))
            }
        }
    }

    @Test("railIndex is 1-based over S1...S9")
    func railIndexIsOneBased() {
        #expect(CoachPresentation.railIndex(.s0Init) == 0)
        #expect(CoachPresentation.railIndex(.s1SceneSafe) == 1)
        #expect(CoachPresentation.railIndex(.s7CprLoop) == 7)
        #expect(CoachPresentation.railIndex(.s9Handover) == 9)
        #expect(CoachPresentation.railLabels.count == 9)
    }

    @Test("monitor stages sit off the rail")
    func monitorStagesAreOffRail() {
        #expect(CoachPresentation.railIndex(.monitorResponse) == -1)
        #expect(CoachPresentation.railIndex(.monitorBreathing) == -1)
    }

    /// Android's rail names segments 4 and 5 identically, which makes them
    /// indistinguishable on screen and a stutter under VoiceOver.
    @Test("rail labels are unique")
    func railLabelsAreUnique() {
        #expect(Set(CoachPresentation.railLabels).count == CoachPresentation.railLabels.count)
    }

    // MARK: - Quality tone

    @Test("quality bands")
    func qualityBands() {
        #expect(CoachPresentation.qualityTone(score: 95, stage: .s7CprLoop) == .good)
        #expect(CoachPresentation.qualityTone(score: 80, stage: .s7CprLoop) == .good)
        #expect(CoachPresentation.qualityTone(score: 79, stage: .s7CprLoop) == .steady)
        #expect(CoachPresentation.qualityTone(score: 60, stage: .s7CprLoop) == .steady)
        #expect(CoachPresentation.qualityTone(score: 59, stage: .s7CprLoop) == .adjust)
        #expect(CoachPresentation.qualityTone(score: 0, stage: .s7CprLoop) == .adjust)
    }

    /// A missing score during compressions means "measuring", not "terrible".
    /// Outside them it means the readout should not be on screen at all.
    @Test("a missing score is pending during CPR and hidden elsewhere")
    func missingScoreIsPendingOnlyDuringCpr() {
        #expect(CoachPresentation.qualityTone(score: nil, stage: .s6CprReady) == .pending)
        #expect(CoachPresentation.qualityTone(score: nil, stage: .s7CprLoop) == .pending)
        #expect(CoachPresentation.qualityTone(score: nil, stage: .s8Assistance) == .pending)
        #expect(CoachPresentation.qualityTone(score: nil, stage: .s1SceneSafe) == nil)
        #expect(CoachPresentation.qualityTone(score: nil, stage: .s9Handover) == nil)
    }

    /// Zero is a measurement; nil is the absence of one. They must not render
    /// the same, or a gated frame reads as failing technique.
    @Test("score 0 and score nil are different outcomes")
    func zeroIsNotNil() {
        #expect(CoachPresentation.qualityTone(score: 0, stage: .s7CprLoop) == .adjust)
        #expect(CoachPresentation.qualityTone(score: nil, stage: .s7CprLoop) == .pending)
    }

    // MARK: - Tool titles

    @Test("tool titles never leak the raw type")
    func toolTitlesAreHuman() {
        #expect(CoachPresentation.toolTitle("share_recorded_video") == "分享录像")
        #expect(CoachPresentation.toolTitle("generate_handover_report") == "生成交接报告")
        #expect(CoachPresentation.toolTitle("emergency_call") == "呼叫 120")
        #expect(CoachPresentation.toolTitle("brand_new_tool") == "需要确认")
        #expect(!CoachPresentation.toolTitle("brand_new_tool").contains("_"))
    }
}
