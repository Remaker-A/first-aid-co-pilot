import Testing
import Foundation
import FirstAidDomain
@testable import FirstAidReport

/// Replays `report_fixtures.json` -- output recorded from the real
/// `src/report/*.js` -- against the Swift port and asserts equality.
///
/// The JS is the oracle. These tests carry no independent opinion about what the
/// right answer is; they assert only that the two implementations agree. The
/// readable, opinionated assertions live alongside the Swift port itself.
///
/// Regenerate with `node scripts/parity/genReportFixtures.mjs`.
///
/// NOTE: The Swift `FirstAidReport` port is being written in parallel. The
/// `SessionLog` port is already landed and uses `JSONValue` directly (matching
/// JS's loose-object style). `generateCallBrief` and `generateHandoverReport`
/// are not yet implemented; their tests below are written against the documented
/// APIs and will not compile until those land. Where a type name is an educated
/// guess, a TODO marks it; adjust the name to match the port, not the assertion
/// logic.
@Suite("Report parity")
struct ReportParityTests {

    let fixtures = ReportFixtures.loaded

    // MARK: - JSONValue round-trip helpers
    //
    // The fixture stores both inputs and expected outputs as `JSONValue` (the
    // dynamically-typed JSON type from FirstAidDomain). The Swift port uses
    // `JSONValue` for its inputs and outputs too (matching JS's loose-object
    // style -- see SessionLog.swift). These helpers encode any `Encodable` back
    // to `JSONValue` for comparison against the fixture.
    //
    // The round-trip through `Data` normalises integral doubles (`240.0`) and
    // ints (`240`) to the same `JSONValue.int` case, so a Swift `Double` field
    // and a JS integer compare equal -- which is correct, since JS has one
    // number type and the two values are the same number.

    /// Encodes any `Encodable` to `JSONValue` for comparison against the fixture.
    private func jsonValue<T: Encodable>(of value: T) throws -> JSONValue {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    // MARK: - Call brief parity

    @Test("generateCallBrief matches the JS oracle", arguments: ReportFixtures.loaded.callBriefCases)
    func callBriefMatches(fixture: ReportFixtures.CallBriefCase) throws {
        // TODO: confirm exact signature once the FirstAidReport port lands.
        // The JS `generateCallBrief(state, options)` takes loose objects; the
        // SessionLog port already uses `JSONValue` directly, so the call-brief
        // port is expected to do the same. If it takes typed structs instead,
        // decode fixture.state / fixture.options into them before calling.
        let actual = CallBrief.generateCallBrief(state: fixture.state, options: fixture.options)
        let actualJSON = try jsonValue(of: actual)

        #expect(actualJSON == fixture.expected, "call brief mismatch: \(fixture)")
    }

    // MARK: - Handover report parity

    @Test("generateHandoverReport JSON matches the JS oracle", arguments: ReportFixtures.loaded.handoverReportCases)
    func handoverReportJsonMatches(fixture: ReportFixtures.HandoverReportCase) throws {
        // TODO: confirm exact signature once the FirstAidReport port lands.
        // The JS `generateHandoverReport(logInput, state, options)` takes loose
        // objects; the SessionLog port already uses `JSONValue` directly, so the
        // handover port is expected to do the same. If it takes typed structs
        // instead, decode the fixture fields into them before calling.
        let actual = HandoverReportGenerator.generateHandoverReport(
            logInput: fixture.logInput,
            state: fixture.state,
            options: fixture.options
        )

        // The JS returns `{ text, json }`. The structured `json` is compared as
        // a full object; the `text` is compared as an exact string (every
        // character matters -- it is what a 120 dispatcher reads).
        let actualJSON = try jsonValue(of: actual.json)
        #expect(actualJSON == fixture.expectedJson, "handover json mismatch: \(fixture)")

        #expect(actual.text == fixture.expectedText, "handover text mismatch: \(fixture)")
    }

    // MARK: - Session log parity
    //
    // The SessionLog port is already landed. It takes `JSONValue` for event /
    // state / action / logEvent args and a `now: (() -> String)?` clock closure.
    // The fixture records each step as `{ method, args: [JSONValue...] }` and
    // the constructor `now` as a frozen ISO-8601 string.

    @Test("SessionLog toJSON matches the JS oracle", arguments: ReportFixtures.loaded.sessionLogCases)
    func sessionLogMatches(fixture: ReportFixtures.SessionLogCase) throws {
        // Build the SessionLog with the fixture's constructor options. `now` is
        // the frozen clock value (the return value of the JS `now: () => "..."`);
        // inject it as a closure that returns that string.
        let nowClosure: (() -> String)? = fixture.options.now.map { string in { string } }

        let log = SessionLog(
            sessionId: fixture.options.sessionId ?? "sess_unknown",
            startedAt: fixture.options.startedAt,
            now: nowClosure
        )

        // Replay each step. The fixture records `{ method, args }` where args
        // is the JSON array of positional arguments. Each method takes
        // JSONValue args (event/state/action/logEvent), matching the landed
        // SessionLog API.
        for step in fixture.steps {
            switch step.method {
            case "recordEvent":
                let event = step.args[safe: 0] ?? .object([:])
                let state = step.args[safe: 1] ?? .object([:])
                log.recordEvent(event: event, state: state)

            case "recordAction":
                let action = step.args[safe: 0] ?? .object([:])
                let state = step.args[safe: 1] ?? .object([:])
                // recordAction in JS takes an optional third `validation` arg;
                // the Swift port defaults it to `.object([:])`.
                if let validation = step.args[safe: 2] {
                    log.recordAction(action: action, state: state, validation: validation)
                } else {
                    log.recordAction(action: action, state: state)
                }

            case "recordState":
                let state = step.args[safe: 0] ?? .object([:])
                let event = step.args[safe: 1] ?? .object([:])
                log.recordState(state: state, event: event)

            case "recordLogEvent":
                let logEvent = step.args[safe: 0] ?? .object([:])
                let state = step.args[safe: 1] ?? .object([:])
                log.recordLogEvent(logEvent: logEvent, state: state)

            default:
                Issue.record("unknown session log method: \(step.method)")
            }
        }

        let actual = log.toJSON()
        let actualJSON = try jsonValue(of: actual)
        #expect(actualJSON == fixture.expectedJson, "session log mismatch: \(fixture)")
    }

    // MARK: - Fixture integrity

    @Test("fixture loads and covers the expected branches")
    func fixtureIntegrity() {
        // Guards against an empty fixture that would make the parameterised
        // tests above pass without executing a single case.
        #expect(fixtures.callBriefCases.count >= 20, "call_brief corpus too small")
        #expect(fixtures.handoverReportCases.count >= 15, "handover_report corpus too small")
        #expect(fixtures.sessionLogCases.count >= 8, "session_log corpus too small")

        // Every case has a name for failure messaging.
        #expect(fixtures.callBriefCases.allSatisfy { !$0.name.isEmpty })
        #expect(fixtures.handoverReportCases.allSatisfy { !$0.name.isEmpty })
        #expect(fixtures.sessionLogCases.allSatisfy { !$0.name.isEmpty })
    }
}

// MARK: - Safe array subscript
//
// `step.args[safe: i]` returns nil for out-of-bounds indices, mirroring JS's
// `undefined` for a missing positional argument. The Swift SessionLog methods
// default their args to `.object([:])`, so nil here -> default empty object,
// matching JS's `event = {}` default.

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
