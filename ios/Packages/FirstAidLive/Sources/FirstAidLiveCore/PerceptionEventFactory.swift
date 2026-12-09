import Foundation
import FirstAidDomain
import FirstAidRouting

/// The five buttons the state machine can put on screen.
///
/// These are not invented here: `AgentTurnRunner.buildStateAction` attaches a
/// `primary_button` with one of these `action` strings to S1, S2, S3, S5 and S6.
/// The enum exists so a typo becomes a compile error rather than a button that
/// silently does nothing, and so the UI can round-trip the string it was handed.
public enum RescuerButton: String, CaseIterable, Sendable {
    case markSceneSafe = "mark_scene_safe"
    case markUnresponsive = "mark_unresponsive"
    case markNoNormalBreathing = "mark_no_normal_breathing"
    case markEmergencyCalled = "mark_emergency_called"
    case markCprReady = "mark_cpr_ready"
}

/// Builds `PerceptionEvent`s from what the phone observed.
///
/// Every input path the app has -- speech, buttons, camera, tool callbacks --
/// converges here, because `SessionReducer` accepts nothing else. The rule the
/// event schema enforces is that perception reports *facts and confidence only*:
/// nothing built here may name a stage or decide anything. If a method here ever
/// needs to know the current stage for a reason other than intent routing, that
/// is a sign the decision belongs in `FirstAidEngine`.
public struct PerceptionEventFactory: Sendable {

    /// What the reducer credits a deliberate host-app report with.
    ///
    /// Matches the hard-coded 0.9 that `SessionReducer.reduceMetadata` already
    /// applies to metadata facts, and for the same stated reason: metadata "comes
    /// from the host app (a button press, a config flag), which the JS treats as
    /// near-certain". A rescuer tapping 「无正常呼吸」 is exactly that, so button
    /// events are scored identically rather than left unscored -- an unscored fact
    /// records `nil`, which loses every arbitration against a later sensor reading.
    public static let buttonConfidence: Double = 0.9

    private let sessionID: String
    private let clock: Clock
    private let idGenerator: IDGenerator

    public init(sessionID: String, clock: Clock, idGenerator: IDGenerator) {
        self.sessionID = sessionID
        self.clock = clock
        self.idGenerator = idGenerator
    }

    // MARK: - Session lifecycle

    /// The opening event. Also the only place `adult_likely` gets confirmed.
    ///
    /// That matters more than it looks: `CprStartRule.decide` returns
    /// `OUT_OF_SCOPE` -- which freezes the stage and defers to 120 -- for any
    /// session where `scope.adult_likely` is not resolved true, and *no stage of
    /// the state machine ever asks for it*. So if this event omits it, the coach
    /// gets stuck at S1 repeating "本版本只支持成人 CPR 指导" forever. The Node
    /// voice service seeds it the same way (`src/voice/server.js:488`).
    ///
    /// Sent through `metadata` rather than `patient_state` so it takes
    /// `reduceMetadata`'s scope path, which records it at 0.9 without writing an
    /// evidence row -- scope is a session parameter, not a clinical observation.
    public func sessionStarted(adultLikely: Bool = true) -> PerceptionEvent {
        makeEvent(
            eventType: .sessionStarted,
            source: .device,
            metadata: ["adult_likely": .bool(adultLikely)]
        )
    }

    /// Paramedics are here. Outranks every other transition (`StageTransition.next`
    /// checks it before the per-stage switch), so it works from any stage.
    public func handoverRequested() -> PerceptionEvent {
        makeEvent(eventType: .handoverRequested, source: .device)
    }

    /// A fresh, metadata-only confirmation shown after an interrupted CPR loop.
    /// It carries no observation copied from disk: the rescuer's explicit answer
    /// is what authorises the existing reducer to produce a new CPR guidance turn.
    public func recoveryConfirmed(stage: AgentStage) -> PerceptionEvent {
        makeEvent(
            eventType: .deviceStateUpdate,
            source: .device,
            stageHint: stage,
            metadata: ["recovery_confirmed": .bool(true)]
        )
    }

    /// Builds the two host-orchestrated follow-ups that must not wait for another
    /// rescuer utterance after absent normal breathing has been established.
    ///
    /// S4 is a deterministic conclusion from the already persisted adult,
    /// unresponsive and no-normal-breathing facts. S5 starts the emergency-call
    /// tool flow. Encoding both as device events keeps them out of the user's
    /// evidence trail and prevents synthetic speech intents from being mistaken
    /// for observations.
    public func automaticAdvance(from stage: AgentStage) -> PerceptionEvent? {
        let metadata: [String: JSONValue] = [
            "auto_advance": .bool(true),
            "auto_advance_from": .string(stage.rawValue),
        ]

        switch stage {
        case .s4SuspectedArrest:
            return makeEvent(
                eventType: .deviceStateUpdate,
                source: .device,
                stageHint: stage,
                metadata: metadata
            )

        case .s5CallEmergency:
            return makeEvent(
                eventType: .deviceStateUpdate,
                source: .device,
                stageHint: stage,
                deviceState: .object([
                    "emergency_call_started": .bool(true),
                    "emergency_call_status": .string("started"),
                ]),
                metadata: metadata
            )

        default:
            return nil
        }
    }

    // MARK: - Speech

    /// Routes a final ASR transcript through the deterministic resolver and wraps
    /// the result as an event.
    ///
    /// Returns the `ResolvedIntent` alongside the event because the caller needs
    /// it for two things the event cannot carry: whether to escalate to the async
    /// Gemma NLU pass (`escalated` / `fallbackReason`), and what to show as the
    /// recognised-intent debug line.
    ///
    /// `confidence` is the ASR's own, not the router's. `PerceptionEvent.UserInput`
    /// documents why that must be a real measurement rather than a constant: the
    /// confidence gates read it directly.
    public func transcript(
        _ text: String,
        stage: AgentStage,
        asrConfidence: Double?,
        options: IntentResolver.Options = IntentResolver.Options()
    ) -> (event: PerceptionEvent, resolved: ResolvedIntent) {
        let resolved = IntentResolver.resolve(transcript: text, stage: stage, options: options)
        let event = makeEvent(
            eventType: .userResponse,
            source: .stt,
            stageHint: stage,
            userInput: UserInput(
                transcript: text,
                intent: resolved.intent,
                confidence: asrConfidence,
                raw: .string(text)
            ),
            cprQuality: cprStartPayload(
                intent: resolved.intent,
                stage: stage,
                confidence: asrConfidence
            )
        )
        return (event, resolved)
    }

    /// Write-back of an asynchronous on-device Gemma NLU resolution.
    ///
    /// **`confidence` is deliberately not a parameter.** `SessionReducer.userConfidence`
    /// credits an *unscored* `gemma_nlu` turn with the strong floor (0.75); passing
    /// the NLU's own label confidence (0.7) instead hits the `numberOrNil` branch
    /// first and records 0.7, which is *below* the floor and loses to the next
    /// conflicting sensor reading. Making it un-passable is the cheapest way to
    /// keep that inversion un-writable. See `docs/iOS_Gemma_NLU_Design.md` §6.4.
    public func gemmaNlu(transcript: String, intent: Intent, stage: AgentStage) -> PerceptionEvent {
        makeEvent(
            eventType: .userResponse,
            source: .gemmaNlu,
            stageHint: stage,
            userInput: UserInput(
                transcript: transcript,
                intent: intent,
                confidence: nil,
                raw: .string(transcript)
            ),
            cprQuality: cprStartPayload(intent: intent, stage: stage, confidence: nil)
        )
    }

    /// Writes a safety-sensitive model candidate only after explicit rescuer
    /// confirmation. The original model decision remains attributable in
    /// metadata while the reducer receives the user's deliberate confidence.
    public func userConfirmedGemma(
        candidate: GemmaIntentCandidate,
        confirmationMethod: String
    ) -> PerceptionEvent {
        makeEvent(
            eventType: .userResponse,
            source: .userConfirmedGemma,
            stageHint: candidate.stage,
            userInput: UserInput(
                transcript: candidate.transcript,
                intent: candidate.intent,
                confidence: 1.0,
                raw: .string(candidate.transcript)
            ),
            cprQuality: cprStartPayload(
                intent: candidate.intent,
                stage: candidate.stage,
                confidence: 1.0
            ),
            metadata: [
                "gemma_candidate_id": .string(candidate.id),
                "gemma_model_intent": .string(candidate.intent.rawValue),
                "gemma_original_transcript": .string(candidate.transcript),
                "gemma_confirmation_method": .string(confirmationMethod),
            ]
        )
    }

    // MARK: - Buttons

    /// Turns a tap on the action's `primary_button` into the observation it claims.
    ///
    /// Each case takes the reducer path that actually persists the fact, which is
    /// not the same path for all five:
    ///
    /// - `scene_safe` has a metadata path (`reduceMetadata`'s `scope` helper), which
    ///   is the documented "button press" route and records at 0.9 with no evidence
    ///   row.
    /// - `unresponsive` / `no_normal_breathing` are clinical facts with no metadata
    ///   route, so they go through `reduceUserIntent` as intents and get an explicit
    ///   confidence.
    /// - `emergency_called` writes `device_state.emergency_call_started`, which
    ///   `reduceDeviceState` turns into a persistent `tool_state.emergency_call_status
    ///   = "started"`. The `emergency_called` intent alone would satisfy
    ///   `isEmergencyCallStarted` for exactly one turn and then evaporate.
    /// - `cpr_ready` reports compressions rather than readiness: S6 advances on
    ///   `cpr_state.started` or an actionable quality event, and there is no
    ///   "ready" fact. `compressions_started: true` is the honest encoding of
    ///   「我开始按了」.
    public func button(_ button: RescuerButton, stage: AgentStage) -> PerceptionEvent {
        switch button {
        case .markSceneSafe:
            return makeEvent(
                eventType: .userResponse, source: .device, stageHint: stage,
                metadata: ["scene_safe": .bool(true)]
            )

        case .markUnresponsive:
            return intentEvent(.patientUnresponsive, stage: stage)

        case .markNoNormalBreathing:
            return intentEvent(.noNormalBreathing, stage: stage)

        case .markEmergencyCalled:
            return makeEvent(
                eventType: .deviceStateUpdate, source: .device, stageHint: stage,
                deviceState: .object(["emergency_call_started": .bool(true)])
            )

        case .markCprReady:
            return makeEvent(
                eventType: .cprQualityUpdate, source: .device, stageHint: stage,
                cprQuality: .object([
                    "compressions_started": .bool(true),
                    "confidence": .double(Self.buttonConfidence),
                ])
            )
        }
    }

    /// A button-equivalent fact reported as an intent, at button confidence.
    /// Also the entry point for the demo/self-test script, which needs to inject
    /// intents (`aed_available`, `signs_of_life`) that have no button.
    public func intentEvent(_ intent: Intent, stage: AgentStage) -> PerceptionEvent {
        makeEvent(
            eventType: .userResponse,
            source: .device,
            stageHint: stage,
            userInput: UserInput(intent: intent, confidence: Self.buttonConfidence),
            cprQuality: cprStartPayload(
                intent: intent,
                stage: stage,
                confidence: Self.buttonConfidence
            )
        )
    }

    /// S6 advances only from an actionable CPR-quality observation; a routing-only
    /// `continue_cpr` intent is not sufficient. Preserve the user's intent for the
    /// timeline while adding the same honest `compressions_started` observation the
    /// primary button emits. It is deliberately stage-scoped so acknowledgements at
    /// S5 and resume commands at S8 keep their existing semantics.
    private func cprStartPayload(
        intent: Intent?, stage: AgentStage, confidence: Double?
    ) -> JSONValue? {
        guard stage == .s6CprReady, intent == Intent("continue_cpr") else { return nil }
        var payload: [String: JSONValue] = ["compressions_started": .bool(true)]
        if let confidence, confidence.isFinite {
            payload["confidence"] = .double(confidence)
        }
        return .object(payload)
    }

    // MARK: - Vision

    /// One CPR-quality observation from the camera.
    ///
    /// Sent as `.visionCpr` so `CprEventGuards` applies the vision-only reliability
    /// gate: a frame whose pose was not trustworthy still gets recorded in the
    /// session log but may not advance stages or fire corrections. The gate keys
    /// off an *explicit* `vision_ready: false`, so the field is always written
    /// rather than omitted when unready.
    public func cprQuality(_ quality: JSONValue, visionReady: Bool) -> PerceptionEvent {
        var payload = quality.objectValue ?? [:]
        payload["vision_ready"] = .bool(visionReady)
        return makeEvent(
            eventType: .cprQualityUpdate,
            source: .visionCpr,
            cprQuality: .object(payload)
        )
    }

    // MARK: - Tool results

    /// The handover report finished generating.
    ///
    /// S9 emits its guidance twice by design: the first action says "我在生成交接
    /// 报告" and carries the `generate_handover_report` tool action; feeding this
    /// event back is what produces the second, "报告已生成". Without it the coach
    /// never confirms the report exists.
    public func handoverReportGenerated() -> PerceptionEvent {
        makeEvent(
            eventType: .toolResult,
            source: .device,
            metadata: ["handover_report_generated": .bool(true)]
        )
    }

    /// Attaches one normalized GPS reading in the envelope `SessionReducer`
    /// consumes for tool callbacks.
    public func attachedGPSLocation(_ sample: EmergencyLocationSample) -> PerceptionEvent {
        makeEvent(
            eventType: .toolResult,
            source: .device,
            metadata: [
                "tool_result": .object([
                    "type": .string("attach_gps_location"),
                    "status": .string("attached"),
                    "location": sample.jsonValue,
                ]),
            ]
        )
    }

    public func toolResult(type: String, payload: [String: JSONValue] = [:]) -> PerceptionEvent {
        var metadata = payload
        metadata["tool_type"] = .string(type)
        return makeEvent(eventType: .toolResult, source: .device, metadata: metadata)
    }

    // MARK: - Construction

    /// `ttlMs` is left at the schema default of 5000 for every event built here.
    ///
    /// That is a real constraint, not a formality: `SessionReducer` drops any event
    /// whose timestamp is more than `ttl_ms` behind the clock, so an event must be
    /// submitted promptly after it is built. Buffering one across an `await` that
    /// might take five seconds silently discards it.
    private func makeEvent(
        eventType: EventType,
        source: EventSource,
        stageHint: AgentStage? = nil,
        userInput: UserInput? = nil,
        cprQuality: JSONValue? = nil,
        deviceState: JSONValue? = nil,
        metadata: [String: JSONValue] = [:]
    ) -> PerceptionEvent {
        PerceptionEvent(
            eventID: idGenerator.next(prefix: "evt"),
            sessionID: sessionID,
            timestamp: clock.nowISO8601(),
            mode: .realPerception,
            source: source,
            eventType: eventType,
            stageHint: stageHint,
            userInput: userInput,
            cprQuality: cprQuality,
            deviceState: deviceState,
            metadata: metadata
        )
    }
}
