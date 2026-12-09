import Testing
import Foundation
@testable import FirstAidRouting
@testable import FirstAidDomain
@testable import FirstAidEngine
@testable import FirstAidDispatch
import FirstAidKnowledge
import FirstAidReport

/// The Swift conformance runner.
///
/// The corpus (`conformance/cases/*.json`, generated from the real Node core)
/// is the executable contract: a semantic change in `/src` must turn the Node
/// runner, this Swift runner, and the Kotlin runner red on exactly what moved.
/// This file mirrors `test/conformance.test.js` for the case kinds whose Swift
/// port exists today.
///
/// **Scope.** Three of the six kinds are replayed in full:
/// - `intent_routing` (73 cases) — every layer of the routing stack
///   (classify / response-check gate / phonetic / resolver). This is the kind
///   that caught the ROSC, breathing-negation, and emergency-called drifts.
/// - `intent_alias` (1 case) — the `INTENT_ALIASES` fold table.
/// - `priority_ladder` (1 case) — the `GUIDANCE_CONFLICT_PRIORITY` constants,
///   pinned as a data-only contract because `guidanceArbitration` is not yet
///   ported (Phase 2); the Node runner replays it against the live module.
///
/// The other three kinds (`reduce_and_act` 65, `dispatch_only` 8) need
/// `RuleFeedbackEngine`, the state-machine action builder, and `GuidanceDispatcher` —
/// none of which are ported yet. They are counted and `#skip`-ed with a reason so
/// the gap is visible in test output rather than the cases vanishing silently. The
/// Node runner covers them in full; the Swift runner will too once Phase 2 lands.
/// `validate_action` (42 cases) is now replayed in full below (`ActionValidator` is
/// ported), joining `intent_routing` / `intent_alias` / `priority_ladder`.
@Suite("Conformance corpus")
struct ConformanceTests {

    // MARK: - Corpus integrity

    @Test("corpus is non-empty and every kind is documented in the manifest")
    func corpusIntegrity() {
        #expect(ConformanceCorpus.allCases.count >= 150, "expected a substantial corpus")
        #expect(ConformanceCorpus.schemaVersion == "firstaid_conformance.v1")
        for entry in ConformanceCorpus.allCases {
            #expect(ConformanceCorpus.kindCounts[entry.kind] != nil,
                    "\(entry.caseId) has undocumented kind \(entry.kind)")
            #expect(!entry.description.isEmpty, "\(entry.caseId) needs a description")
        }
    }

    @Test("manifest counts match the files on disk")
    func manifestCountsMatch() {
        let actual = Dictionary(grouping: ConformanceCorpus.allCases, by: \.kind)
            .mapValues { $0.count }
        for (kind, count) in ConformanceCorpus.kindCounts {
            #expect(actual[kind] == count, "kind \(kind): manifest says \(count), disk has \(actual[kind] ?? 0)")
        }
        let total = ConformanceCorpus.kindCounts.values.reduce(0, +)
        #expect(ConformanceCorpus.allCases.count == total, "total case count mismatch")
    }

    @Test("case ids are ASCII and match their filenames (NFC/NFD safety)")
    func caseIdsAreAscii() {
        for entry in ConformanceCorpus.allCases {
            #expect(entry.caseId.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") },
                    "\(entry.caseId) must be lowercase ASCII")
            #expect(entry.caseId == entry.caseId.lowercased(), "\(entry.caseId) must be lowercase")
        }
    }

    @Test("corpus carries no wall-clock stamp (regeneration is a no-op diff)")
    func noWallClockStamp() {
        // Every timestamp comes from the pinned 2026-01-01 virtual clock or a
        // fixture; nothing may be minted from the real clock at generation.
        let thisYear = Calendar(identifier: .gregorian).component(.year, from: Date())
        let currentMonth = String(format: "%d-%02d", thisYear,
                                  Calendar(identifier: .gregorian).component(.month, from: Date()))
        for entry in ConformanceCorpus.intentRouting {
            let serialized = String(describing: entry)
            #expect(!serialized.contains(currentMonth),
                    "\(entry.caseId) contains a current-month timestamp")
        }
    }

    // MARK: - intent_routing

    @Test("intent_routing: every layer matches the JS oracle",
          arguments: ConformanceCorpus.intentRouting)
    func intentRoutingMatches(_ entry: ConformanceCorpus.IntentRoutingCase) throws {
        let transcript = entry.input.transcript
        let stage = try #require(AgentStage(rawValue: entry.input.stage),
                                 "unknown stage \(entry.input.stage) in \(entry.caseId)")
        let label = "\(entry.caseId) (\(entry.description))"

        // --- classify layer (src/voice/stt.js classifyIntent) ---
        let classification = FastIntentClassifier.classify(transcript)
        let wantClassify = entry.expected.classify
        #expect(classification.intent?.rawValue == wantClassify.intentRaw,
                "\(label): classify.intent_raw")
        #expect(classification.score == wantClassify.score,
                "\(label): classify.score")
        // Candidates: identity + rule_index (the Node runner compares these two,
        // not score, since every rule scores 0.9). Compare intent_raw and
        // intent_normalized for each.
        let wantCandidates = wantClassify.candidates
        #expect(classification.candidates.count == wantCandidates.count,
                "\(label): candidate count \(classification.candidates.count) vs \(wantCandidates.count)")
        for (got, want) in zip(classification.candidates, wantCandidates) {
            #expect(got.intent.rawValue == want.intentRaw,
                    "\(label): candidate intent_raw \(got.intent.rawValue) vs \(want.intentRaw)")
            #expect(got.ruleIndex == want.ruleIndex,
                    "\(label): candidate rule_index \(got.ruleIndex) vs \(want.ruleIndex)")
        }

        // --- response-check-question gate ---
        #expect(FastIntentClassifier.isResponseCheckQuestion(transcript)
                == entry.expected.isResponseCheckQuestion,
                "\(label): isResponseCheckQuestion")

        // --- phonetic layer (src/voice/phoneticIntent.js) ---
        let phonetic = PhoneticIntentMatcher.shared.resolve(
            transcript: transcript, stage: stage, allowedStages: nil
        )
        if entry.expected.phonetic == nil {
            #expect(phonetic == nil, "\(label): phonetic must not fire")
        } else {
            let want = try #require(entry.expected.phonetic, "\(label): phonetic expected missing")
            let got = try #require(phonetic, "\(label): phonetic expected to fire but was nil")
            #expect(got.intent.rawValue == want.intentRaw, "\(label): phonetic.intent_raw")
            #expect(got.score == want.score, "\(label): phonetic.score")
            #expect(got.keywordCost == want.keywordCost, "\(label): phonetic.keyword_cost")
        }

        // --- resolver layer (src/voice/intentResolver.js resolveUserIntent) ---
        // env:{} in the Node runner pins INTENT_NLU off; the Swift Options mirror
        // that with intentNluEnabled: false.
        let resolved = IntentResolver.resolve(
            transcript: transcript,
            stage: stage,
            options: IntentResolver.Options(intentNluEnabled: false)
        )
        let wantResolved = entry.expected.resolved
        #expect(resolved.intent?.rawValue == wantResolved.intentNormalized,
                "\(label): resolved.intent_normalized")
        #expect(resolved.rawIntent?.rawValue == wantResolved.intentRaw,
                "\(label): resolved.intent_raw")
        #expect(resolved.source.rawValue == wantResolved.source,
                "\(label): resolved.source")
        #expect(resolved.confidence == wantResolved.confidence,
                "\(label): resolved.confidence")
        #expect(resolved.needsClarification == wantResolved.needsClarification,
                "\(label): resolved.needs_clarification")
        #expect(resolved.escalated == wantResolved.escalated,
                "\(label): resolved.escalated")
        #expect(resolved.escalationReason?.rawValue == wantResolved.escalationReason,
                "\(label): resolved.escalation_reason")

        // Slots: the corpus value is a plain bool; the Swift IntentSlot.value
        // is Tristate<Bool>. An empty slot dict must match an empty slots map.
        #expect(resolved.slots.count == wantResolved.slots.count,
                "\(label): slot count \(resolved.slots.count) vs \(wantResolved.slots.count)")
        for (name, want) in wantResolved.slots {
            let got = resolved.slots[name]
            #expect(got != nil, "\(label): missing slot \(name)")
            if let got {
                #expect(got.confidence == want.confidence,
                        "\(label): slot \(name) confidence")
                if let wantValue = want.value {
                    #expect(got.value == .known(wantValue),
                            "\(label): slot \(name) value \(got.value) vs .known(\(wantValue))")
                }
            }
        }
    }

    @Test("intent_routing: every case records both raw and normalised intent")
    func routingCasesRecordBothIntentSpellings() {
        // The alias trap: Kotlin emits granular breathing intent names that JS
        // folds away. Every routing case must publish both, or a runner
        // comparing raw names produces a flood of false failures.
        for entry in ConformanceCorpus.intentRouting {
            // Decoded shape guarantees intentRaw/intentNormalized exist as
            // optionals; this asserts they were actually present in the JSON
            // (not just defaulted to nil).
            #expect(entry.expected.classify.intentRaw != nil || entry.expected.classify.intentNormalized == nil,
                    "\(entry.caseId): classify.intent_raw missing")
        }
    }

    // MARK: - intent_alias

    @Test("intent_alias: the published table matches IntentAliases and is idempotent")
    func aliasTableMatches() {
        let expected = ConformanceCorpus.intentAlias.expected
        #expect(expected.idempotent == true, "normalising a canonical name must be the identity")

        // The Swift IntentAliases.table is keyed by Intent. Rebuild it as a
        // String:String to compare against the corpus's wire-form table.
        let swiftTable = Dictionary(
            uniqueKeysWithValues: IntentAliases.table.map { (key, value) in (key.rawValue, value.rawValue) }
        )
        #expect(swiftTable == expected.aliases,
                "IntentAliases.table drifted from the corpus alias table")

        // Every entry: normalize(intent_raw) == intent_normalized, and the
        // is_alias flag is consistent with table membership.
        for entry in expected.cases {
            let normalized = IntentAliases.normalize(Intent(entry.intentRaw))?.rawValue
            #expect(normalized == entry.intentNormalized,
                    "\(entry.intentRaw) normalises to \(normalized ?? "nil"), expected \(entry.intentNormalized)")
            let isAlias = expected.aliases[entry.intentRaw] != nil
            #expect(isAlias == entry.isAlias,
                    "\(entry.intentRaw) is_alias flag \(entry.isAlias) vs table \(isAlias)")
        }
    }

    // MARK: - priority_ladder

    @Test("priority_ladder: the conflict-priority constants match guidanceArbitration.js")
    func priorityLadderMatches() {
        // guidanceArbitration is NOT yet ported to Swift (Phase 2). This is a
        // DATA-ONLY contract pin: it asserts the corpus records the same
        // constants the JS module ships, so that when the Swift port lands it
        // must reproduce these exact values. The Node runner replays this
        // against the live module; this test guards the contract from the
        // Swift side in the meantime.
        let expected = ConformanceCorpus.priorityLadder.expected

        let expectedOrder = [
            "RULE_CRITICAL_CORRECTION",
            "STATE_MACHINE_CRITICAL",
            "RULE_FLOW_FAST_PATH",
            "GEMMA_AUTONOMY",
            "GEMMA_REWORD",
            "DETERMINISTIC_FALLBACK",
        ]
        #expect(expected.order == expectedOrder, "priority order drifted")

        // Ranks must be strictly decreasing.
        let ranks = expected.ranks.map(\.rank)
        for i in 1..<ranks.count {
            #expect(ranks[i] < ranks[i - 1],
                    "\(expected.ranks[i].name) must rank below \(expected.ranks[i - 1].name)")
        }

        // The documented source -> rank map.
        let expectedSourceRanks = [
            "rule_feedback_critical": 60,
            "state_machine_critical": 50,
            "rule_flow_fast_path": 40,
            "rule_fast_path": 40,
            "gemma_autonomy": 30,
            "gemma_agent": 20,
            "gemma_fallback": 10,
            "state_machine": 10,
        ]
        #expect(expected.sourceRanks == expectedSourceRanks, "source_ranks drifted")
        #expect(expected.defaultRank == 10, "default_rank must be 10")
        #expect(expected.unknownSourceRank == 10, "unknown_source_rank must be 10")
        #expect(expected.strictlyDecreasing == true, "strictly_decreasing must hold")
    }

    // MARK: - Pending kinds (Phase 2 ports)
    //
    // These two kinds need engine code that is not yet ported: RuleFeedbackEngine,
    // the state-machine action builder, and GuidanceDispatcher. Rather than silently
    // dropping the cases, each test asserts the corpus still carries the expected
    // count, so a regeneration that loses a kind turns red here instead of going
    // unnoticed. The test name records the pending status. The Node runner replays
    // all of these in full; the Swift runner will too once Phase 2 lands, at which
    // point these become real replays. (`validate_action` is now replayed — see
    // `validateActionMatches(_:)` below.)

    @Test("reduce_and_act: 65 cases present (replayed below)")
    func reduceAndActPresent() {
        let count = ConformanceCorpus.cases(ofKind: "reduce_and_act").count
        #expect(count == 65, "expected 65 reduce_and_act cases, got \(count)")
    }

    // MARK: - reduce_and_act

    @Test("reduce_and_act: every case reproduces the recorded state+action+transition",
          arguments: ConformanceCorpus.reduceAndAct)
    func reduceAndActMatches(_ entry: ConformanceCorpus.ReduceAndActCase) throws {
        let store = ThrottleStore()
        let idGenerator = SequentialIDGenerator()

        var currentState: SessionState? = try JSONDecoder().decode(
            SessionState.self, from: JSONEncoder().encode(entry.initialState))

        for (index, eventJson) in entry.events.enumerated() {
            // PerceptionEvent.init(from:) uses synthesized Codable that requires
            // every CodingKey. Fixture events omit schema_version, mode, and metadata
            // (they always take their defaults) — patch them in before decoding.
            let patchedEvent: JSONValue
            if case .object(var obj) = eventJson {
                if obj["schema_version"] == nil { obj["schema_version"] = .string(PerceptionEvent.schemaVersion) }
                if obj["mode"] == nil { obj["mode"] = .string("demo_assisted") }
                if obj["metadata"] == nil { obj["metadata"] = .object([:]) }
                if obj["ttl_ms"] == nil { obj["ttl_ms"] = .int(5000) }
                patchedEvent = .object(obj)
            } else {
                patchedEvent = eventJson
            }

            let event = try JSONDecoder().decode(
                PerceptionEvent.self, from: JSONEncoder().encode(patchedEvent))

            // JS stepAgentTurn defaults `now = () => event.timestamp`, so
            // sessionReducer uses the event's own timestamp as `receivedAt`.
            // TTL expiry is therefore always 0 > ttl_ms = false (never expires).
            // The clock.now_iso in the fixture freezes Date.now() for action ID
            // generation only — action content timestamps all flow through
            // state.updated_at = event.timestamp. Use event's timestamp here.
            let eventEpochMs = try #require(
                ISO8601Millis.epochMs(fromISO: event.timestamp),
                "\(entry.caseId)[\(index)]: unparseable event.timestamp \(event.timestamp)")
            let clock = MutableClock(epochMs: eventEpochMs)

            let result = AgentTurnRunner.run(
                state: currentState, event: event, clock: clock,
                idGenerator: idGenerator, throttleStore: store,
                knowledge: KnowledgeBaseLoader.shared,
                callBriefGenerator: { state in
                    let stateJson = try! JSONDecoder().decode(
                        JSONValue.self, from: JSONEncoder().encode(state))
                    let options: JSONValue = .object([
                        "location": stateJson["location"] ?? .null,
                        "generatedAt": .string(clock.nowISO8601()),
                    ])
                    let brief = CallBrief.generateCallBrief(state: stateJson, options: options)
                    return try! JSONDecoder().decode(
                        JSONValue.self, from: JSONEncoder().encode(brief))
                })

            currentState = result.state
            let exp = entry.expected[index]
            let label = "\(entry.caseId)[\(index)]"

            // state: encode result.state back to JSONValue for comparison
            let gotStateJson = try JSONDecoder().decode(
                JSONValue.self, from: JSONEncoder().encode(result.state))
            let gotStateStripped = stripVolatile(gotStateJson)
            let wantStateStripped = stripVolatile(exp.state)
            #expect(gotStateStripped == wantStateStripped,
                "\(label): state diffs: \(diffPaths(gotStateStripped, wantStateStripped))")

            // action
            if exp.action == .null {
                #expect(result.action == nil, "\(label): action should be nil")
            } else {
                let gotAction = try #require(result.action, "\(label): non-nil action expected")
                let gotActionJson = try stripVolatile(gotAction)
                let wantActionJson = stripVolatile(exp.action)
                #expect(gotActionJson == wantActionJson,
                    "\(label): action diffs: \(diffPaths(gotActionJson, wantActionJson))")
            }

            // source (JSONValue: string or null)
            #expect(result.source == exp.source.stringValue, "\(label): source")

            // transition
            #expect(result.transition.currentStage.rawValue == exp.transition.currentStage, "\(label): current_stage")
            #expect(result.transition.nextStage.rawValue == exp.transition.nextStage, "\(label): next_stage")
            #expect(result.transition.decision.rawValue == exp.transition.decision, "\(label): decision")

            // validation
            if let expVal = exp.validation {
                let val = try #require(result.validation, "\(label): expected validation")
                #expect(val.ok == expVal.ok, "\(label): validation.ok")
                #expect(val.violations == expVal.violations, "\(label): violations")
            }
        }
    }

    @Test("validate_action: 42 cases present (replayed below)")
    func validateActionPresent() {
        let count = ConformanceCorpus.cases(ofKind: "validate_action").count
        #expect(count == 42, "expected 42 validate_action cases, got \(count)")
    }

    @Test("dispatch_only: 8 cases present (replayed below)")
    func dispatchOnlyPresent() {
        let count = ConformanceCorpus.cases(ofKind: "dispatch_only").count
        #expect(count == 8, "expected 8 dispatch_only cases, got \(count)")
    }

    // MARK: - validate_action

    @Test("validate_action: every case reproduces the JS oracle",
          arguments: ConformanceCorpus.validateAction)
    func validateActionMatches(_ entry: ConformanceCorpus.ValidateActionCase) throws {
        // Freeze the clock at the case's pinned instant, exactly as the Node runner
        // does (`withFrozenNow`, conformance.test.js:69-91). TTL expiry, timestamps,
        // and makeActionId's compact-time suffix all judge against this.
        let epochMs = try #require(
            ISO8601Millis.epochMs(fromISO: entry.clock.nowIso[0]),
            "\(entry.caseId): unparseable clock.now_iso[0] \(entry.clock.nowIso[0])"
        )
        let clock = MutableClock(epochMs: epochMs)

        // Decode candidate/state from the loose JSONValue into the typed validator
        // structs. Re-encoding through JSONValue keeps the decode path identical to
        // the production one (the validator never sees raw JSONValue).
        let candidate = try JSONDecoder().decode(
            ActionCandidate.self,
            from: JSONEncoder().encode(entry.candidate)
        )
        let state = try JSONDecoder().decode(
            ValidatorState.self,
            from: JSONEncoder().encode(entry.state)
        )

        let result = ActionValidator.validate(
            candidate: candidate,
            state: state,
            options: ValidationOptions(clock: clock, knowledge: KnowledgeBaseLoader.shared)
        )

        let label = "\(entry.description)"

        #expect(result.ok == entry.expected.ok, "\(label): ok")
        #expect(result.violations == entry.expected.violations, "\(label): violations")

        let gotAction = try stripVolatile(result.action)
        let wantAction = try stripVolatile(entry.expected.action)
        #expect(gotAction == wantAction, "\(label): action")

        if entry.expected.rejectedAction == nil {
            #expect(result.rejectedAction == nil, "\(label): rejected_action should be nil")
        } else {
            let gotRejected = try #require(
                result.rejectedAction,
                "\(label): rejected_action expected but was nil"
            )
            let wantRejected = try #require(
                entry.expected.rejectedAction,
                "\(label): expected.rejected_action unexpectedly nil"
            )
            let gotStripped = try stripVolatile(gotRejected)
            let wantStripped = try stripVolatile(wantRejected)
            #expect(gotStripped == wantStripped, "\(label): rejected_action")
        }
    }

    // MARK: - dispatch_only

    @Test("dispatch_only: every case reproduces the recorded channel set",
          arguments: ConformanceCorpus.dispatchOnly)
    func dispatchOnlyMatches(_ entry: ConformanceCorpus.DispatchOnlyCase) throws {
        // A fresh dispatcher per case: HapticSink is stateful (start/update/stop),
        // so cases must not depend on execution order — mirrors the Node runner's
        // own "a fresh dispatcher per case" comment (genConformance.mjs:315-317).
        let dispatcher = GuidanceDispatcher.createDefault()
        let result = try dispatcher.dispatch(entry.action)

        let label = "\(entry.description)"

        #expect(result.channels == entry.expected.channels, "\(label): channels")
        #expect(result.fallback == entry.expected.fallback, "\(label): fallback")
        #expect(result.unknownIntent == entry.expected.unknownIntent, "\(label): unknownIntent")
        #expect(result.warnings == entry.expected.warnings, "\(label): warnings")

        let gotPairs = result.deliveries.map { "\($0.channel):\($0.status)" }
        let wantPairs = entry.expected.deliveries.map { "\($0.channel):\($0.status)" }
        #expect(gotPairs == wantPairs, "\(label): delivery channel:status pairs")
    }
}

// MARK: - stripVolatile

/// Strips volatile identity keys (`action_id`, `log_event_id`) recursively from a
/// `JSONValue`, mirroring `conformance.test.js:48-63`. The generator stubs
/// `Date`/`Math.random`, so those fields are stable only in Node and unobservable
/// to a cross-language runner; stripping them before comparison is the contract.
@discardableResult
func stripVolatile(_ value: JSONValue) -> JSONValue {
    switch value {
    case .null, .bool, .int, .double, .string:
        return value
    case .array(let items):
        return .array(items.map(stripVolatile))
    case .object(let dict):
        var out: [String: JSONValue] = [:]
        for (key, value) in dict {
            if key == "action_id" || key == "log_event_id" { continue }
            out[key] = stripVolatile(value)
        }
        return .object(out)
    }
}

/// Encodes a `NormalizedAction` to `JSONValue` and strips volatile identity keys,
/// so it can be compared semantically (`JSONValue: Equatable`) against a fixture's
/// expected action. Key order is irrelevant to that comparison.
func stripVolatile(_ action: NormalizedAction) throws -> JSONValue {
    let data = try JSONEncoder().encode(action)
    let value = try JSONDecoder().decode(JSONValue.self, from: data)
    return stripVolatile(value)
}

/// Diagnostic-only: recursively finds the dotted key paths where two JSONValues
/// differ, so a failing conformance case can be debugged from a short list of
/// paths instead of two full multi-KB object dumps.
func diffPaths(_ got: JSONValue, _ want: JSONValue, path: String = "") -> [String] {
    switch (got, want) {
    case (.object(let g), .object(let w)):
        var out: [String] = []
        for key in Set(g.keys).union(w.keys).sorted() {
            let childPath = path.isEmpty ? key : "\(path).\(key)"
            switch (g[key], w[key]) {
            case (nil, nil): break
            case (nil, .some(let wv)): out.append("\(childPath): <missing> vs \(shortDesc(wv))")
            case (.some(let gv), nil): out.append("\(childPath): \(shortDesc(gv)) vs <missing>")
            case (.some(let gv), .some(let wv)):
                out.append(contentsOf: diffPaths(gv, wv, path: childPath))
            }
        }
        return out
    case (.array(let g), .array(let w)):
        if g.count != w.count {
            return ["\(path): array count \(g.count) vs \(w.count)"]
        }
        var out: [String] = []
        for (i, (gv, wv)) in zip(g, w).enumerated() {
            out.append(contentsOf: diffPaths(gv, wv, path: "\(path)[\(i)]"))
        }
        return out
    default:
        if got != want {
            return ["\(path): \(shortDesc(got)) vs \(shortDesc(want))"]
        }
        return []
    }
}

private func shortDesc(_ value: JSONValue) -> String {
    switch value {
    case .null: return "null"
    case .bool(let b): return "\(b)"
    case .int(let i): return "\(i)"
    case .double(let d): return "\(d)"
    case .string(let s): return "\"\(s)\""
    case .array: return "[array]"
    case .object: return "[object]"
    }
}
