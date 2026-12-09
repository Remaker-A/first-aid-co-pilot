import Foundation
import FirstAidDomain

/// Conflict arbitration for clinical facts.
///
/// Ported from `maybeRecordConflict`, `updateScopeFact`, `updateConfirmedFact` and
/// `updateBreathingFact` in `src/engine/sessionReducer.js`.
///
/// This is the most safety-sensitive arithmetic in the reducer. When two
/// observations disagree about whether the patient is breathing, the outcome
/// decides whether CPR starts.
public enum FactArbitration {
    /// At or above this, a disagreement is worth flagging for a re-check rather
    /// than silently overwriting.
    public static let conflictConfidenceFloor = 0.6

    /// A fact held at or above this confidence is not displaced by a *less*
    /// confident contradiction. Below it, the newer observation wins.
    public static let strongConfidenceFloor = 0.75

    public static let unknownSource = "unknown"

    /// Missing confidence is treated as 0, not as "probably fine".
    ///
    /// Consequence worth knowing: an unscored observation can never clear
    /// `conflictConfidenceFloor` on its own, and can never hold ground against a
    /// scored one. That is the conservative direction -- it biases toward asking
    /// the rescuer again.
    public static func normalizeConfidence(_ confidence: Double?) -> Double {
        guard let confidence, confidence.isFinite else { return 0 }
        return confidence
    }

    public struct Outcome: Equatable, Sendable {
        /// True when the existing value survives and the incoming one is dropped.
        public var shouldKeepExisting: Bool
        /// A conflict record to append, or nil when the two agree.
        public var conflict: Conflict?
    }

    public struct Conflict: Equatable, Sendable {
        public var field: String
        public var existingValue: Bool
        public var incomingValue: Bool
        public var existingSource: String
        public var incomingSource: String
        public var existingConfidence: Double?
        public var incomingConfidence: Double?
        public var eventID: String?
        public var timestamp: String
        public var resolved: Bool = false
    }

    /// Decides what happens when `incomingValue` arrives for a fact that already
    /// holds `currentValue`.
    ///
    /// Three gates, in order, each of which exists for a reason:
    ///
    /// 1. **Not actually a conflict.** If either side is unresolved, or they agree,
    ///    the incoming value is written with no fuss.
    /// 2. **Same source.** One sensor revising its own reading is an update, not a
    ///    disagreement -- vision continuously refines its estimate and must not
    ///    conflict with itself every frame.
    /// 3. **Confidence.** A conflict is recorded (forcing a re-check) when *either*
    ///    side clears `conflictConfidenceFloor` -- note `||`, not `&&`: one credible
    ///    voice is enough to warrant asking again. Separately, the existing value is
    ///    retained only when it is strong (>= 0.75) *and* strictly more confident
    ///    than the challenger.
    public static func arbitrate(
        field: String,
        currentValue: Bool?,
        incomingValue: Bool?,
        currentSource: String?,
        incomingSource: String?,
        currentConfidence: Double?,
        incomingConfidence: Double?,
        timestamp: String,
        eventID: String?
    ) -> Outcome {
        guard let currentValue, let incomingValue, currentValue != incomingValue else {
            return Outcome(shouldKeepExisting: false, conflict: nil)
        }

        if currentSource == incomingSource {
            return Outcome(shouldKeepExisting: false, conflict: nil)
        }

        let currentScore = normalizeConfidence(currentConfidence)
        let incomingScore = normalizeConfidence(incomingConfidence)

        var conflict: Conflict?
        if incomingScore >= conflictConfidenceFloor || currentScore >= conflictConfidenceFloor {
            conflict = Conflict(
                field: field,
                existingValue: currentValue,
                incomingValue: incomingValue,
                existingSource: currentSource ?? unknownSource,
                incomingSource: incomingSource ?? unknownSource,
                existingConfidence: currentConfidence,
                incomingConfidence: incomingConfidence,
                eventID: eventID,
                timestamp: timestamp
            )
        }

        // Strictly less confident: an equally confident challenger displaces the
        // incumbent, because the newer observation is the better evidence.
        let keepExisting = currentScore >= strongConfidenceFloor && incomingScore < currentScore
        return Outcome(shouldKeepExisting: keepExisting, conflict: conflict)
    }
}

// MARK: - Fact updates

extension SessionState {

    /// Applies an observation to a `FactSlot`, honouring the three-state input.
    ///
    /// The `.unknown` branch is the one that matters. An observation that mentions a
    /// fact but cannot resolve it must **not** erase a confirmed boolean: otherwise a
    /// single fuzzy turn walks the state machine backwards. `sessionReducer.js:569`
    /// and `:598` guard this explicitly, and it is why the payload type is
    /// `Tristate` rather than `Bool?` -- with an optional, `.absent` and `.unknown`
    /// would collapse and this guard could not be written.
    mutating func applyFact(
        _ keyPath: WritableKeyPath<SessionState, FactSlot<Bool>>,
        fieldName: String,
        incoming: Tristate<Bool>,
        source: String?,
        confidence: Double?,
        timestamp: String,
        eventID: String?,
        recordEvidence: Bool = true
    ) {
        switch incoming {
        case .absent:
            // Event said nothing about this fact.
            return

        case .unknown:
            // Present but unresolved. Never overwrite a settled boolean.
            if self[keyPath: keyPath].isKnown { return }
            self[keyPath: keyPath].value = .unknown
            self[keyPath: keyPath].source = source
            self[keyPath: keyPath].confidence = confidence
            self[keyPath: keyPath].sourceConfidenceDeclared = true

            // An unresolved observation is still journalled. This is not symmetry for
            // its own sake: the Node core reaches `appendEvidence` on the null path too
            // (`sessionReducer.js:625`, and `:637` for breathing), and the demo replay
            // corpus ends with 16 evidence rows of which 8 carry `value: null`. Dropping
            // them halves the array and fails conformance on the first case.
            if recordEvidence {
                appendUnresolvedEvidence(
                    field: fieldName, source: source,
                    confidence: confidence, timestamp: timestamp, eventID: eventID
                )
            }

        case .known(let value):
            let slot = self[keyPath: keyPath]
            let outcome = FactArbitration.arbitrate(
                field: fieldName,
                currentValue: slot.resolved,
                incomingValue: value,
                currentSource: slot.source,
                incomingSource: source,
                currentConfidence: slot.confidence,
                incomingConfidence: confidence,
                timestamp: timestamp,
                eventID: eventID
            )

            if let conflict = outcome.conflict {
                confirmedFacts.recheckRequired = true
                confirmedFacts.conflicts.append(conflict.asJSON)
            }

            if !outcome.shouldKeepExisting {
                self[keyPath: keyPath].value = .known(value)
                self[keyPath: keyPath].source = source
                self[keyPath: keyPath].confidence = confidence
                self[keyPath: keyPath].sourceConfidenceDeclared = true
            }

            if recordEvidence {
                appendEvidence(
                    field: fieldName, value: value, source: source,
                    confidence: confidence, timestamp: timestamp, eventID: eventID
                )
            }
        }
    }

    /// Every fact write is journalled, so the handover report can show what was
    /// observed and by which sensor rather than only the final verdict.
    mutating func appendEvidence(
        field: String,
        value: Bool,
        source: String?,
        confidence: Double?,
        timestamp: String,
        eventID: String?
    ) {
        appendEvidence(
            field: field, value: .bool(value), source: source,
            confidence: confidence, timestamp: timestamp, eventID: eventID
        )
    }

    /// The `value: null` row the Node core writes when an observation addressed a fact
    /// but could not resolve it. Kept distinct from the Bool overload so no caller can
    /// reach it by accident.
    mutating func appendUnresolvedEvidence(
        field: String,
        source: String?,
        confidence: Double?,
        timestamp: String,
        eventID: String?
    ) {
        appendEvidence(
            field: field, value: .null, source: source,
            confidence: confidence, timestamp: timestamp, eventID: eventID
        )
    }

    mutating func appendEvidence(
        field: String,
        value: JSONValue,
        source: String?,
        confidence: Double?,
        timestamp: String,
        eventID: String?
    ) {
        confirmedFacts.evidence.append(.object([
            "field": .string(field),
            "value": value,
            "source": source.map(JSONValue.string) ?? .null,
            "confidence": confidence.map(JSONValue.double) ?? .null,
            "event_id": eventID.map(JSONValue.string) ?? .null,
            "timestamp": .string(timestamp),
        ]))
    }
}

extension FactArbitration.Conflict {
    /// Serialised in the same key order and shape the Node core pushes onto
    /// `confirmed_facts.conflicts`, so the conformance corpus can diff it.
    var asJSON: JSONValue {
        .object([
            "field": .string(field),
            "existing_value": .bool(existingValue),
            "incoming_value": .bool(incomingValue),
            "existing_source": .string(existingSource),
            "incoming_source": .string(incomingSource),
            "existing_confidence": existingConfidence.map(JSONValue.double) ?? .null,
            "incoming_confidence": incomingConfidence.map(JSONValue.double) ?? .null,
            "event_id": eventID.map(JSONValue.string) ?? .null,
            "timestamp": .string(timestamp),
            "resolved": .bool(resolved),
        ])
    }
}
