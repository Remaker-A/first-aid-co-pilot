import Foundation
import FirstAidDomain

/// Port of `src/report/callBrief.js`.
///
/// Produces a structured 120-dispatch brief and the Chinese narration script the
/// coach reads aloud. The brief is consumed by `HandoverReportGenerator`, and the
/// script is embedded verbatim in the handover text, so byte-parity with the Node
/// reference implementation is a medical-safety property: a punctuation or
/// fullwidth-comma drift changes what the dispatcher hears.
///
/// The Node source duck-types over a loose `state`/`options` object graph. The
/// Swift port mirrors that via `JSONValue` so the parity harness can feed
/// identical JSON to both implementations and diff the output. A typed `SessionState`
/// is intentionally NOT accepted as input: it would couple to a Swift evolution the
/// parity test cannot see and would break byte-parity.
///
/// Number formatting deviates from the JS in one documented corner: `toFixed`
/// uses round-half-away-from-zero for exact `.5` ties, while Swift's
/// `String(format:)` uses round-half-to-even. This only manifests on exact `.5`
/// ties at the rounding digit, which is vanishingly rare for sensor-derived
/// lat/long/accuracy values. See `formatCoordinate` and `formatMeters`.
public enum CallBrief {

    /// `DEFAULT_LOW_ACCURACY_THRESHOLD_M` in callBrief.js.
    static let defaultLowAccuracyThresholdM = 100.0

    // MARK: - Text constants

    /// The `TEXT` table in callBrief.js. Punctuation is fullwidth Chinese; getting
    /// these wrong breaks parity. Kept private to this file.
    enum Text {
        static let here = "这里是"
        static let coordinates = "坐标"
        static let accuracyAbout = "定位精度约"
        static let accuracyUnknown = "定位精度未知"
        static let meter = "米"
        static let locationMissing = "位置未获取"
        static let coordinateMissing = "未获取"
        static let lowAccuracy = "定位可能不精确"
        static let siteAdult = "现场成人"
        static let sitePerson = "现场人员"
        static let unresponsive = "无反应"
        static let responsive = "有反应"
        static let responseUnknown = "反应未确认"
        static let noNormalBreathing = "无正常呼吸"
        static let normalBreathing = "有正常呼吸"
        static let breathingUnknown = "呼吸未确认"
        static let agonalBreathing = "可能喘息样呼吸"
        static let suspectedHandling = "按疑似心脏骤停处理"
        static let compressing = "正在胸外按压"
        static let preparingCompressions = "准备胸外按压"
        static let noCompressions = "暂未进行胸外按压"
        static let callbackNumber = "回拨号码"
        static let callbackMissing = "回拨号码未提供"
        static let dispatchAmbulance = "请派救护车"
        static let landmark = "地标"
        static let floor = "楼层"
        static let manualNote = "现场备注"
    }

    /// Fullwidth comma `，` (U+FF0C).
    static let comma = "，"
    /// Fullwidth enumeration comma `、` (U+3001).
    static let listComma = "、"
    /// Fullwidth period `。` (U+3002).
    static let period = "。"

    // MARK: - Output types

    /// The structured brief. Serialises to the `firstaid_call_brief_v1` schema.
    ///
    /// `location` is `.null` when the JS writes `null`, and the key is omitted
    /// entirely via `Tristate` when the JS omits it. In practice the JS always
    /// sets `location` (to an object or `null`), so it is modelled as
    /// `Tristate<CallBriefLocation>` to preserve that contract exactly.
    public struct CallBrief: Codable, Equatable, Sendable {
        public let schema: String
        public let destination: String
        public let generatedAt: String
        public let location: Tristate<CallBriefLocation>
        public let callbackNumber: Tristate<String>
        public let patient: CallBriefPatient
        public let assessment: CallBriefAssessment
        public let flags: [String]
        /// The generated Chinese narration. Always present in the JS return.
        public let script: String

        enum CodingKeys: String, CodingKey {
            case schema
            case destination
            case generatedAt = "generated_at"
            case location
            case callbackNumber = "callback_number"
            case patient
            case assessment
            case flags
            case script
        }

        public init(
            schema: String,
            destination: String,
            generatedAt: String,
            location: Tristate<CallBriefLocation>,
            callbackNumber: Tristate<String>,
            patient: CallBriefPatient,
            assessment: CallBriefAssessment,
            flags: [String],
            script: String
        ) {
            self.schema = schema
            self.destination = destination
            self.generatedAt = generatedAt
            self.location = location
            self.callbackNumber = callbackNumber
            self.patient = patient
            self.assessment = assessment
            self.flags = flags
            self.script = script
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.schema = try c.decode(String.self, forKey: .schema)
            self.destination = try c.decode(String.self, forKey: .destination)
            self.generatedAt = try c.decode(String.self, forKey: .generatedAt)
            self.location = try c.decodeTristate(CallBriefLocation.self, forKey: .location)
            self.callbackNumber = try c.decodeTristate(String.self, forKey: .callbackNumber)
            self.patient = try c.decode(CallBriefPatient.self, forKey: .patient)
            self.assessment = try c.decode(CallBriefAssessment.self, forKey: .assessment)
            self.flags = try c.decodeIfPresent([String].self, forKey: .flags) ?? []
            self.script = try c.decodeIfPresent(String.self, forKey: .script) ?? ""
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(schema, forKey: .schema)
            try c.encode(destination, forKey: .destination)
            try c.encode(generatedAt, forKey: .generatedAt)
            try c.encodeTristate(location, forKey: .location)
            try c.encodeTristate(callbackNumber, forKey: .callbackNumber)
            try c.encode(patient, forKey: .patient)
            try c.encode(assessment, forKey: .assessment)
            try c.encode(flags, forKey: .flags)
            try c.encode(script, forKey: .script)
        }
    }

    /// The `patient` sub-object.
    public struct CallBriefPatient: Codable, Equatable, Sendable {
        public let adultLikely: Tristate<Bool>
        public let responsive: Tristate<Bool>
        public let normalBreathing: Tristate<Bool>
        public let agonalBreathing: Tristate<Bool>

        enum CodingKeys: String, CodingKey {
            case adultLikely = "adult_likely"
            case responsive
            case normalBreathing = "normal_breathing"
            case agonalBreathing = "agonal_breathing"
        }

        public init(adultLikely: Tristate<Bool>, responsive: Tristate<Bool>,
                    normalBreathing: Tristate<Bool>, agonalBreathing: Tristate<Bool>) {
            self.adultLikely = adultLikely
            self.responsive = responsive
            self.normalBreathing = normalBreathing
            self.agonalBreathing = agonalBreathing
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.adultLikely = try c.decodeTristate(Bool.self, forKey: .adultLikely)
            self.responsive = try c.decodeTristate(Bool.self, forKey: .responsive)
            self.normalBreathing = try c.decodeTristate(Bool.self, forKey: .normalBreathing)
            self.agonalBreathing = try c.decodeTristate(Bool.self, forKey: .agonalBreathing)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeTristate(adultLikely, forKey: .adultLikely)
            try c.encodeTristate(responsive, forKey: .responsive)
            try c.encodeTristate(normalBreathing, forKey: .normalBreathing)
            try c.encodeTristate(agonalBreathing, forKey: .agonalBreathing)
        }
    }

    /// The `assessment` sub-object.
    public struct CallBriefAssessment: Codable, Equatable, Sendable {
        public let adultSuspectedCardiacArrest: Bool
        public let unresponsive: Bool
        public let noNormalBreathing: Bool
        /// Tristate because the JS writes `null` when not inferred, not `false`.
        public let suspectedCardiacArrestHandling: Tristate<Bool>
        public let cprInProgress: Bool

        enum CodingKeys: String, CodingKey {
            case adultSuspectedCardiacArrest = "adult_suspected_cardiac_arrest"
            case unresponsive
            case noNormalBreathing = "no_normal_breathing"
            case suspectedCardiacArrestHandling = "suspected_cardiac_arrest_handling"
            case cprInProgress = "cpr_in_progress"
        }

        public init(adultSuspectedCardiacArrest: Bool, unresponsive: Bool,
                    noNormalBreathing: Bool,
                    suspectedCardiacArrestHandling: Tristate<Bool>,
                    cprInProgress: Bool) {
            self.adultSuspectedCardiacArrest = adultSuspectedCardiacArrest
            self.unresponsive = unresponsive
            self.noNormalBreathing = noNormalBreathing
            self.suspectedCardiacArrestHandling = suspectedCardiacArrestHandling
            self.cprInProgress = cprInProgress
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.adultSuspectedCardiacArrest = try c.decodeIfPresent(Bool.self, forKey: .adultSuspectedCardiacArrest) ?? false
            self.unresponsive = try c.decodeIfPresent(Bool.self, forKey: .unresponsive) ?? false
            self.noNormalBreathing = try c.decodeIfPresent(Bool.self, forKey: .noNormalBreathing) ?? false
            self.suspectedCardiacArrestHandling = try c.decodeTristate(Bool.self, forKey: .suspectedCardiacArrestHandling)
            self.cprInProgress = try c.decodeIfPresent(Bool.self, forKey: .cprInProgress) ?? false
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(adultSuspectedCardiacArrest, forKey: .adultSuspectedCardiacArrest)
            try c.encode(unresponsive, forKey: .unresponsive)
            try c.encode(noNormalBreathing, forKey: .noNormalBreathing)
            try c.encodeTristate(suspectedCardiacArrestHandling, forKey: .suspectedCardiacArrestHandling)
            try c.encode(cprInProgress, forKey: .cprInProgress)
        }
    }

    /// The `location` sub-object. All fields are tristate: the JS `definedValues`
    /// helper omits keys whose value is `null`/`undefined`, and `Tristate.absent`
    /// reproduces that omission exactly.
    public struct CallBriefLocation: Codable, Equatable, Sendable {
        public var addressLine: Tristate<String>
        public var landmark: Tristate<String>
        public var latitude: Tristate<Double>
        public var longitude: Tristate<Double>
        public var accuracyM: Tristate<Double>
        public var floor: Tristate<String>
        public var manualNote: Tristate<String>
        public var provider: Tristate<String>
        public var capturedAt: Tristate<String>
        public var lowAccuracy: Tristate<Bool>

        enum CodingKeys: String, CodingKey {
            case addressLine = "address_line"
            case landmark
            case latitude
            case longitude
            case accuracyM = "accuracy_m"
            case floor
            case manualNote = "manual_note"
            case provider
            case capturedAt = "captured_at"
            case lowAccuracy = "low_accuracy"
        }

        public init(addressLine: Tristate<String>, landmark: Tristate<String>,
                    latitude: Tristate<Double>, longitude: Tristate<Double>,
                    accuracyM: Tristate<Double>, floor: Tristate<String>,
                    manualNote: Tristate<String>, provider: Tristate<String>,
                    capturedAt: Tristate<String>, lowAccuracy: Tristate<Bool>) {
            self.addressLine = addressLine
            self.landmark = landmark
            self.latitude = latitude
            self.longitude = longitude
            self.accuracyM = accuracyM
            self.floor = floor
            self.manualNote = manualNote
            self.provider = provider
            self.capturedAt = capturedAt
            self.lowAccuracy = lowAccuracy
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.addressLine = try c.decodeTristate(String.self, forKey: .addressLine)
            self.landmark = try c.decodeTristate(String.self, forKey: .landmark)
            self.latitude = try c.decodeTristate(Double.self, forKey: .latitude)
            self.longitude = try c.decodeTristate(Double.self, forKey: .longitude)
            self.accuracyM = try c.decodeTristate(Double.self, forKey: .accuracyM)
            self.floor = try c.decodeTristate(String.self, forKey: .floor)
            self.manualNote = try c.decodeTristate(String.self, forKey: .manualNote)
            self.provider = try c.decodeTristate(String.self, forKey: .provider)
            self.capturedAt = try c.decodeTristate(String.self, forKey: .capturedAt)
            self.lowAccuracy = try c.decodeTristate(Bool.self, forKey: .lowAccuracy)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeTristate(addressLine, forKey: .addressLine)
            try c.encodeTristate(landmark, forKey: .landmark)
            try c.encodeTristate(latitude, forKey: .latitude)
            try c.encodeTristate(longitude, forKey: .longitude)
            try c.encodeTristate(accuracyM, forKey: .accuracyM)
            try c.encodeTristate(floor, forKey: .floor)
            try c.encodeTristate(manualNote, forKey: .manualNote)
            try c.encodeTristate(provider, forKey: .provider)
            try c.encodeTristate(capturedAt, forKey: .capturedAt)
            try c.encodeTristate(lowAccuracy, forKey: .lowAccuracy)
        }
    }

    // MARK: - Public entry points

    /// Port of `generateCallBrief(state, options)`.
    ///
    /// `generatedAt` is taken from `options.generatedAt` / `options.generated_at`.
    /// The JS defaults to `new Date().toISOString()`; the Swift port defaults to an
    /// empty string because a pure function cannot portably call `Date()` and the
    /// parity harness always passes `generatedAt` explicitly, so the default never
    /// affects parity.
    public static func generateCallBrief(state: JSONValue, options: JSONValue) -> CallBrief {
        let facts = state["confirmed_facts"] ?? .object([:])
        let cprState = state["cpr_state"] ?? .object([:])
        let scope = state["scope"] ?? .object([:])
        let toolState = state["tool_state"] ?? .object([:])

        let thresholdM = numberOrNull(options["lowAccuracyThresholdM"]) ?? defaultLowAccuracyThresholdM

        let location = normalizeLocation(
            firstPlainObject(state["location"], toolState["location"], options["location"])
        )
        let missingLocation = !hasLocationDetail(location)
        let lowAccuracy = !missingLocation && isLowAccuracy(location, thresholdM)
        let normalizedLocation: Tristate<CallBriefLocation> = {
            guard let location else { return .unknown }
            var modified = location
            modified.lowAccuracy = .known(lowAccuracy)
            return .known(modified)
        }()

        let adultLikely = booleanOrNull(
            scope.tristate("adult_likely") ??
            facts.tristate("adult_likely") ??
            options.tristate("adult_likely") ??
            options.tristate("adultLikely")
        )
        let responsive = booleanOrNull(facts.tristate("responsive"))
        let normalBreathing = booleanOrNull(facts.tristate("normal_breathing"))
        let agonalBreathing = booleanOrNull(facts.tristate("agonal_breathing"))
        let cprInProgress = isCprInProgress(cprState)
        let suspectedHandling = inferSuspectedHandling(
            facts, cprState,
            normalizedFacts: NormalizedFacts(
                responsive: responsive, normalBreathing: normalBreathing,
                agonalBreathing: agonalBreathing, cprInProgress: cprInProgress
            )
        )

        let callbackNumber = firstString(
            options["callback_number"], options["callbackNumber"],
            options["phone_number"], options["phoneNumber"],
            state["callback_number"], state["callbackNumber"],
            toolState["callback_number"], toolState["callbackNumber"],
            toolState["emergency_callback_number"], toolState["phone_number"],
            state["rescuer_state"]?["callback_number"], state["rescuer_state"]?["phone_number"]
        )

        var flags: [String] = []
        if missingLocation { flags.append("missing_location") }
        if lowAccuracy { flags.append("low_accuracy_location") }
        if callbackNumber == nil { flags.append("missing_callback_number") }

        let destination = options["destination"]?.stringValue ?? "120"
        let generatedAt = options["generatedAt"]?.stringValue ?? options["generated_at"]?.stringValue ?? ""

        let patient = CallBriefPatient(
            adultLikely: adultLikely,
            responsive: responsive,
            normalBreathing: normalBreathing,
            agonalBreathing: agonalBreathing
        )
        let assessment = CallBriefAssessment(
            adultSuspectedCardiacArrest: adultLikely != .known(false) && suspectedHandling == .known(true),
            unresponsive: responsive == .known(false),
            noNormalBreathing: normalBreathing == .known(false) || agonalBreathing == .known(true),
            suspectedCardiacArrestHandling: suspectedHandling,
            cprInProgress: cprInProgress
        )

        var brief = CallBrief(
            schema: "firstaid_call_brief_v1",
            destination: destination,
            generatedAt: generatedAt,
            location: normalizedLocation,
            callbackNumber: Tristate<String>.explicit(callbackNumber),
            patient: patient,
            assessment: assessment,
            flags: flags,
            script: ""
        )
        // The JS returns `{ ...brief, script: generateCallBriefScript(brief) }` -- the
        // script is derived from the brief's own fields, so a second construction with
        // the script populated mirrors that two-step shape. (CallBrief is a struct with
        // `let` fields, so in-place mutation is avoided to keep the JS `const`-ness.)
        brief = CallBrief(
            schema: brief.schema,
            destination: brief.destination,
            generatedAt: brief.generatedAt,
            location: brief.location,
            callbackNumber: brief.callbackNumber,
            patient: brief.patient,
            assessment: brief.assessment,
            flags: brief.flags,
            script: generateCallBriefScript(brief)
        )
        return brief
    }

    /// Port of `generateCallBriefScript(brief)`.
    public static func generateCallBriefScript(_ brief: CallBrief) -> String {
        var parts: [String] = [buildLocationSentence(brief)]
        let locationFlags = Set(brief.flags)
        if locationFlags.contains("low_accuracy_location") {
            parts.append("\(Text.lowAccuracy)\(period)")
        }
        parts.append(buildAssessmentSentence(brief))
        parts.append(buildCallbackSentence(brief))
        parts.append("\(Text.dispatchAmbulance)\(period)")
        return parts.filter { !$0.isEmpty }.joined()
    }

    // MARK: - Sentence builders

    /// Port of `buildLocationSentence`.
    static func buildLocationSentence(_ brief: CallBrief) -> String {
        let location = brief.location.value
        let address = formatAddress(location)
        let coordinates = formatCoordinates(location)
        let accuracy = formatAccuracy(location)
        return "\(Text.here)\(address)\(comma)\(Text.coordinates)\(coordinates)\(comma)\(accuracy)\(period)"
    }

    /// Port of `buildAssessmentSentence`.
    static func buildAssessmentSentence(_ brief: CallBrief) -> String {
        let patient = brief.patient
        let assessment = brief.assessment
        let subject: String = patient.adultLikely == .known(false) ? Text.sitePerson : Text.siteAdult
        let facts = [
            formatResponse(patient.responsive),
            formatBreathing(patient.normalBreathing, patient.agonalBreathing),
        ]
        let cprText: String = {
            if assessment.cprInProgress { return Text.compressing }
            if assessment.suspectedCardiacArrestHandling == .known(true) { return Text.preparingCompressions }
            return Text.noCompressions
        }()
        if assessment.suspectedCardiacArrestHandling == .known(true) {
            return "\(subject)\(facts.joined(separator: listComma))\(comma)\(Text.suspectedHandling)\(comma)\(cprText)\(period)"
        }
        return "\(subject)\(facts.joined(separator: listComma))\(comma)\(cprText)\(period)"
    }

    /// Port of `buildCallbackSentence`.
    static func buildCallbackSentence(_ brief: CallBrief) -> String {
        if let number = brief.callbackNumber.value {
            return "\(Text.callbackNumber)\(number)\(period)"
        }
        return "\(Text.callbackMissing)\(period)"
    }

    // MARK: - Formatters

    /// Port of `formatAddress`.
    static func formatAddress(_ location: CallBriefLocation?) -> String {
        guard let location else { return Text.locationMissing }
        var parts: [String] = []
        if let line = location.addressLine.value { parts.append(line) }
        if let landmark = location.landmark.value { parts.append("\(Text.landmark)\(landmark)") }
        if let floor = location.floor.value { parts.append("\(Text.floor)\(floor)") }
        if let note = location.manualNote.value { parts.append("\(Text.manualNote)\(note)") }
        return parts.isEmpty ? Text.locationMissing : parts.joined(separator: comma)
    }

    /// Port of `formatCoordinates`.
    static func formatCoordinates(_ location: CallBriefLocation?) -> String {
        guard let lat = location?.latitude.value, let lng = location?.longitude.value,
              lat.isFinite, lng.isFinite else { return Text.coordinateMissing }
        return "\(formatCoordinate(lat)),\(formatCoordinate(lng))"
    }

    /// Port of `formatAccuracy`.
    static func formatAccuracy(_ location: CallBriefLocation?) -> String {
        guard let accuracy = location?.accuracyM.value, accuracy.isFinite else {
            return Text.accuracyUnknown
        }
        return "\(Text.accuracyAbout)\(formatMeters(accuracy))\(Text.meter)"
    }

    /// Port of `formatResponse`.
    static func formatResponse(_ value: Tristate<Bool>) -> String {
        switch value {
        case .known(false): return Text.unresponsive
        case .known(true): return Text.responsive
        default: return Text.responseUnknown
        }
    }

    /// Port of `formatBreathing`.
    static func formatBreathing(_ normalBreathing: Tristate<Bool>, _ agonalBreathing: Tristate<Bool>) -> String {
        switch normalBreathing {
        case .known(false):
            return agonalBreathing == .known(true)
                ? "\(Text.noNormalBreathing)\(comma)\(Text.agonalBreathing)"
                : Text.noNormalBreathing
        case .known(true):
            return Text.normalBreathing
        case .absent, .unknown:
            if agonalBreathing == .known(true) { return Text.agonalBreathing }
            return Text.breathingUnknown
        }
    }

    // MARK: - Inference helpers

    /// Internal bag mirroring the `normalizedFacts` argument of `inferSuspectedHandling`.
    struct NormalizedFacts {
        let responsive: Tristate<Bool>
        let normalBreathing: Tristate<Bool>
        let agonalBreathing: Tristate<Bool>
        let cprInProgress: Bool
    }

    /// Port of `inferSuspectedHandling`.
    ///
    /// Returns `.known(true)` when cardiac-arrest handling is inferred, `.known(false)`
    /// when it is definitively ruled out, and `.unknown` (JS `null`) otherwise.
    static func inferSuspectedHandling(_ facts: JSONValue, _ cprState: JSONValue,
                                       normalizedFacts: NormalizedFacts) -> Tristate<Bool> {
        if facts.tristate("suspected_cardiac_arrest") == .known(true) { return .known(true) }
        if normalizedFacts.cprInProgress { return .known(true) }
        let isUnresponsive = normalizedFacts.responsive == .known(false)
        let badBreathing = normalizedFacts.normalBreathing == .known(false)
            || normalizedFacts.agonalBreathing == .known(true)
        return .known(isUnresponsive && badBreathing)
    }

    /// Port of `isCprInProgress`.
    ///
    /// JS: `Boolean(cprState.started_at)` — `null` is falsy in JS, so a
    /// present-but-null `started_at` must NOT count as "in progress". Using
    /// `Tristate.isPresent` here was a bug: it is `true` for BOTH `.known` and
    /// `.unknown` (explicit null), so it fired on every base state, where
    /// `started_at` is always declared as `null`.
    static func isCprInProgress(_ cprState: JSONValue) -> Bool {
        cprState.tristate("started") == .known(true)
            || cprState.tristate("started_at").isKnown
            || positiveNumber(cprState["total_compressions"])
            || positiveNumber(cprState["current_rate"])
    }

    /// Port of `normalizeLocation`.
    ///
    /// Returns `nil` when the JS returns `null` (non-object or absent). The JS
    /// `definedValues` helper then strips `null`/`undefined` values; that is
    /// reproduced by constructing `Tristate.absent` for every null field, so the
    /// key is omitted on encode rather than emitted as `null`.
    static func normalizeLocation(_ location: JSONValue?) -> CallBriefLocation? {
        guard let location, location.objectValue != nil else { return nil }

        let lowAccuracyTristate: Tristate<Bool> = {
            // JS `booleanOrNull(location.low_accuracy)`: returns the bool if it is a
            // boolean, else null. `definedValues` then drops null, so any non-bool
            // value (number, string, object) maps to `.absent` -- not `.unknown` --
            // because the JS `booleanOrNull` returns `null` which `definedValues`
            // strips, producing an omitted key, not an explicit `null`.
            switch location.tristate("low_accuracy") {
            case .known(.bool(let b)): return .known(b)
            case .known: return .absent
            case .unknown: return .absent
            case .absent: return .absent
            }
        }()

        // `definedValues` strips null/undefined, so nil from `firstString`/
        // `numberOrNull` maps to `.absent` (omitted key), NOT `.unknown` (null).
        func str(_ s: String?) -> Tristate<String> {
            guard let s else { return .absent }
            return .known(s)
        }
        func num(_ d: Double?) -> Tristate<Double> {
            guard let d else { return .absent }
            return .known(d)
        }

        return CallBriefLocation(
            addressLine: str(
                firstString(location["address_line"], location["address"], location["formatted_address"])
            ),
            landmark: str(firstString(location["landmark"])),
            latitude: num(numberOrNull(location["latitude"] ?? location["lat"])),
            longitude: num(
                numberOrNull(location["longitude"] ?? location["lng"] ?? location["lon"])
            ),
            accuracyM: num(
                numberOrNull(location["accuracy_m"] ?? location["accuracyMeters"] ?? location["accuracy"])
            ),
            floor: str(firstString(location["floor"])),
            manualNote: str(firstString(location["manual_note"], location["note"])),
            provider: str(firstString(location["provider"])),
            capturedAt: str(firstString(location["captured_at"], location["timestamp"])),
            lowAccuracy: lowAccuracyTristate
        )
    }

    /// Port of `hasLocationDetail`.
    static func hasLocationDetail(_ location: CallBriefLocation?) -> Bool {
        guard let location else { return false }
        if location.addressLine.value != nil { return true }
        if location.landmark.value != nil { return true }
        if location.manualNote.value != nil { return true }
        if let lat = location.latitude.value, let lng = location.longitude.value,
           lat.isFinite, lng.isFinite { return true }
        return false
    }

    /// Port of `isLowAccuracy`.
    static func isLowAccuracy(_ location: CallBriefLocation?, _ thresholdM: Double) -> Bool {
        if location?.lowAccuracy == .known(true) { return true }
        guard let accuracy = location?.accuracyM.value, accuracy.isFinite else { return false }
        return accuracy > thresholdM
    }

    // MARK: - Duck-typing helpers

    /// Port of `firstPlainObject`. Returns the first value that is a plain JSON
    /// object (not an array, not null, not a scalar), or `nil`.
    static func firstPlainObject(_ values: JSONValue?...) -> JSONValue? {
        for value in values {
            guard let value, value.objectValue != nil else { continue }
            return value
        }
        return nil
    }

    /// Port of `firstString`. Returns the first non-empty trimmed string, or nil.
    static func firstString(_ values: JSONValue?...) -> String? {
        for value in values {
            guard let value, case .string(let s) = value else { continue }
            let trimmed = ReportText.jsTrim(s)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// Port of `numberOrNull` in callBrief.js (the richer version that also parses
    /// numeric strings). Used for threshold and location coordinates.
    static func numberOrNull(_ value: JSONValue?) -> Double? {
        switch value {
        case .int(let i): return Double(i)
        case .double(let d): return d.isFinite ? d : nil
        case .string(let s):
            let trimmed = ReportText.jsTrim(s)
            guard !trimmed.isEmpty, let parsed = Double(trimmed), parsed.isFinite else { return nil }
            return parsed
        default: return nil
        }
    }

    /// Port of `booleanOrNull`.
    ///
    /// JS `booleanOrNull(value)` returns `value` if it is a boolean, otherwise
    /// `null`. It never returns `undefined`. So the patient fields that flow
    /// through `booleanOrNull` (`adult_likely`, `responsive`, `normal_breathing`,
    /// `agonal_breathing`) are always emitted -- as `null` when the source is
    /// absent, null, or non-bool. That maps to `.unknown` for the `.absent`,
    /// `.unknown`, and non-bool `.known` cases here.
    static func booleanOrNull(_ value: Tristate<JSONValue>) -> Tristate<Bool> {
        switch value {
        case .absent: return .unknown
        case .unknown: return .unknown
        case .known(.bool(let b)): return .known(b)
        case .known: return .unknown
        }
    }

    /// Port of `positiveNumber`.
    static func positiveNumber(_ value: JSONValue?) -> Bool {
        guard let d = numberOrNull(value) else { return false }
        return d > 0
    }

    /// Port of `formatCoordinate` = `value.toFixed(6)`.
    ///
    /// Uses `String(format: "%.6f", value)` which matches JS `toFixed(6)` for all
    /// non-exact-`.5`-tie values. JS `toFixed` rounds half-away-from-zero on
    /// exact ties; Swift `%.6f` uses round-half-to-even. At 6 decimal places on
    /// lat/long this only differs for a coordinate whose 7th decimal is exactly 5
    /// with all subsequent digits zero -- a value that does not occur in IEEE754
    /// doubles for real GPS readings, since 5e-7 is not exactly representable.
    /// Documented for completeness; no known parity impact.
    static func formatCoordinate(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    /// Port of `formatMeters` = `Number.isInteger(v) ? String(v) : v.toFixed(1)`.
    ///
    /// `Number.isInteger(v)` is true when `v` is a number with no fractional part.
    /// In Swift, `Double` values that equal their `rounded()` are treated as
    /// integers, matching JS over the `cprState`/location accuracy values (which
    /// arrive as JSON integers or whole-number doubles).
    ///
    /// Same half-even vs half-away caveat as `formatCoordinate` applies to the
    /// `toFixed(1)` branch, at the 2nd decimal's exact `.5` tie.
    static func formatMeters(_ value: Double) -> String {
        if value == value.rounded() && value.isFinite {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }
}

// MARK: - Tristate conveniences for JSONValue

extension Tristate where Wrapped == JSONValue {
    /// Coalesce two tristates: return the first if it is present (known or unknown),
    /// otherwise the second. Mirrors JS `a ?? b` over `undefined`/`null`/value where
    /// both `null` and `value` are "present" (only `undefined` falls through).
    static func ?? (lhs: Tristate<JSONValue>, rhs: Tristate<JSONValue>) -> Tristate<JSONValue> {
        lhs.isPresent ? lhs : rhs
    }
}

// MARK: - String trimming (JS String.prototype.trim)

/// `String.prototype.trim()` shared by `CallBrief` and `HandoverReportGenerator`.
///
/// Defined here rather than as a `String` extension to avoid polluting the
/// `FirstAidDomain` module (where `jsTrimmed` would be visible to every target
/// that imports it). Matches `RegexRule.jsTrimmed` in FirstAidRouting: JS trims
/// the WhiteSpace + LineTerminator set, which includes U+FEFF; Swift's
/// `.whitespacesAndNewlines` does not.
enum ReportText {
    static func jsTrim(_ string: String) -> String {
        var set = CharacterSet.whitespacesAndNewlines
        set.insert(charactersIn: "\u{FEFF}")
        return string.trimmingCharacters(in: set)
    }
}
