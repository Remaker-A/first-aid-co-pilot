import FirstAidDomain

/// The go/no-go decision for starting compressions.
///
/// Port of `src/engine/cprStartRule.js`. This is the single most consequential
/// function in the agent: it is the only place that decides whether a bystander is
/// told to press on someone's chest.
///
/// Deliberately kept as a pure function of confirmed facts with no model in the
/// loop. Gemma can reword the instruction that results, but cannot influence this.
public enum CprStartRule {

    /// Reason codes attached to the resulting guidance action, so a session log can
    /// be audited after the fact for *why* CPR was or was not started.
    public enum Reason: String, Sendable {
        case adultScope = "adult_scope"
        case outOfScope = "adult_scope_not_confirmed"
        case unresponsive
        case responsive
        case normalBreathing = "normal_breathing"
        case noNormalBreathing = "no_normal_breathing"
        case conflict = "conflicting_facts"
    }

    /// Decides whether to start CPR from the confirmed facts.
    ///
    /// Order of the guards is the clinical protocol, and each early return exists to
    /// stop a later, more aggressive branch from being reached:
    ///
    /// 1. **Unresolved conflict wins over everything.** Two sources disagreeing about
    ///    responsiveness or breathing means we ask again rather than guess. A wrong
    ///    guess here is either compressions on a breathing patient or none on an
    ///    arrested one.
    /// 2. **Out of scope.** This build only covers adult CPR; without a confirmed
    ///    adult patient the flow freezes and defers to 120.
    /// 3. **Responsive, or breathing normally.** Either rules out arrest, so monitor
    ///    and call for help instead of compressing.
    /// 4. Otherwise: unresponsive plus a positive finding of absent/agonal breathing
    ///    starts CPR. Unresponsive with breathing still *unknown* only prepares the
    ///    emergency call -- silence about breathing is not evidence of arrest.
    ///
    /// Note `agonalBreathing == true` counts as "no normal breathing": agonal gasping
    /// is the single most commonly missed sign of arrest, and treating it as breathing
    /// is the classic fatal error this rule exists to prevent.
    public static func decide(_ state: SessionState) -> CprStartDecision {
        if hasUnresolvedConflict(state.confirmedFacts) {
            return .recheckOnConflict
        }

        let adult = state.scope.adultLikely.resolved == true
        let unresponsive = state.confirmedFacts.responsive.resolved == false
        let normalBreathing = state.confirmedFacts.normalBreathing.resolved == true
        let noNormalBreathing = state.confirmedFacts.normalBreathing.resolved == false
            || state.confirmedFacts.agonalBreathing.resolved == true

        guard adult else { return .outOfScope }
        guard unresponsive else { return .monitorAndCallHelp }
        guard !normalBreathing else { return .monitorAndCallHelp }

        return noNormalBreathing ? .startCpr : .prepareEmergencyCall
    }

    /// Reason codes for the current decision, in the same order the Node core emits
    /// them so serialised actions stay comparable.
    public static func reasonCodes(_ state: SessionState) -> [String] {
        var codes: [String] = []

        if hasUnresolvedConflict(state.confirmedFacts) {
            codes.append(Reason.conflict.rawValue)
        }

        codes.append(
            state.scope.adultLikely.resolved == true
                ? Reason.adultScope.rawValue
                : Reason.outOfScope.rawValue
        )

        if state.confirmedFacts.responsive.resolved == false {
            codes.append(Reason.unresponsive.rawValue)
        } else if state.confirmedFacts.responsive.resolved == true {
            codes.append(Reason.responsive.rawValue)
        }

        if state.confirmedFacts.normalBreathing.resolved == true {
            codes.append(Reason.normalBreathing.rawValue)
        } else if state.confirmedFacts.normalBreathing.resolved == false
            || state.confirmedFacts.agonalBreathing.resolved == true {
            codes.append(Reason.noNormalBreathing.rawValue)
        }

        return codes
    }

    /// True while any disagreement is still open.
    ///
    /// A conflict counts as open unless explicitly marked `resolved: true` -- absent
    /// or malformed resolution is treated as unresolved, which keeps the safe
    /// direction (ask again) as the default.
    static func hasUnresolvedConflict(_ facts: SessionState.ConfirmedFacts) -> Bool {
        if facts.recheckRequired == true { return true }
        guard !facts.conflicts.isEmpty else { return false }
        return facts.conflicts.contains { $0["resolved"]?.boolValue != true }
    }
}
