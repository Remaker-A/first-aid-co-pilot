import Foundation
import FirstAidDomain

/// Folds a `PerceptionEvent` into `SessionState`.
///
/// Ported from `sessionReducer` in `src/engine/sessionReducer.js:103`. This is the only
/// writer of `SessionState`: the platform layer never mutates it and never sets
/// `currentStage` (docs/Android_Development_Prep.md §11).
///
/// Two things about this file are load-bearing and easy to break:
///
/// **Sub-reducer order.** The eight sub-reducers run in the order the JS calls them and
/// they observe each other's writes within a single event. `agonal_breathing` writes
/// `normal_breathing` as a side effect, and `reduceMetadata` runs *before*
/// `reducePatientState`, so metadata's `scene_safe` (confidence 0.9) becomes the
/// incumbent that the patient payload then has to argue against. Reordering silently
/// changes which observation wins a conflict.
///
/// **Three-state fields.** See `Tristate`. A field that is absent, explicitly null, and
/// resolved take three different branches; collapsing the first two lets a fuzzy turn
/// erase a confirmed `normal_breathing: false` and CPR never starts.
public enum SessionReducer {
    static let unknownSource = FactArbitration.unknownSource
    static let strongConfidenceFloor = FactArbitration.strongConfidenceFloor

    /// Reduces one event.
    ///
    /// `clock` supplies the "received at" instant that TTL expiry compares against. The
    /// JS reads `new Date()` inline; injecting it is what makes a replay reproducible,
    /// since otherwise every fixture would expire relative to the wall clock.
    public static func reduce(
        _ state: SessionState?,
        _ event: PerceptionEvent,
        clock: Clock
    ) -> SessionState {
        let receivedAt = clock.nowISO8601()
        // `event.timestamp` is non-optional in Swift, but the JS falls back to
        // `receivedAt` for a missing one -- an empty string is the closest analogue and
        // must not be treated as a real instant.
        let timestamp = event.timestamp.isEmpty ? receivedAt : event.timestamp

        var base = state ?? .initial(
            sessionID: event.sessionID,
            mode: event.mode.rawValue,
            timestamp: timestamp
        )

        if isExpiredEvent(event, now: receivedAt) {
            // Note what this does *not* do: no `updated_at` bump, no timeline row, no
            // fact writes. A stale frame must not resurrect a fact the rescuer has
            // since corrected.
            base.lastEvent = eventSummary(event, timestamp: timestamp, status: "expired")
            return base
        }

        var next = base
        next.sessionID = next.sessionID ?? event.sessionID
        next.mode = event.mode.rawValue
        next.updatedAt = timestamp

        reduceUserIntent(&next, event, timestamp)
        reduceMetadata(&next, event, timestamp)
        reducePatientState(&next, event, timestamp)
        reduceDeviceState(&next, event)
        reduceToolResult(&next, event)
        reduceCprQuality(&next, event, timestamp)
        reduceRescuerState(&next, event)
        reduceDemoState(&next, event)

        next.lastEvent = eventSummary(event, timestamp: timestamp, status: "accepted")
        appendTimeline(&next, event, timestamp)

        return next
    }
}

// MARK: - Event-level helpers

extension SessionReducer {

    /// Drops observations older than their freshness budget.
    ///
    /// Strictly greater than, matching the JS: an event exactly at its TTL is still
    /// accepted. A `ttl_ms` of zero or negative therefore expires everything with any
    /// elapsed time at all, which is the JS behaviour too.
    /// The JS `isFiniteNumber(event.ttl_ms)` guard has no analogue: `ttlMs` is a
    /// non-optional `Int`, so it is always finite. An unparseable timestamp on either
    /// side means "do not expire", matching the `Number.isFinite` bail-out.
    static func isExpiredEvent(_ event: PerceptionEvent, now: String) -> Bool {
        guard !event.timestamp.isEmpty else { return false }
        guard let createdAt = parseTimestampMs(event.timestamp),
              let nowMs = parseTimestampMs(now) else { return false }
        return nowMs - createdAt > Int64(event.ttlMs)
    }

    /// A summary of the triggering event, kept on the state for the next turn to read.
    static func eventSummary(
        _ event: PerceptionEvent, timestamp: String, status: String
    ) -> JSONValue {
        .object([
            "event_id": .string(event.eventID),
            "event_type": .string(event.eventType.rawValue),
            "source": .string(event.source.rawValue),
            "stage_hint": event.stageHint.map { .string($0.rawValue) } ?? .null,
            "sequence_id": event.sequenceID.map(JSONValue.int) ?? .null,
            "timestamp": .string(timestamp),
            "status": .string(status),
        ])
    }

    /// The handover narrative reads this, so `detail` falls back through intent then
    /// source before landing on `"unknown"` -- a row with no detail would read as a gap
    /// in the record rather than an event we simply know little about.
    static func appendTimeline(
        _ next: inout SessionState, _ event: PerceptionEvent, _ timestamp: String
    ) {
        let detail = event.userInput?.intent?.rawValue ?? event.source.rawValue
        next.handoverTimeline.append(.object([
            "time": .string(timestamp),
            "type": .string(event.eventType.rawValue),
            "detail": .string(detail.isEmpty ? unknownSource : detail),
            "event_id": .string(event.eventID),
        ]))
    }

    static func eventSource(_ event: PerceptionEvent) -> String {
        let raw = event.source.rawValue
        return raw.isEmpty ? unknownSource : raw
    }

    /// `user_input.source` overrides the event source when present. Swift's `UserInput`
    /// has no such field, so this is the event source -- see the port note in
    /// `userConfidence`.
    static func userSource(_ event: PerceptionEvent) -> String {
        eventSource(event)
    }

    /// Gemma's NLU reports no per-turn confidence, so an unscored `gemma_nlu` turn is
    /// credited with the strong floor (0.75) rather than 0. That is deliberate in the
    /// JS: without it the model could never hold a fact against a sensor, since
    /// `normalizeConfidence(nil)` is 0.
    ///
    /// **Live as of `EventSource.gemmaNlu`.** This branch was previously dead code —
    /// the `userSource == "gemma_nlu"` comparison could never be true because
    /// `EventSource` had no such case. Adding the case activates it.
    ///
    /// **Counterintuitive split:** the caller must pass `confidence: nil` on a
    /// `gemma_nlu` write-back event to reach this floor. Passing an explicit `0.7`
    /// (the NLU label confidence) hits `numberOrNil` first and records `0.7`, which
    /// is *below* the strong floor and will not hold against a conflicting sensor.
    static func userConfidence(_ event: PerceptionEvent) -> Double? {
        if let confidence = numberOrNil(event.userInput?.confidence) { return confidence }
        return userSource(event) == "gemma_nlu" ? strongConfidenceFloor : nil
    }
}

// MARK: - Numeric helpers

extension SessionReducer {

    /// JS `isFiniteNumber`: rejects NaN and infinities. Booleans and numeric strings are
    /// not numbers in the JS either, which `JSONValue`'s accessors already enforce.
    static func isFiniteNumber(_ value: Double?) -> Bool {
        guard let value else { return false }
        return value.isFinite
    }

    static func numberOrNil(_ value: Double?) -> Double? {
        isFiniteNumber(value) ? value : nil
    }

    /// `numberOrNull` over a JSON value. A `.bool` is excluded because JS
    /// `typeof true === "boolean"`, so `firstNumber(true, 7)` skips to 7.
    static func numberOrNil(_ value: JSONValue?) -> Double? {
        guard let value else { return nil }
        switch value {
        case .int(let int): return Double(int)
        case .double(let double): return double.isFinite ? double : nil
        default: return nil
        }
    }

    /// First finite number among the candidates, mirroring JS `firstNumber(...)`.
    /// Zero counts: it is a number, so it wins over a later non-null alias.
    static func firstNumber(_ values: JSONValue?...) -> Double? {
        for value in values {
            if let number = numberOrNil(value) { return number }
        }
        return nil
    }

    /// Epoch milliseconds from an ISO-8601 string, matching `Date.parse`.
    ///
    /// A date-time without a zone designator is treated as UTC. That differs from
    /// `Date.parse`, which reads such a string as *local* time -- but every timestamp
    /// in this system is produced by `toISOString()`/`ISO8601Millis` and carries `Z`,
    /// so the divergent case does not occur, and assuming UTC keeps the port
    /// deterministic instead of machine-dependent.
    static func parseTimestampMs(_ text: String) -> Int64? {
        for formatter in isoFormatters {
            if let date = formatter.date(from: text) {
                return Int64((date.timeIntervalSince1970 * 1000).rounded())
            }
        }
        return nil
    }

    private static let isoFormatters: [ISO8601DateFormatter] = {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let withoutFraction = ISO8601DateFormatter()
        withoutFraction.formatOptions = [.withInternetDateTime]
        return [withFraction, withoutFraction]
    }()
}

// MARK: - User intent

extension SessionReducer {

    /// Maps a recognised intent onto facts. Runs first, so a spoken correction becomes
    /// the incumbent that this turn's sensor readings have to outrank.
    ///
    /// Switched on `rawValue` rather than static `Intent` members because `Intent` is an
    /// open vocabulary (see Intent.swift) and the JS switches on strings. Several arms
    /// carry two spellings: `intentResolver.js` normalises aliases on the wire, but the
    /// reducer accepts both so a router that skipped normalisation still works.
    static func reduceUserIntent(
        _ next: inout SessionState, _ event: PerceptionEvent, _ timestamp: String
    ) {
        guard let intent = event.userInput?.intent else { return }

        let source = userSource(event)
        let confidence = userConfidence(event)
        let eventID = event.eventID

        func confirmed(_ keyPath: WritableKeyPath<SessionState, FactSlot<Bool>>,
                       _ field: String, _ value: Bool) {
            next.applyFact(
                keyPath, fieldName: field, incoming: .known(value), source: source,
                confidence: confidence, timestamp: timestamp, eventID: eventID
            )
        }

        /// Scope facts pass `recordEvidence: false`: `updateScopeFact` has no
        /// `appendEvidence` call, so the evidence log covers clinical facts only. The
        /// field name is prefixed for conflict rows, matching `scope.${field}` in the JS.
        func scope(_ keyPath: WritableKeyPath<SessionState, FactSlot<Bool>>,
                   _ field: String, _ value: Bool) {
            next.applyFact(
                keyPath, fieldName: "scope.\(field)", incoming: .known(value),
                source: source, confidence: confidence, timestamp: timestamp,
                eventID: eventID, recordEvidence: false
            )
        }

        func breathing(_ keyPath: WritableKeyPath<SessionState, FactSlot<Bool>>,
                       _ field: String, _ value: Bool) {
            updateBreathingFact(
                &next, keyPath, fieldName: field, incoming: .known(value),
                source: source, confidence: confidence,
                timestamp: timestamp, eventID: eventID
            )
        }

        switch intent.rawValue {
        case "patient_unresponsive", "unresponsive":
            confirmed(\.confirmedFacts.responsive, "responsive", false)

        case "patient_responsive", "responsive":
            confirmed(\.confirmedFacts.responsive, "responsive", true)

        case "normal_breathing", "normal_breathing_present":
            breathing(\.confirmedFacts.normalBreathing, "normal_breathing", true)

        case "no_normal_breathing", "breathing_absent":
            breathing(\.confirmedFacts.normalBreathing, "normal_breathing", false)

        case "agonal_breathing":
            // Gasping is not breathing. Writing `normal_breathing: false` here is the
            // side effect that lets a later sub-reducer in this same event observe a
            // settled fact -- hence the fixed sub-reducer order. Order within the pair
            // matters too: `agonal_breathing` is journalled first.
            breathing(\.confirmedFacts.agonalBreathing, "agonal_breathing", true)
            breathing(\.confirmedFacts.normalBreathing, "normal_breathing", false)

        case "signs_of_life", "patient_recovered":
            // ROSC marker only. Deliberately does *not* flip `responsive` or
            // `normal_breathing`, even though both are implied: those are arbitrated
            // facts, and overwriting a confirmed value from a different source raises a
            // conflict, which sets `recheck_required` and freezes the stage -- blocking
            // the S7 -> MONITOR_BREATHING transition this very intent exists to trigger.
            // The state machine reads `signs_of_life` directly (`isSignsOfLifeEvent`),
            // and `decideCprStart` ignores it, so the marker is side-effect free for the
            // CPR funnel. (JS lines 205-215.)
            next.confirmedFacts.signsOfLife = true
            next.confirmedFacts.signsOfLifeSource = source
            next.confirmedFacts.signsOfLifeAt = timestamp

        case "aed_available":
            next.toolState.aedStatus = "available"
            next.toolState.aedSource = source
            next.toolState.aedAvailableAt = timestamp
            // JS-truthy, not merely non-null: an empty-string alias is skipped.
            if let alias = event.metadata["aed_alias"], isTruthy(alias) {
                next.toolState.aedAlias = alias
            }
            // Strict `=== true`, so a truthy non-boolean does not set the flag.
            if event.metadata["aed_soft_alias"] == .bool(true) {
                next.toolState.aedSoftAlias = true
            }

        case "paramedics_arrived", "emergency_team_arrived":
            next.toolState.emsStatus = "arrived"
            next.toolState.emsArrivedAt = timestamp

        case "scene_safe":
            scope(\.scope.sceneSafe, "scene_safe", true)
        case "scene_unsafe":
            scope(\.scope.sceneSafe, "scene_safe", false)
        case "adult_likely":
            scope(\.scope.adultLikely, "adult_likely", true)
        case "not_adult":
            scope(\.scope.adultLikely, "adult_likely", false)

        default:
            // Every other intent is routing-only: consumed by the state machine or the
            // dialogue layer, with no fact to record here.
            break
        }
    }

    /// JS truthiness, for the handful of places the reducer uses a bare `if (value)`
    /// rather than an explicit comparison.
    static func isTruthy(_ value: JSONValue) -> Bool {
        switch value {
        case .null: return false
        case .bool(let bool): return bool
        case .int(let int): return int != 0
        case .double(let double): return double != 0 && !double.isNaN
        case .string(let string): return !string.isEmpty
        case .array, .object: return true
        }
    }
}

// MARK: - Breathing facts

extension SessionReducer {

    /// Breathing-specific write, ported from `updateBreathingFact` (JS:628).
    ///
    /// Differs from `applyFact` in one respect that survives the port: on an accepted
    /// write it *also* stamps the shared `breathing_source`/`breathing_confidence` pair,
    /// which spans both breathing fields and records who last moved either one.
    ///
    /// The JS `!isKnown(value)` branch at :629 -- which writes unguarded and sets that
    /// pair first-write-wins -- is `value === undefined`, since `isKnown` is
    /// `value !== undefined`. It is **unreachable from any event**: JSON cannot encode
    /// `undefined`, and every call site is guarded by `hasOwn`, so an absent key never
    /// gets here in the first place. `.absent` maps to that branch for faithfulness, but
    /// nothing can reach it. `.unknown` (explicit null) takes the *guarded* path below.
    /// Confirmed by probing the reference: an explicit null overwrites
    /// `breathing_source` rather than preserving it.
    static func updateBreathingFact(
        _ next: inout SessionState,
        _ keyPath: WritableKeyPath<SessionState, FactSlot<Bool>>,
        fieldName: String,
        incoming: Tristate<Bool>,
        source: String?,
        confidence: Double?,
        timestamp: String,
        eventID: String?
    ) {
        if case .absent = incoming { return }

        // An unresolved reading must not erase a confirmed breathing fact: that is what
        // would let a fuzzy turn undo `normal_breathing: false` and stop CPR starting.
        if case .unknown = incoming, next[keyPath: keyPath].isKnown { return }

        // Ask arbitration the same question `applyFact` is about to ask, because the
        // shared pair is stamped on `!shouldKeepExisting` -- which is not the same as
        // "the slot changed". Re-confirming a fact with identical value and source
        // leaves the slot untouched yet still moves `breathing_source`, so diffing the
        // slot before and after would miss it. `arbitrate` is pure, so asking twice is
        // free of side effects.
        let slot = next[keyPath: keyPath]
        let outcome = FactArbitration.arbitrate(
            field: fieldName,
            currentValue: slot.resolved,
            incomingValue: incoming.value,
            currentSource: slot.source,
            incomingSource: source,
            currentConfidence: slot.confidence,
            incomingConfidence: confidence,
            timestamp: timestamp,
            eventID: eventID
        )

        next.applyFact(
            keyPath, fieldName: fieldName, incoming: incoming, source: source,
            confidence: confidence, timestamp: timestamp, eventID: eventID
        )

        if !outcome.shouldKeepExisting {
            next.confirmedFacts.breathingSource = source
            next.confirmedFacts.breathingConfidence = confidence
        }
    }
}

// MARK: - Patient state

extension SessionReducer {

    /// Per-field provenance: a `${field}_source` override, then a payload-wide `source`,
    /// then the event source. `PatientState` models neither override, so this is the
    /// event source -- see the port gaps noted in the task report.
    static func patientSource(_ event: PerceptionEvent) -> String {
        eventSource(event)
    }

    /// Same `gemma_nlu` floor as `userConfidence`, for the same reason. Live as
    /// of `EventSource.gemmaNlu`; see `userConfidence` for the nil-vs-0.7 split.
    static func patientConfidence(_ patient: PatientState, source: String?) -> Double? {
        if let confidence = numberOrNil(patient.confidence) { return confidence }
        return source == "gemma_nlu" ? strongConfidenceFloor : nil
    }

    static func reducePatientState(
        _ next: inout SessionState, _ event: PerceptionEvent, _ timestamp: String
    ) {
        guard let patient = event.patientState else { return }

        let source = patientSource(event)
        let confidence = patientConfidence(patient, source: source)
        let eventID = event.eventID

        // Field order follows the JS. It is observable: each write can raise a conflict
        // and journal an evidence row, so a different order permutes both arrays.
        next.applyFact(
            \.scope.adultLikely, fieldName: "scope.adult_likely",
            incoming: patient.adultLikely, source: source, confidence: confidence,
            timestamp: timestamp, eventID: eventID, recordEvidence: false
        )

        next.applyFact(
            \.confirmedFacts.responsive, fieldName: "responsive",
            incoming: patient.responsive, source: source, confidence: confidence,
            timestamp: timestamp, eventID: eventID
        )

        updateBreathingFact(
            &next, \.confirmedFacts.normalBreathing, fieldName: "normal_breathing",
            incoming: patient.normalBreathing, source: source, confidence: confidence,
            timestamp: timestamp, eventID: eventID
        )

        updateBreathingFact(
            &next, \.confirmedFacts.agonalBreathing, fieldName: "agonal_breathing",
            incoming: patient.agonalBreathing, source: source, confidence: confidence,
            timestamp: timestamp, eventID: eventID
        )

        // No arbitration, no evidence row, and an explicit null lands verbatim: unlike
        // the booleans above, `chest_movement` is advisory and never gates a transition.
        if case .absent = patient.chestMovement {} else {
            next.confirmedFacts.chestMovement = patient.chestMovement
            next.confirmedFacts.chestMovementSource = source
            next.confirmedFacts.chestMovementConfidence = confidence
        }

        // `patient_state.signs_of_life` is deliberately *not* reduced here. The JS
        // ignores it too -- only the `signs_of_life` *intent* sets the ROSC marker, and
        // the state machine reads the event field directly. Verified against the
        // reference: a `patient_state.signs_of_life` event leaves the key absent from
        // `confirmed_facts`.
    }
}

// MARK: - Metadata

extension SessionReducer {

    /// Runs *before* `reducePatientState`, so its scope writes -- credited a flat 0.9,
    /// above the strong floor -- become the incumbent the patient payload must outrank.
    static func reduceMetadata(
        _ next: inout SessionState, _ event: PerceptionEvent, _ timestamp: String
    ) {
        let metadata = event.metadata
        guard !metadata.isEmpty else { return }

        let source = eventSource(event)

        // The hard-coded 0.9 is not a measurement: metadata comes from the host app
        // (a button press, a config flag), which the JS treats as near-certain.
        func scope(_ keyPath: WritableKeyPath<SessionState, FactSlot<Bool>>, _ key: String) {
            guard let raw = metadata[key] else { return }
            next.applyFact(
                keyPath, fieldName: "scope.\(key)", incoming: tristateBool(raw),
                source: source, confidence: 0.9, timestamp: timestamp,
                eventID: event.eventID, recordEvidence: false
            )
        }

        scope(\.scope.sceneSafe, "scene_safe")
        scope(\.scope.adultLikely, "adult_likely")

        // `aed_status` is checked for JS truthiness, so `aed_status: ""` with no
        // `aed_available` writes nothing at all -- confirmed against the reference.
        if metadata["aed_available"] == .bool(true) || isTruthy(metadata["aed_status"] ?? .null) {
            // `??` on a *present* null still falls through to "available"; only a
            // truthy-or-not-null status is copied. Matching `metadata.aed_status ?? "available"`.
            if let status = metadata["aed_status"], status != .null {
                next.toolState.aedStatus = jsString(status)
            } else {
                next.toolState.aedStatus = "available"
            }
        }

        if metadata["handover_report_generated"] == .bool(true) {
            next.toolState.handoverGenerated = true
        }

        if let entry = metadata["entry_source"], entry != .null {
            next.scope.entrySource = jsString(entry)
        }

        if let wake = metadata["wake_phrase"], wake != .null {
            // `true` stays boolean; anything else is stringified, so `wake_phrase: false`
            // is stored as the *string* `"false"` -- which is truthy downstream. Faithful
            // to the JS, and the reason `wakePhrase` is a `JSONValue`.
            next.scope.wakePhrase = wake == .bool(true) ? .bool(true) : .string(jsString(wake))
            // Falsy check, not nil: an `entry_source: ""` earlier in this same event is
            // overwritten here.
            if !isTruthy(next.scope.entrySource.map(JSONValue.string) ?? .null) {
                next.scope.entrySource = "wake_phrase"
            }
        }

        if metadata["local_video_saved"] == .bool(true) {
            next.toolState.recordingStatus = "saved"
        }

        if let location = normalizeLocation(metadata["location"] ?? metadata["gps_location"]) {
            next.location = location
        }
    }

    /// JS `String(x)` for the values that reach the two stringifying sites. Integral
    /// doubles lose the `.0` (`String(42.0) === "42"`), which Swift's interpolation
    /// would keep.
    static func jsString(_ value: JSONValue) -> String {
        switch value {
        case .null: return "null"
        case .bool(let bool): return bool ? "true" : "false"
        case .int(let int): return String(int)
        case .double(let double): return numberToString(double)
        case .string(let string): return string
        case .array, .object: return "[object Object]"
        }
    }

    /// JS number-to-string for the integral case, which is the only one that reaches a
    /// `String(...)` site here. `String(42.0)` is `"42"`, not `"42.0"`.
    static func numberToString(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        if value == value.rounded(), value.magnitude < 1e21 {
            return String(Int64(value))
        }
        return String(value)
    }

    /// A metadata/device JSON value read as a three-state boolean. A present null is
    /// `.unknown` so it cannot erase a confirmed fact; a non-boolean is passed through
    /// as its JS truthiness, matching the untyped assignment in the reference.
    static func tristateBool(_ value: JSONValue) -> Tristate<Bool> {
        switch value {
        case .null: return .unknown
        case .bool(let bool): return .known(bool)
        default: return .known(isTruthy(value))
        }
    }
}

// MARK: - Device state

extension SessionReducer {

    static func reduceDeviceState(_ next: inout SessionState, _ event: PerceptionEvent) {
        guard let device = event.deviceState?.objectValue else { return }

        // Falsy, not `=== false`: the JS keeps the existing status unless the flag is
        // truthy, so `emergency_call_started: false` never downgrades a live call.
        if let started = device["emergency_call_started"] {
            next.toolState.emergencyCallStatus = isTruthy(started)
                ? "started"
                : (next.toolState.emergencyCallStatus ?? "not_started")
        }

        // Written after the flag above, so an explicit status always wins -- including
        // an explicit null, which blanks the field.
        if let status = device["emergency_call_status"] {
            next.toolState.emergencyCallStatus = status == .null ? nil : jsString(status)
        }

        if let available = device["gps_available"] {
            next.toolState.gpsAvailable = available == .null ? nil : isTruthy(available)
        }

        if let attached = device["gps_attached"] {
            next.toolState.gpsAttached = isTruthy(attached)
        }

        // A fix implies the GPS is attached regardless of what the flag above said.
        if let location = normalizeLocation(device["location"] ?? device["gps_location"]) {
            next.location = location
            next.toolState.gpsAttached = true
        }

        if let recording = device["recording"] {
            next.toolState.recordingStatus = isTruthy(recording) ? "recording" : "not_started"
        }

        if let status = device["recording_status"] {
            next.toolState.recordingStatus = status == .null ? nil : jsString(status)
        }

        if let network = device["network"] {
            next.toolState.network = network == .null ? nil : jsString(network)
        }
    }
}

// MARK: - Tool results

extension SessionReducer {

    /// Tool outcomes are reported by the app, not observed, so there is no arbitration
    /// here -- the last word wins.
    ///
    /// `PerceptionEvent` has no `toolResult` field, so this reads `metadata.tool_result`.
    /// See the port gaps in the task report.
    static func reduceToolResult(_ next: inout SessionState, _ event: PerceptionEvent) {
        guard let result = event.metadata["tool_result"]?.objectValue else { return }

        let toolType = (result["type"] ?? result["tool_type"]).map(jsString)
        let status = result["status"]
        let statusText = status.flatMap { $0 == .null ? nil : jsString($0) }

        switch toolType {
        case "emergency_call":
            // A missing status means the call was placed; only an explicit one overrides.
            next.toolState.emergencyCallStatus = statusText ?? "started"

        case "attach_gps_location":
            // Anything that is not an explicit failure counts as attached.
            next.toolState.gpsAttached = statusText != "failed"
            let location = normalizeLocation(
                result["location"] ?? result["gps_location"] ?? result["payload"]?["location"]
            )
            if let location { next.location = location }

        case "start_local_recording":
            next.toolState.recordingStatus = statusText == "failed" ? "failed" : "recording"

        case "generate_handover_report":
            next.toolState.handoverGenerated = statusText != "failed"

        default:
            break
        }
    }
}

// MARK: - CPR quality

extension SessionReducer {

    /// Ported from `isActionableCprQualityEvent` in `cprEventGuards.js`.
    ///
    /// A vision CPR event is ignored when the camera cannot actually see compressions.
    /// Without this, a recording-only session would accumulate compression counts from a
    /// blind camera and coach against numbers nobody measured.
    static func isActionableCprQualityEvent(_ event: PerceptionEvent) -> Bool {
        guard let quality = event.cprQuality?.objectValue else { return false }

        let isVision = event.source.rawValue == "vision_cpr"
            || event.eventType.rawValue == "cpr_quality_update"
        guard isVision else { return true }

        let metadata = event.metadata
        let recordingOnly = metadata["perception_mode"] == .string("recording_only")
            || metadata["vision_ready"] == .bool(false)
            || quality["vision_ready"] == .bool(false)
            || metadata["camera_mount"] == .string("unusable")
        return !recordingOnly
    }

    static func reduceCprQuality(
        _ next: inout SessionState, _ event: PerceptionEvent, _ timestamp: String
    ) {
        guard let quality = event.cprQuality?.objectValue else { return }
        guard isActionableCprQualityEvent(event) else { return }

        let source = eventSource(event)
        let confidence = numberOrNil(quality["confidence"])

        // Strict `=== true`, so `started: "yes"` sets it *false*. Chain order matters:
        // an explicit `started` wins over `compressions_started`, and only when neither
        // key is present does the event type imply a start.
        if let started = quality["started"] {
            next.cprState.started = started == .bool(true)
        } else if let started = quality["compressions_started"] {
            next.cprState.started = started == .bool(true)
        } else if next.cprState.started != true, event.eventType.rawValue == "cpr_quality_update" {
            next.cprState.started = true
        }

        if next.cprState.started, next.cprState.startedAt == nil {
            next.cprState.startedAt = timestamp
        }

        // Absolute count wins over a delta, so a resync corrects drift rather than
        // compounding it.
        if let total = firstNumber(
            quality["total_compressions"], quality["compression_count"], quality["compressions"]
        ) {
            next.cprState.totalCompressions = total
        } else if let delta = numberOrNil(quality["compressions_delta"]) {
            next.cprState.totalCompressions += delta
        }

        if let rate = firstNumber(
            quality["compression_rate"], quality["rate"], quality["current_rate"]
        ) {
            next.cprState.currentRate = rate
        }

        if let averageRate = firstNumber(quality["average_rate"], quality["avg_rate"]) {
            next.cprState.averageRate = averageRate
        }

        if let score = firstNumber(quality["quality_score"], quality["score"]) {
            next.cprState.qualityScore = score
        }

        if let interruption = firstNumber(
            quality["interruption_seconds"], quality["last_interruption_seconds"]
        ) {
            next.cprState.lastInterruptionSeconds = interruption
        }

        // Explicit null maps to `.unknown` rather than `.known(.null)`, keeping `.absent`
        // meaning "never written" as the rest of this file does. Both serialise to null,
        // so the distinction is internal.
        if let handPosition = quality["hand_position"] {
            next.cprState.handPosition = handPosition == .null ? .unknown : .known(handPosition)
        }

        // `arm_straight` then `arms_straight`: both spellings are accepted and the
        // plural is applied second, so it wins when an event carries both.
        if let armStraight = quality["arm_straight"] {
            next.cprState.armStraight = armStraight == .null ? .unknown : .known(armStraight)
        }
        if let armsStraight = quality["arms_straight"] {
            next.cprState.armStraight = armsStraight == .null ? .unknown : .known(armsStraight)
        }

        // `arm_posture` is applied last and overrides either flag, since it is the
        // classifier's own verdict rather than a raw boolean.
        if quality["arm_posture"] == .string("bent") {
            next.cprState.armStraight = .known(.bool(false))
        } else if quality["arm_posture"] == .string("straight")
            || quality["arm_posture"] == .string("acceptable") {
            next.cprState.armStraight = .known(.bool(true))
        }

        // Unconditional, and outside every guard above: an actionable quality event
        // always restamps provenance, even if it changed no metric. A `nil` confidence
        // therefore clears a previous value.
        next.cprState.qualitySource = source
        next.cprState.qualityConfidence = confidence
        next.cprState.qualityProvenanceDeclared = true
    }
}

// MARK: - Rescuer and demo state

extension SessionReducer {

    /// Spread-merge of defined values: a key present with an explicit null *is* copied
    /// (JS `definedValues` filters only `undefined`), so a null clears the field.
    static func reduceRescuerState(_ next: inout SessionState, _ event: PerceptionEvent) {
        guard let rescuer = event.rescuerState?.objectValue else { return }

        func merge(_ keyPath: WritableKeyPath<SessionState, Tristate<JSONValue>>, _ key: String) {
            guard let value = rescuer[key] else { return }
            next[keyPath: keyPath] = value == .null ? .unknown : .known(value)
        }

        merge(\.rescuerState.emotion, "emotion")
        merge(\.rescuerState.fatigueLevel, "fatigue_level")
        merge(\.rescuerState.hesitationSeconds, "hesitation_seconds")
        merge(\.rescuerState.confidence, "confidence")
        merge(\.rescuerState.aedStatus, "aed_status")
        merge(\.rescuerState.aedAvailable, "aed_available")

        // Always set, because `getEventSource` never returns undefined -- so any rescuer
        // payload at all restamps the source.
        next.rescuerState.source = eventSource(event)
        next.rescuerState.sourceDeclared = true
    }

    /// `PerceptionEvent` has no `demoState` field, so this reads `metadata.demo_state`.
    /// See the port gaps in the task report.
    static func reduceDemoState(_ next: inout SessionState, _ event: PerceptionEvent) {
        guard let demo = event.metadata["demo_state"]?.objectValue else { return }

        for (key, value) in demo {
            // `definedValues` drops only `undefined`, which JSON cannot express, so
            // every present key -- null included -- is merged.
            switch key {
            case "script_id": next.demoState.scriptID = value
            case "elapsed_ms": next.demoState.elapsedMs = value
            case "current_step": next.demoState.currentStep = value
            default: next.demoState.extra[key] = value
            }
        }
    }
}

// MARK: - Location

extension SessionReducer {

    /// Ported from `normalizeLocation` (JS:833). Accepts the several spellings the
    /// platform layers emit and drops keys that are absent, so a partial fix merges
    /// cleanly instead of blanking fields the previous one had filled.
    static func normalizeLocation(_ raw: JSONValue?) -> JSONValue? {
        guard let object = raw?.objectValue else { return nil }

        var result: [String: JSONValue] = [:]
        func copyFirst(_ key: String, _ candidates: String...) {
            for candidate in candidates {
                if let value = object[candidate], value != .null {
                    result[key] = value
                    return
                }
            }
        }
        func copyNumber(_ key: String, _ candidates: String...) {
            if let number = firstNumber(candidates.map { object[$0] }) {
                result[key] = .double(number)
            }
        }

        copyFirst("address_line", "address_line", "address", "formatted_address")
        copyFirst("landmark", "landmark")
        copyFirst("floor", "floor")
        copyFirst("manual_note", "manual_note", "note")
        copyNumber("latitude", "latitude", "lat")
        copyNumber("longitude", "longitude", "lng", "lon")
        copyNumber("accuracy_m", "accuracy_m", "accuracyMeters", "accuracy")
        copyFirst("provider", "provider")
        copyFirst("captured_at", "captured_at", "timestamp")
        copyFirst("low_accuracy", "low_accuracy")

        // An object with no recognised keys is still truthy in the JS, so `next.location`
        // is overwritten with an empty object rather than left alone.
        return .object(result)
    }

    static func firstNumber(_ values: [JSONValue?]) -> Double? {
        for value in values {
            if let number = numberOrNil(value) { return number }
        }
        return nil
    }
}
