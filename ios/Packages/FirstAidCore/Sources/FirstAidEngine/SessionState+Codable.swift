import Foundation
import FirstAidDomain

/// `Codable` conformance for `SessionState` and all nested types.
///
/// The Node core stores each `FactSlot<T>` as three sibling keys in the JSON
/// object (`key`, `key_source`, `key_confidence`). Swift codegen would produce
/// a nested object (`{"value":…,"source":…,"confidence":…}`), which diverges
/// from the wire format and breaks conformance corpus comparison. Every struct
/// that contains a `FactSlot` field therefore uses a custom `init(from:)` and
/// `encode(to:)` that flatten the slot into sibling keys.
///
/// `Tristate<JSONValue>` fields use the `decodeTristate`/`encodeTristate`
/// helpers already defined in `Tristate.swift`.

// MARK: - SessionState

extension SessionState: Codable {
    // Top-level keys beyond this known set are preserved verbatim in `extra`
    // (see the doc comment on `SessionState.extra`).
    struct KnownKeys: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
        static let sessionID = KnownKeys(stringValue: "session_id")!
        static let mode = KnownKeys(stringValue: "mode")!
        static let currentStage = KnownKeys(stringValue: "current_stage")!
        static let previousStage = KnownKeys(stringValue: "previous_stage")!
        static let startedAt = KnownKeys(stringValue: "started_at")!
        static let updatedAt = KnownKeys(stringValue: "updated_at")!
        static let scope = KnownKeys(stringValue: "scope")!
        static let confirmedFacts = KnownKeys(stringValue: "confirmed_facts")!
        static let toolState = KnownKeys(stringValue: "tool_state")!
        static let location = KnownKeys(stringValue: "location")!
        static let cprState = KnownKeys(stringValue: "cpr_state")!
        static let rescuerState = KnownKeys(stringValue: "rescuer_state")!
        static let dialogueState = KnownKeys(stringValue: "dialogue_state")!
        static let actionControl = KnownKeys(stringValue: "action_control")!
        static let handoverTimeline = KnownKeys(stringValue: "handover_timeline")!
        static let demoState = KnownKeys(stringValue: "demo_state")!
        static let lastEvent = KnownKeys(stringValue: "last_event")!
        static let known: Set<String> = [
            "session_id", "mode", "current_stage", "previous_stage",
            "started_at", "updated_at", "scope", "confirmed_facts", "tool_state",
            "location", "cpr_state", "rescuer_state", "dialogue_state",
            "action_control", "handover_timeline", "demo_state", "last_event",
        ]
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: KnownKeys.self)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "demo_assisted"
        currentStage = try c.decode(AgentStage.self, forKey: .currentStage)
        previousStage = try c.decodeIfPresent(AgentStage.self, forKey: .previousStage)
        startedAt = try c.decode(String.self, forKey: .startedAt)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
        scope = try c.decode(Scope.self, forKey: .scope)
        confirmedFacts = try c.decode(ConfirmedFacts.self, forKey: .confirmedFacts)
        toolState = try c.decode(ToolState.self, forKey: .toolState)
        location = try c.decodeIfPresent(JSONValue.self, forKey: .location)
        cprState = try c.decode(CprState.self, forKey: .cprState)
        // JS default state is `rescuer_state: null` (types.js:232) until the
        // reducer's first rescuer_state_update merges into it — some fixtures
        // (demo replay seeds) omit the key entirely. Both absent and explicit
        // null clone through `sessionReducer.js`'s `{ ...(state.rescuer_state ?? {}) }`
        // as a truly empty `{}`, not `RescuerState()`'s struct default (which bakes
        // in `hesitation_seconds: 0` to match the *other* JS factory,
        // `sessionReducer.js`'s own `createInitialSessionState`).
        if let decoded = try c.decodeIfPresent(RescuerState.self, forKey: .rescuerState) {
            rescuerState = decoded
        } else {
            var empty = RescuerState()
            empty.hesitationSeconds = .absent
            empty.sourceDeclared = false
            rescuerState = empty
        }
        dialogueState = try c.decode(DialogueState.self, forKey: .dialogueState)
        actionControl = try c.decode(ActionControl.self, forKey: .actionControl)
        handoverTimeline = try c.decodeIfPresent([JSONValue].self, forKey: .handoverTimeline) ?? []
        demoState = try c.decode(DemoState.self, forKey: .demoState)
        lastEvent = try c.decodeIfPresent(JSONValue.self, forKey: .lastEvent)
        var ext: [String: JSONValue] = [:]
        for key in c.allKeys where !KnownKeys.known.contains(key.stringValue) {
            ext[key.stringValue] = try c.decode(JSONValue.self, forKey: key)
        }
        extra = ext
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: KnownKeys.self)
        try c.encode(sessionID, forKey: .sessionID)
        try c.encode(mode, forKey: .mode)
        try c.encode(currentStage, forKey: .currentStage)
        try c.encode(previousStage, forKey: .previousStage)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(scope, forKey: .scope)
        try c.encode(confirmedFacts, forKey: .confirmedFacts)
        try c.encode(toolState, forKey: .toolState)
        try c.encode(location, forKey: .location)
        try c.encode(cprState, forKey: .cprState)
        try c.encode(rescuerState, forKey: .rescuerState)
        try c.encode(dialogueState, forKey: .dialogueState)
        try c.encode(actionControl, forKey: .actionControl)
        try c.encode(handoverTimeline, forKey: .handoverTimeline)
        try c.encode(demoState, forKey: .demoState)
        try c.encode(lastEvent, forKey: .lastEvent)
        for (key, value) in extra {
            try c.encode(value, forKey: KnownKeys(stringValue: key)!)
        }
    }
}

// MARK: - Scope

extension SessionState.Scope: Codable {
    enum CodingKeys: String, CodingKey {
        case scenario
        case adultLikely = "adult_likely"
        case adultLikelySource = "adult_likely_source"
        case adultLikelyConfidence = "adult_likely_confidence"
        case sceneSafe = "scene_safe"
        case sceneSafeSource = "scene_safe_source"
        case sceneSafeConfidence = "scene_safe_confidence"
        case entrySource = "entry_source"
        case wakePhrase = "wake_phrase"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scenario = try c.decodeIfPresent(String.self, forKey: .scenario)
            ?? "adult_suspected_cardiac_arrest_cpr"
        adultLikely = FactSlot(
            value: try c.decodeTristate(Bool.self, forKey: .adultLikely),
            source: try c.decodeIfPresent(String.self, forKey: .adultLikelySource),
            confidence: try c.decodeIfPresent(Double.self, forKey: .adultLikelyConfidence),
            sourceConfidenceDeclared: c.contains(.adultLikelySource) || c.contains(.adultLikelyConfidence)
        )
        sceneSafe = FactSlot(
            value: try c.decodeTristate(Bool.self, forKey: .sceneSafe),
            source: try c.decodeIfPresent(String.self, forKey: .sceneSafeSource),
            confidence: try c.decodeIfPresent(Double.self, forKey: .sceneSafeConfidence),
            sourceConfidenceDeclared: c.contains(.sceneSafeSource) || c.contains(.sceneSafeConfidence)
        )
        entrySource = try c.decodeIfPresent(String.self, forKey: .entrySource)
        wakePhrase = try c.decodeIfPresent(JSONValue.self, forKey: .wakePhrase)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(scenario, forKey: .scenario)
        try c.encodeTristate(adultLikely.value, forKey: .adultLikely)
        // `sessionReducer.js`'s own factory declares adult_likely_source/
        // _confidence as null upfront; `domain/types.js`'s does not declare them
        // at all until updateScopeFact assigns them for the first time.
        // `sourceConfidenceDeclared` (set by `applyFact`) tracks which shape this
        // state came from, so replay fixtures round-trip without inventing keys.
        if adultLikely.sourceConfidenceDeclared {
            try c.encode(adultLikely.source, forKey: .adultLikelySource)
            try c.encode(adultLikely.confidence, forKey: .adultLikelyConfidence)
        }
        try c.encodeTristate(sceneSafe.value, forKey: .sceneSafe)
        if sceneSafe.sourceConfidenceDeclared {
            try c.encode(sceneSafe.source, forKey: .sceneSafeSource)
            try c.encode(sceneSafe.confidence, forKey: .sceneSafeConfidence)
        }
        // `entry_source`/`wake_phrase` are not part of the JS default scope shape
        // (createInitialSessionState never sets them) — the reducer only adds
        // them dynamically when event metadata carries them. Unlike the
        // source/confidence fields above, they must be OMITTED, not `null`,
        // when unset.
        try c.encodeIfPresent(entrySource, forKey: .entrySource)
        try c.encodeIfPresent(wakePhrase, forKey: .wakePhrase)
    }
}

// MARK: - ConfirmedFacts

extension SessionState.ConfirmedFacts: Codable {
    enum CodingKeys: String, CodingKey {
        case responsive
        case responsiveSource = "responsive_source"
        case responsiveConfidence = "responsive_confidence"
        case normalBreathing = "normal_breathing"
        case normalBreathingSource = "normal_breathing_source"
        case normalBreathingConfidence = "normal_breathing_confidence"
        case agonalBreathing = "agonal_breathing"
        case agonalBreathingSource = "agonal_breathing_source"
        case agonalBreathingConfidence = "agonal_breathing_confidence"
        case breathingSource = "breathing_source"
        case breathingConfidence = "breathing_confidence"
        case suspectedCardiacArrest = "suspected_cardiac_arrest"
        case recheckRequired = "recheck_required"
        case conflicts
        case evidence
        case signsOfLife = "signs_of_life"
        case signsOfLifeSource = "signs_of_life_source"
        case signsOfLifeAt = "signs_of_life_at"
        case chestMovement = "chest_movement"
        case chestMovementSource = "chest_movement_source"
        case chestMovementConfidence = "chest_movement_confidence"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        responsive = FactSlot(
            value: try c.decodeTristate(Bool.self, forKey: .responsive),
            source: try c.decodeIfPresent(String.self, forKey: .responsiveSource),
            confidence: try c.decodeIfPresent(Double.self, forKey: .responsiveConfidence)
        )
        normalBreathing = FactSlot(
            value: try c.decodeTristate(Bool.self, forKey: .normalBreathing),
            source: try c.decodeIfPresent(String.self, forKey: .normalBreathingSource),
            confidence: try c.decodeIfPresent(Double.self, forKey: .normalBreathingConfidence),
            sourceConfidenceDeclared: c.contains(.normalBreathingSource) || c.contains(.normalBreathingConfidence)
        )
        agonalBreathing = FactSlot(
            value: try c.decodeTristate(Bool.self, forKey: .agonalBreathing),
            source: try c.decodeIfPresent(String.self, forKey: .agonalBreathingSource),
            confidence: try c.decodeIfPresent(Double.self, forKey: .agonalBreathingConfidence),
            sourceConfidenceDeclared: c.contains(.agonalBreathingSource) || c.contains(.agonalBreathingConfidence)
        )
        breathingSource = try c.decodeIfPresent(String.self, forKey: .breathingSource)
        breathingConfidence = try c.decodeIfPresent(Double.self, forKey: .breathingConfidence)
        suspectedCardiacArrest = try c.decodeIfPresent(Bool.self, forKey: .suspectedCardiacArrest) ?? false
        recheckRequired = try c.decodeIfPresent(Bool.self, forKey: .recheckRequired)
        conflicts = try c.decodeIfPresent([JSONValue].self, forKey: .conflicts) ?? []
        evidence = try c.decodeIfPresent([JSONValue].self, forKey: .evidence) ?? []
        signsOfLife = try c.decodeIfPresent(Bool.self, forKey: .signsOfLife)
        signsOfLifeSource = try c.decodeIfPresent(String.self, forKey: .signsOfLifeSource)
        signsOfLifeAt = try c.decodeIfPresent(String.self, forKey: .signsOfLifeAt)
        chestMovement = try c.decodeTristate(String.self, forKey: .chestMovement)
        chestMovementSource = try c.decodeIfPresent(String.self, forKey: .chestMovementSource)
        chestMovementConfidence = try c.decodeIfPresent(Double.self, forKey: .chestMovementConfidence)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeTristate(responsive.value, forKey: .responsive)
        try c.encode(responsive.source, forKey: .responsiveSource)
        try c.encode(responsive.confidence, forKey: .responsiveConfidence)
        try c.encodeTristate(normalBreathing.value, forKey: .normalBreathing)
        // Unlike responsive_source/_confidence above, `types.js`'s
        // createInitialSessionState never declares normal_breathing_source/
        // agonal_breathing_source (or their _confidence siblings) at all — they
        // only appear once SessionReducer.updateBreathingFact fires for the
        // first time. `sourceConfidenceDeclared` tracks that so a fixture seeded
        // from that factory round-trips without the keys, while one seeded from
        // sessionReducer.js's own factory (which declares them as null upfront)
        // keeps them.
        if normalBreathing.sourceConfidenceDeclared {
            try c.encode(normalBreathing.source, forKey: .normalBreathingSource)
            try c.encode(normalBreathing.confidence, forKey: .normalBreathingConfidence)
        }
        try c.encodeTristate(agonalBreathing.value, forKey: .agonalBreathing)
        if agonalBreathing.sourceConfidenceDeclared {
            try c.encode(agonalBreathing.source, forKey: .agonalBreathingSource)
            try c.encode(agonalBreathing.confidence, forKey: .agonalBreathingConfidence)
        }
        try c.encode(breathingSource, forKey: .breathingSource)
        try c.encode(breathingConfidence, forKey: .breathingConfidence)
        try c.encode(suspectedCardiacArrest, forKey: .suspectedCardiacArrest)
        try c.encodeIfPresent(recheckRequired, forKey: .recheckRequired)
        try c.encode(conflicts, forKey: .conflicts)
        try c.encode(evidence, forKey: .evidence)
        // signs_of_life / chest_movement are absent in the base state; only written
        // when the reducer explicitly sets them (ROSC / vision paths).
        try c.encodeIfPresent(signsOfLife, forKey: .signsOfLife)
        try c.encodeIfPresent(signsOfLifeSource, forKey: .signsOfLifeSource)
        try c.encodeIfPresent(signsOfLifeAt, forKey: .signsOfLifeAt)
        try c.encodeTristate(chestMovement, forKey: .chestMovement)
        try c.encodeIfPresent(chestMovementSource, forKey: .chestMovementSource)
        try c.encodeIfPresent(chestMovementConfidence, forKey: .chestMovementConfidence)
    }
}

// MARK: - ToolState

extension SessionState.ToolState: Codable {
    enum CodingKeys: String, CodingKey {
        case emergencyCallStatus = "emergency_call_status"
        case gpsAttached = "gps_attached", gpsAvailable = "gps_available"
        case recordingStatus = "recording_status", handoverGenerated = "handover_generated"
        case network
        case aedStatus = "aed_status", aedSource = "aed_source"
        case aedAvailableAt = "aed_available_at", aedAlias = "aed_alias", aedSoftAlias = "aed_soft_alias"
        case emsStatus = "ems_status", emsArrivedAt = "ems_arrived_at"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emergencyCallStatus = try c.decodeIfPresent(String.self, forKey: .emergencyCallStatus)
        gpsAttached = try c.decodeIfPresent(Bool.self, forKey: .gpsAttached) ?? false
        gpsAvailable = try c.decodeIfPresent(Bool.self, forKey: .gpsAvailable)
        recordingStatus = try c.decodeIfPresent(String.self, forKey: .recordingStatus)
        handoverGenerated = try c.decodeIfPresent(Bool.self, forKey: .handoverGenerated) ?? false
        network = try c.decodeIfPresent(String.self, forKey: .network)
        aedStatus = try c.decodeIfPresent(String.self, forKey: .aedStatus)
        aedSource = try c.decodeIfPresent(String.self, forKey: .aedSource)
        aedAvailableAt = try c.decodeIfPresent(String.self, forKey: .aedAvailableAt)
        aedAlias = try c.decodeIfPresent(JSONValue.self, forKey: .aedAlias)
        aedSoftAlias = try c.decodeIfPresent(Bool.self, forKey: .aedSoftAlias)
        emsStatus = try c.decodeIfPresent(String.self, forKey: .emsStatus)
        emsArrivedAt = try c.decodeIfPresent(String.self, forKey: .emsArrivedAt)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(emergencyCallStatus, forKey: .emergencyCallStatus)
        try c.encode(gpsAttached, forKey: .gpsAttached)
        try c.encode(gpsAvailable, forKey: .gpsAvailable)
        try c.encode(recordingStatus, forKey: .recordingStatus)
        try c.encode(handoverGenerated, forKey: .handoverGenerated)
        try c.encode(network, forKey: .network)
        // aed/ems fields are absent in the base state; only written when the
        // reducer has explicitly set them (AED availability / EMS arrival paths).
        try c.encodeIfPresent(aedStatus, forKey: .aedStatus)
        try c.encodeIfPresent(aedSource, forKey: .aedSource)
        try c.encodeIfPresent(aedAvailableAt, forKey: .aedAvailableAt)
        try c.encodeIfPresent(aedAlias, forKey: .aedAlias)
        try c.encodeIfPresent(aedSoftAlias, forKey: .aedSoftAlias)
        try c.encodeIfPresent(emsStatus, forKey: .emsStatus)
        try c.encodeIfPresent(emsArrivedAt, forKey: .emsArrivedAt)
    }
}

// MARK: - CprState

extension SessionState.CprState: Codable {
    enum CodingKeys: String, CodingKey {
        case started
        case startedAt = "started_at"
        case totalCompressions = "total_compressions"
        case currentRate = "current_rate"
        case averageRate = "average_rate"
        case qualityScore = "quality_score"
        case lastInterruptionSeconds = "last_interruption_seconds"
        case lastCorrection = "last_correction"
        case handPosition = "hand_position"
        case armStraight = "arm_straight"
        case qualitySource = "quality_source"
        case qualityConfidence = "quality_confidence"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        started = try c.decodeIfPresent(Bool.self, forKey: .started) ?? false
        startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt)
        totalCompressions = try c.decodeIfPresent(Double.self, forKey: .totalCompressions) ?? 0
        currentRate = try c.decodeIfPresent(Double.self, forKey: .currentRate)
        averageRate = try c.decodeIfPresent(Double.self, forKey: .averageRate)
        qualityScore = try c.decodeIfPresent(Double.self, forKey: .qualityScore)
        lastInterruptionSeconds = try c.decodeIfPresent(Double.self, forKey: .lastInterruptionSeconds) ?? 0
        lastCorrection = try c.decodeIfPresent(String.self, forKey: .lastCorrection)
        handPosition = try c.decodeTristate(JSONValue.self, forKey: .handPosition)
        armStraight = try c.decodeTristate(JSONValue.self, forKey: .armStraight)
        qualitySource = try c.decodeIfPresent(String.self, forKey: .qualitySource)
        qualityConfidence = try c.decodeIfPresent(Double.self, forKey: .qualityConfidence)
        qualityProvenanceDeclared = c.contains(.qualitySource) || c.contains(.qualityConfidence)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(started, forKey: .started)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(totalCompressions, forKey: .totalCompressions)
        try c.encode(currentRate, forKey: .currentRate)
        try c.encode(averageRate, forKey: .averageRate)
        try c.encode(qualityScore, forKey: .qualityScore)
        try c.encode(lastInterruptionSeconds, forKey: .lastInterruptionSeconds)
        try c.encode(lastCorrection, forKey: .lastCorrection)
        try c.encodeTristate(handPosition, forKey: .handPosition)
        try c.encodeTristate(armStraight, forKey: .armStraight)
        // Unlike started_at/current_rate/etc. above, `domain/types.js`'s
        // `createInitialSessionState` never declares quality_source/
        // quality_confidence at all — they only appear once an actionable CPR
        // quality event has fired (SessionReducer.reduceCprQuality) or the state
        // came from `sessionReducer.js`'s own factory, which declares them as
        // null upfront. `qualityProvenanceDeclared` (set on decode/write) tracks
        // which shape this state has, so both round-trip correctly.
        if qualityProvenanceDeclared {
            try c.encode(qualitySource, forKey: .qualitySource)
            try c.encode(qualityConfidence, forKey: .qualityConfidence)
        }
    }
}

// MARK: - RescuerState

extension SessionState.RescuerState: Codable {
    enum CodingKeys: String, CodingKey {
        case emotion, confidence
        case fatigueLevel = "fatigue_level"
        case hesitationSeconds = "hesitation_seconds"
        case source
        case aedStatus = "aed_status"
        case aedAvailable = "aed_available"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emotion = try c.decodeTristate(JSONValue.self, forKey: .emotion)
        fatigueLevel = try c.decodeTristate(JSONValue.self, forKey: .fatigueLevel)
        hesitationSeconds = try c.decodeTristate(JSONValue.self, forKey: .hesitationSeconds)
        confidence = try c.decodeTristate(JSONValue.self, forKey: .confidence)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        sourceDeclared = c.contains(.source)
        aedStatus = try c.decodeTristate(JSONValue.self, forKey: .aedStatus)
        aedAvailable = try c.decodeTristate(JSONValue.self, forKey: .aedAvailable)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeTristate(emotion, forKey: .emotion)
        try c.encodeTristate(fatigueLevel, forKey: .fatigueLevel)
        try c.encodeTristate(hesitationSeconds, forKey: .hesitationSeconds)
        try c.encodeTristate(confidence, forKey: .confidence)
        // `sourceDeclared` (see its doc comment) distinguishes a `rescuer_state`
        // seeded from `sessionReducer.js`'s own factory (declares `source: null`
        // upfront) from one that came in as `{}`/absent and was never assigned.
        if sourceDeclared {
            try c.encode(source, forKey: .source)
        }
        try c.encodeTristate(aedStatus, forKey: .aedStatus)
        try c.encodeTristate(aedAvailable, forKey: .aedAvailable)
    }
}

// MARK: - DialogueState

extension SessionState.DialogueState: Codable {
    enum CodingKeys: String, CodingKey {
        case pendingQuestion = "pending_question"
        case lastTtsIntent = "last_tts_intent"
        case lastTtsAt = "last_tts_at"
        case repeatCount = "repeat_count"
        case spokenIntents = "spoken_intents"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pendingQuestion = try c.decodeIfPresent(String.self, forKey: .pendingQuestion)
        lastTtsIntent = try c.decodeIfPresent(Intent.self, forKey: .lastTtsIntent)
        lastTtsAt = try c.decodeIfPresent(String.self, forKey: .lastTtsAt)
        repeatCount = try c.decodeIfPresent(Int.self, forKey: .repeatCount) ?? 0
        spokenIntents = try c.decodeIfPresent([Intent].self, forKey: .spokenIntents) ?? []
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pendingQuestion, forKey: .pendingQuestion)
        try c.encode(lastTtsIntent, forKey: .lastTtsIntent)
        try c.encode(lastTtsAt, forKey: .lastTtsAt)
        try c.encode(repeatCount, forKey: .repeatCount)
        try c.encode(spokenIntents, forKey: .spokenIntents)
    }
}

// MARK: - ActionControl

extension SessionState.ActionControl: Codable {
    enum CodingKeys: String, CodingKey {
        case activePriority = "active_priority"
        case cooldowns
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activePriority = try c.decodeIfPresent(Priority.self, forKey: .activePriority) ?? .normal
        cooldowns = try c.decodeIfPresent([String: JSONValue].self, forKey: .cooldowns) ?? [:]
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(activePriority, forKey: .activePriority)
        try c.encode(cooldowns, forKey: .cooldowns)
    }
}

// MARK: - DemoState

extension SessionState.DemoState: Codable {
    // extra keys beyond the three known ones are preserved in `extra`
    struct KnownKeys: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
        static let scriptID = KnownKeys(stringValue: "script_id")!
        static let elapsedMs = KnownKeys(stringValue: "elapsed_ms")!
        static let currentStep = KnownKeys(stringValue: "current_step")!
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: KnownKeys.self)
        scriptID = try c.decodeIfPresent(JSONValue.self, forKey: .scriptID)
        elapsedMs = try c.decodeIfPresent(JSONValue.self, forKey: .elapsedMs) ?? .int(0)
        currentStep = try c.decodeIfPresent(JSONValue.self, forKey: .currentStep)
        var ext: [String: JSONValue] = [:]
        for key in c.allKeys where key.stringValue != "script_id"
            && key.stringValue != "elapsed_ms" && key.stringValue != "current_step" {
            ext[key.stringValue] = try c.decode(JSONValue.self, forKey: key)
        }
        extra = ext
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: KnownKeys.self)
        try c.encode(scriptID, forKey: .scriptID)
        try c.encode(elapsedMs ?? .int(0), forKey: .elapsedMs)
        try c.encode(currentStep, forKey: .currentStep)
        for (key, value) in extra {
            if let k = KnownKeys(stringValue: key) {
                try c.encode(value, forKey: k)
            }
        }
    }
}
