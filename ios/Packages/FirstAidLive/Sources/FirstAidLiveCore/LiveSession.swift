import Foundation
import FirstAidDomain
import FirstAidEngine
import FirstAidKnowledge
import FirstAidReport

/// One rescue session: the single owner of `SessionState` on the device.
///
/// Everything the phone observes -- a spoken sentence, a button tap, a camera
/// frame, a tool result -- becomes a `PerceptionEvent` and arrives here. Nothing
/// else in the app may hold or mutate `SessionState`; the rule that
/// `SessionReducer` is its only writer (documented at the top of
/// `SessionReducer.swift`, and required by `docs/Android_Development_Prep.md` §11)
/// only holds if there is exactly one place that calls it.
///
/// This type deliberately does *no* medical reasoning of its own. It is bookkeeping
/// around `AgentTurnRunner.run`: hold the state between turns, hold the throttle
/// store the cooldowns live in, write the log the handover report is generated
/// from. If you find yourself adding an `if stage == ...` here, it belongs in
/// `FirstAidEngine` instead.
///
/// Not thread-safe, and intentionally so: `submit` must be serialised because two
/// concurrent turns would each reduce from the same `state` and one would win
/// silently. Callers drive it from the main actor (see `LiveSessionViewModel`).
public final class LiveSession {

    /// The state as of the last completed turn. Nil until the first event, which
    /// is when `SessionReducer.reduce` synthesises the initial state.
    public private(set) var state: SessionState?

    public let sessionID: String

    private let clock: Clock
    private let idGenerator: IDGenerator
    private let knowledge: KnowledgeBase

    /// Holds the `min_interval_ms` cooldowns and the 60-second repeat-TTS window.
    /// Must live as long as the session: a fresh store per turn would make every
    /// throttle check pass and the coach would repeat itself continuously.
    private let throttleStore = ThrottleStore()

    /// Feeds `HandoverReportGenerator`. Records every event, state and action in
    /// the order they happened, which is also the order the handover timeline is
    /// rendered in.
    public let log: SessionLog

    public init(
        sessionID: String? = nil,
        clock: Clock = SystemClock(),
        idGenerator: IDGenerator = UUIDGenerator(),
        knowledge: KnowledgeBase = KnowledgeBaseLoader.shared
    ) {
        let resolvedID = sessionID ?? idGenerator.next(prefix: "sess")
        self.sessionID = resolvedID
        self.clock = clock
        self.idGenerator = idGenerator
        self.knowledge = knowledge
        self.log = SessionLog(sessionId: resolvedID, now: clock.nowISO8601)
    }

    /// Rebuilds the in-memory owner from a privacy-filtered persistence snapshot.
    ///
    /// This intentionally does not submit `session_started`, create a throttle
    /// entry, or dispatch any guidance. The restored state is a record of facts
    /// already confirmed before the interruption; it becomes active only when the
    /// host explicitly chooses the phase-appropriate recovery path.
    public init(
        restoring snapshot: EmergencySessionSnapshot,
        clock: Clock = SystemClock(),
        idGenerator: IDGenerator = UUIDGenerator(),
        knowledge: KnowledgeBase = KnowledgeBaseLoader.shared
    ) {
        precondition(snapshot.isSupported(), "Only a supported emergency snapshot may restore a session")
        self.sessionID = snapshot.sessionID
        self.clock = clock
        self.idGenerator = idGenerator
        self.knowledge = knowledge
        self.state = snapshot.state
        self.log = SessionLog(restoring: snapshot.log, now: clock.nowISO8601)
    }

    /// Makes the one permitted persistence projection for the current session.
    /// `LiveSession` remains the only owner of mutable clinical state; callers get
    /// an immutable, sanitised snapshot rather than a direct mutation path.
    public func recoverySnapshot(
        presentation: RecoveryPresentation,
        metronomeBpm: Int?
    ) -> EmergencySessionSnapshot? {
        guard let state else { return nil }
        return EmergencySessionSnapshot.capture(
            state: state,
            log: log.toJSON(),
            presentation: presentation,
            metronomeBpm: metronomeBpm,
            now: clock.nowISO8601()
        )
    }

    /// Runs one agent turn and returns everything it produced.
    ///
    /// The action may be nil for three different reasons and the caller usually
    /// wants to tell them apart, which is why the whole `AgentTurnResult` is
    /// returned rather than just the action:
    ///   - `source == "throttled"`: suppressed by a cooldown, working as intended.
    ///   - `action == nil, source == nil`: the state machine had nothing to say.
    ///   - `validation?.ok == false`: the validator rejected the candidate.
    @discardableResult
    public func submit(_ event: PerceptionEvent) -> AgentTurnResult {
        // `state` is nil before the first turn. Encoding a nil Optional at top
        // level is not the same as encoding an empty object -- it yields `null`,
        // which every `state["..."]` lookup downstream would silently miss -- so
        // the nil case is mapped explicitly.
        log.recordEvent(
            event: JSONValue.encodingOrEmpty(event),
            state: state.map(JSONValue.encodingOrEmpty) ?? .object([:])
        )

        let result = AgentTurnRunner.run(
            state: state,
            event: event,
            clock: clock,
            idGenerator: idGenerator,
            throttleStore: throttleStore,
            knowledge: knowledge,
            callBriefGenerator: callBriefGenerator
        )
        state = result.state

        let stateJSON = JSONValue.encodingOrEmpty(result.state)
        log.recordState(state: stateJSON, event: JSONValue.encodingOrEmpty(event))
        if let action = result.action {
            log.recordAction(
                action: JSONValue.encodingOrEmpty(action),
                state: stateJSON,
                validation: Self.validationJSON(result.validation)
            )
        }
        return result
    }

    /// `ValidationResult` is `Sendable` but not `Encodable` -- it carries two
    /// `NormalizedAction`s and was never meant to go on the wire whole. Built by
    /// hand rather than by adding a conformance upstream, and only the two fields
    /// `SessionLog.recordAction` actually reads (`ok`, `violations`) are included.
    private static func validationJSON(_ validation: ValidationResult?) -> JSONValue {
        guard let validation else { return .object([:]) }
        return .object([
            "ok": .bool(validation.ok),
            "violations": .array(validation.violations.map(JSONValue.string)),
        ])
    }

    /// Builds the 120 dispatcher script for the S5 action.
    ///
    /// `AgentTurnRunner` takes this as a closure rather than calling
    /// `CallBrief.generateCallBrief` itself because `FirstAidEngine` must not
    /// depend on `FirstAidReport` -- the injection point exists precisely so the
    /// app layer can supply it (`AgentTurnRunner.swift:8`). Without it the S5
    /// action still fires, but its `call_brief` and the `briefing.script` inside
    /// its `emergency_call` tool action are both absent, so the rescuer sees a
    /// "calling 120" screen with nothing to read out.
    private var callBriefGenerator: CallBriefGenerator {
        { [clock] state in
            let brief = CallBrief.generateCallBrief(
                state: JSONValue.encodingOrEmpty(state),
                options: .object(["generatedAt": .string(clock.nowISO8601())])
            )
            return JSONValue.encodingOrEmpty(brief)
        }
    }

    // MARK: - Handover report

    /// Generates the handover report from everything recorded so far.
    ///
    /// Called by the tool sink when the S9 action emits its
    /// `generate_handover_report` tool action. The result's presence must then be
    /// fed back in as a `PerceptionEvent` (see
    /// `PerceptionEventFactory.handoverReportGenerated`) -- that second turn is
    /// what makes S9 say "report generated" instead of repeating "handing over".
    public func generateHandoverReport() -> HandoverReportGenerator.HandoverReport {
        HandoverReportGenerator.generateHandoverReport(
            logInput: JSONValue.encodingOrEmpty(log.toJSON()),
            state: state.map(JSONValue.encodingOrEmpty) ?? .object([:]),
            options: .object(["generatedAt": .string(clock.nowISO8601())])
        )
    }

    /// Runs optional S9 narration over an already-published deterministic
    /// report. The returned value always preserves that report as `text/json`;
    /// model failure can only select the template fallback.
    public func generateHandoverNarrative(
        report: HandoverReportGenerator.HandoverReport,
        runtime: any HandoverNarrative.GemmaNarrativeRuntime
    ) async -> HandoverNarrative.HandoverNarrativeResult {
        await HandoverNarrative.generateHandoverNarrative(inputs: .init(
            logInput: JSONValue.encodingOrEmpty(log.toJSON()),
            state: state.map(JSONValue.encodingOrEmpty) ?? .object([:]),
            options: .object(["generatedAt": .string(clock.nowISO8601())]),
            report: report,
            runtime: runtime,
            sessionId: sessionID
        ))
    }
}
