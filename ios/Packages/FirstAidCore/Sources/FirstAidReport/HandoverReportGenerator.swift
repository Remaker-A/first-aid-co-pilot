import Foundation
import FirstAidDomain

/// Port of `src/report/handoverReportGenerator.js`.
///
/// Produces the structured handover JSON and the Chinese handover text that gets
/// handed to arriving EMS. Byte-parity with the Node reference implementation is
/// a medical-safety property: the text is read by a human dispatcher and the JSON
/// is consumed by the parity harness.
///
/// Like `CallBrief`, this port duck-types over `JSONValue` rather than accepting
/// a typed `SessionState`, so the parity harness can feed identical JSON to both
/// implementations.
public enum HandoverReportGenerator {

    // MARK: - Output types

    /// The combined handover result: `{ text, json }`.
    public struct HandoverReport: Codable, Equatable, Sendable {
        public let text: String
        public let json: HandoverJson

        public init(text: String, json: HandoverJson) {
            self.text = text
            self.json = json
        }
    }

    /// The structured handover, schema `firstaid_handover_report_v1`.
    public struct HandoverJson: Codable, Equatable, Sendable {
        public let schema: String
        public let sessionId: String
        public let patientId: String
        public let generatedAt: String
        public let initialAssessmentTime: Tristate<String>
        public let cprStartedAt: Tristate<String>
        public let currentStage: Tristate<String>
        public let location: Tristate<CallBrief.CallBriefLocation>
        public let callBrief: CallBrief.CallBrief
        public let symptoms: HandoverSymptoms
        public let cpr: HandoverCpr
        public let aed: HandoverAed
        public let rescuer: HandoverRescuer
        public let tools: HandoverTools
        public let timeline: [HandoverTimelineEntry]

        enum CodingKeys: String, CodingKey {
            case schema
            case sessionId = "session_id"
            case patientId = "patient_id"
            case generatedAt = "generated_at"
            case initialAssessmentTime = "initial_assessment_time"
            case cprStartedAt = "cpr_started_at"
            case currentStage = "current_stage"
            case location
            case callBrief = "call_brief"
            case symptoms
            case cpr
            case aed
            case rescuer
            case tools
            case timeline
        }

        public init(schema: String, sessionId: String, patientId: String,
                    generatedAt: String, initialAssessmentTime: Tristate<String>,
                    cprStartedAt: Tristate<String>, currentStage: Tristate<String>,
                    location: Tristate<CallBrief.CallBriefLocation>,
                    callBrief: CallBrief.CallBrief, symptoms: HandoverSymptoms,
                    cpr: HandoverCpr, aed: HandoverAed, rescuer: HandoverRescuer,
                    tools: HandoverTools, timeline: [HandoverTimelineEntry]) {
            self.schema = schema
            self.sessionId = sessionId
            self.patientId = patientId
            self.generatedAt = generatedAt
            self.initialAssessmentTime = initialAssessmentTime
            self.cprStartedAt = cprStartedAt
            self.currentStage = currentStage
            self.location = location
            self.callBrief = callBrief
            self.symptoms = symptoms
            self.cpr = cpr
            self.aed = aed
            self.rescuer = rescuer
            self.tools = tools
            self.timeline = timeline
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.schema = try c.decode(String.self, forKey: .schema)
            self.sessionId = try c.decode(String.self, forKey: .sessionId)
            self.patientId = try c.decode(String.self, forKey: .patientId)
            self.generatedAt = try c.decode(String.self, forKey: .generatedAt)
            self.initialAssessmentTime = try c.decodeTristate(String.self, forKey: .initialAssessmentTime)
            self.cprStartedAt = try c.decodeTristate(String.self, forKey: .cprStartedAt)
            self.currentStage = try c.decodeTristate(String.self, forKey: .currentStage)
            self.location = try c.decodeTristate(CallBrief.CallBriefLocation.self, forKey: .location)
            self.callBrief = try c.decode(CallBrief.CallBrief.self, forKey: .callBrief)
            self.symptoms = try c.decode(HandoverSymptoms.self, forKey: .symptoms)
            self.cpr = try c.decode(HandoverCpr.self, forKey: .cpr)
            self.aed = try c.decode(HandoverAed.self, forKey: .aed)
            self.rescuer = try c.decode(HandoverRescuer.self, forKey: .rescuer)
            self.tools = try c.decode(HandoverTools.self, forKey: .tools)
            self.timeline = try c.decodeIfPresent([HandoverTimelineEntry].self, forKey: .timeline) ?? []
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(schema, forKey: .schema)
            try c.encode(sessionId, forKey: .sessionId)
            try c.encode(patientId, forKey: .patientId)
            try c.encode(generatedAt, forKey: .generatedAt)
            try c.encodeTristate(initialAssessmentTime, forKey: .initialAssessmentTime)
            try c.encodeTristate(cprStartedAt, forKey: .cprStartedAt)
            try c.encodeTristate(currentStage, forKey: .currentStage)
            try c.encodeTristate(location, forKey: .location)
            try c.encode(callBrief, forKey: .callBrief)
            try c.encode(symptoms, forKey: .symptoms)
            try c.encode(cpr, forKey: .cpr)
            try c.encode(aed, forKey: .aed)
            try c.encode(rescuer, forKey: .rescuer)
            try c.encode(tools, forKey: .tools)
            try c.encode(timeline, forKey: .timeline)
        }
    }

    /// The `symptoms` sub-object.
    public struct HandoverSymptoms: Codable, Equatable, Sendable {
        public let responsive: Tristate<Bool>
        public let normalBreathing: Tristate<Bool>
        public let agonalBreathing: Tristate<Bool>
        public let suspectedCardiacArrest: Tristate<Bool>
        public let summary: String

        enum CodingKeys: String, CodingKey {
            case responsive
            case normalBreathing = "normal_breathing"
            case agonalBreathing = "agonal_breathing"
            case suspectedCardiacArrest = "suspected_cardiac_arrest"
            case summary
        }

        public init(responsive: Tristate<Bool>, normalBreathing: Tristate<Bool>,
                    agonalBreathing: Tristate<Bool>,
                    suspectedCardiacArrest: Tristate<Bool>, summary: String) {
            self.responsive = responsive
            self.normalBreathing = normalBreathing
            self.agonalBreathing = agonalBreathing
            self.suspectedCardiacArrest = suspectedCardiacArrest
            self.summary = summary
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.responsive = try c.decodeTristate(Bool.self, forKey: .responsive)
            self.normalBreathing = try c.decodeTristate(Bool.self, forKey: .normalBreathing)
            self.agonalBreathing = try c.decodeTristate(Bool.self, forKey: .agonalBreathing)
            self.suspectedCardiacArrest = try c.decodeTristate(Bool.self, forKey: .suspectedCardiacArrest)
            self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeTristate(responsive, forKey: .responsive)
            try c.encodeTristate(normalBreathing, forKey: .normalBreathing)
            try c.encodeTristate(agonalBreathing, forKey: .agonalBreathing)
            try c.encodeTristate(suspectedCardiacArrest, forKey: .suspectedCardiacArrest)
            try c.encode(summary, forKey: .summary)
        }
    }

    /// The `cpr` sub-object.
    public struct HandoverCpr: Codable, Equatable, Sendable {
        public let totalCompressions: Tristate<Int>
        public let currentRate: Tristate<Int>
        public let averageRate: Tristate<Int>
        public let qualityScore: Tristate<Int>
        public let interruptions: [HandoverInterruption]
        public let corrections: [HandoverCorrection]

        enum CodingKeys: String, CodingKey {
            case totalCompressions = "total_compressions"
            case currentRate = "current_rate"
            case averageRate = "average_rate"
            case qualityScore = "quality_score"
            case interruptions
            case corrections
        }

        public init(totalCompressions: Tristate<Int>, currentRate: Tristate<Int>,
                    averageRate: Tristate<Int>, qualityScore: Tristate<Int>,
                    interruptions: [HandoverInterruption],
                    corrections: [HandoverCorrection]) {
            self.totalCompressions = totalCompressions
            self.currentRate = currentRate
            self.averageRate = averageRate
            self.qualityScore = qualityScore
            self.interruptions = interruptions
            self.corrections = corrections
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.totalCompressions = try c.decodeTristate(Int.self, forKey: .totalCompressions)
            self.currentRate = try c.decodeTristate(Int.self, forKey: .currentRate)
            self.averageRate = try c.decodeTristate(Int.self, forKey: .averageRate)
            self.qualityScore = try c.decodeTristate(Int.self, forKey: .qualityScore)
            self.interruptions = try c.decodeIfPresent([HandoverInterruption].self, forKey: .interruptions) ?? []
            self.corrections = try c.decodeIfPresent([HandoverCorrection].self, forKey: .corrections) ?? []
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeTristate(totalCompressions, forKey: .totalCompressions)
            try c.encodeTristate(currentRate, forKey: .currentRate)
            try c.encodeTristate(averageRate, forKey: .averageRate)
            try c.encodeTristate(qualityScore, forKey: .qualityScore)
            try c.encode(interruptions, forKey: .interruptions)
            try c.encode(corrections, forKey: .corrections)
        }
    }

    public struct HandoverInterruption: Codable, Equatable, Sendable {
        public let time: Tristate<String>
        public let seconds: Tristate<Int>
        public let detail: String

        enum CodingKeys: String, CodingKey {
            case time
            case seconds
            case detail
        }

        public init(time: Tristate<String>, seconds: Tristate<Int>, detail: String) {
            self.time = time
            self.seconds = seconds
            self.detail = detail
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.time = try c.decodeTristate(String.self, forKey: .time)
            // JS writes `seconds: null` for log-event interruptions, a number otherwise.
            self.seconds = try c.decodeTristate(Int.self, forKey: .seconds)
            self.detail = try c.decode(String.self, forKey: .detail)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeTristate(time, forKey: .time)
            try c.encodeTristate(seconds, forKey: .seconds)
            try c.encode(detail, forKey: .detail)
        }
    }

    public struct HandoverCorrection: Codable, Equatable, Sendable {
        public let time: Tristate<String>
        public let type: String
        public let detail: String

        enum CodingKeys: String, CodingKey {
            case time
            case type
            case detail
        }

        public init(time: Tristate<String>, type: String, detail: String) {
            self.time = time
            self.type = type
            self.detail = detail
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.time = try c.decodeTristate(String.self, forKey: .time)
            self.type = try c.decode(String.self, forKey: .type)
            self.detail = try c.decode(String.self, forKey: .detail)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeTristate(time, forKey: .time)
            try c.encode(type, forKey: .type)
            try c.encode(detail, forKey: .detail)
        }
    }

    public struct HandoverAed: Codable, Equatable, Sendable {
        public let status: String

        enum CodingKeys: String, CodingKey { case status }

        public init(status: String) { self.status = status }
        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            // The JS `aed` object is `{ status: ... }`; decode through the keyed shape.
            let keyed = try decoder.container(keyedBy: CodingKeys.self)
            self.status = try keyed.decode(String.self, forKey: .status)
            _ = c
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(status, forKey: .status)
        }
    }

    public struct HandoverRescuer: Codable, Equatable, Sendable {
        public let fatigueLevel: Tristate<String>
        public let emotion: Tristate<String>

        enum CodingKeys: String, CodingKey {
            case fatigueLevel = "fatigue_level"
            case emotion
        }

        public init(fatigueLevel: Tristate<String>, emotion: Tristate<String>) {
            self.fatigueLevel = fatigueLevel
            self.emotion = emotion
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.fatigueLevel = try c.decodeTristate(String.self, forKey: .fatigueLevel)
            self.emotion = try c.decodeTristate(String.self, forKey: .emotion)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeTristate(fatigueLevel, forKey: .fatigueLevel)
            try c.encodeTristate(emotion, forKey: .emotion)
        }
    }

    public struct HandoverTools: Codable, Equatable, Sendable {
        public let emergencyCallStatus: Tristate<String>
        public let gpsAttached: Tristate<Bool>
        public let recordingStatus: Tristate<String>
        public let videoRecord: String

        enum CodingKeys: String, CodingKey {
            case emergencyCallStatus = "emergency_call_status"
            case gpsAttached = "gps_attached"
            case recordingStatus = "recording_status"
            case videoRecord = "video_record"
        }

        public init(emergencyCallStatus: Tristate<String>, gpsAttached: Tristate<Bool>,
                    recordingStatus: Tristate<String>, videoRecord: String) {
            self.emergencyCallStatus = emergencyCallStatus
            self.gpsAttached = gpsAttached
            self.recordingStatus = recordingStatus
            self.videoRecord = videoRecord
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.emergencyCallStatus = try c.decodeTristate(String.self, forKey: .emergencyCallStatus)
            self.gpsAttached = try c.decodeTristate(Bool.self, forKey: .gpsAttached)
            self.recordingStatus = try c.decodeTristate(String.self, forKey: .recordingStatus)
            self.videoRecord = try c.decodeIfPresent(String.self, forKey: .videoRecord) ?? ""
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeTristate(emergencyCallStatus, forKey: .emergencyCallStatus)
            try c.encodeTristate(gpsAttached, forKey: .gpsAttached)
            try c.encodeTristate(recordingStatus, forKey: .recordingStatus)
            try c.encode(videoRecord, forKey: .videoRecord)
        }
    }

    public struct HandoverTimelineEntry: Codable, Equatable, Sendable {
        public let time: Tristate<String>
        public let category: Tristate<String>
        public let stage: Tristate<String>
        public let type: Tristate<String>
        public let detail: Tristate<String>

        enum CodingKeys: String, CodingKey {
            case time, category, stage, type, detail
        }

        public init(time: Tristate<String>, category: Tristate<String>, stage: Tristate<String>,
                    type: Tristate<String>, detail: Tristate<String>) {
            self.time = time
            self.category = category
            self.stage = stage
            self.type = type
            self.detail = detail
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.time = try c.decodeTristate(String.self, forKey: .time)
            self.category = try c.decodeTristate(String.self, forKey: .category)
            self.stage = try c.decodeTristate(String.self, forKey: .stage)
            self.type = try c.decodeTristate(String.self, forKey: .type)
            self.detail = try c.decodeTristate(String.self, forKey: .detail)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeTristate(time, forKey: .time)
            try c.encodeTristate(category, forKey: .category)
            try c.encodeTristate(stage, forKey: .stage)
            try c.encodeTristate(type, forKey: .type)
            try c.encodeTristate(detail, forKey: .detail)
        }
    }

    // MARK: - Text constants

    private enum Text {
        static let reportTitle = "交接报告"
        static let patientIdLabel = "患者ID："
        static let sessionLabel = "会话ID："
        static let initialAssessmentLabel = "初判时间："
        static let locationLabel = "位置："
        static let callBriefLabel = "120 播报摘要："
        static let symptomsLabel = "症状："
        static let cprStartLabel = "CPR 开始："
        static let compressionsLabel = "累计按压："
        static let avgRateLabel = "平均频率："
        static let qualityLabel = "质量评分："
        static let interruptionsLabel = "中断事件："
        static let correctionsLabel = "纠错事件："
        static let aedLabel = "AED："
        static let rescuerLabel = "施救者状态："
        static let videoLabel = "视频记录："

        static let anonymous = "匿名"
        static let unknown = "未知"
        static let noFullDiagnosis = "暂无完整判断"
        static let notGenerated = "未生成"
        static let noRecord = "未记录"
        static let breathingUncertain = "呼吸不确定"
        static let unresponsive = "无反应"
        static let responsive = "有反应"
        static let noNormalBreathing = "无正常呼吸"
        static let normalBreathing = "有正常呼吸"
        static let agonalBreathing = "可能喘息样呼吸"
        static let suspectedHandling = "按疑似心脏骤停处理"
        static let aedEventPresent = "现场有 AED 事件"
        static let videoSharedConfirmed = "已获用户确认并分享"
        static let videoLocalSaved = "已本地保存，等待用户确认分享"
        static let locationMissing = "位置未获取"
        static let lowAccuracy = "定位可能不精确"
        static let landmark = "地标"
        static let floor = "楼层"
        static let manualNote = "现场备注"
        static let coordinates = "坐标"
        static let accuracyAbout = "定位精度约"
        static let meter = "米"
        static let secondsUnit = "秒"
        static let perMin = "/min"
        static let per100 = "/100"
        static let countUnit = "次"

        static let comma = "，"
        static let semicolon = "；"
    }

    // MARK: - Public entry points

    /// Port of `generateHandoverReport(logInput, state, options)`.
    public static func generateHandoverReport(
        logInput: JSONValue, state: JSONValue, options: JSONValue
    ) -> HandoverReport {
        let entries = normalizeEntries(logInput)
        let json = generateHandoverJson(entries: entries, state: state, options: options)
        let text = generateHandoverText(report: json)
        return HandoverReport(text: text, json: json)
    }

    /// Port of `generateHandoverJson(entries, state, options)`.
    public static func generateHandoverJson(
        entries: [JSONValue], state: JSONValue, options: JSONValue
    ) -> HandoverJson {
        let facts = state["confirmed_facts"] ?? .object([:])
        let cprState = state["cpr_state"] ?? .object([:])
        let toolState = state["tool_state"] ?? .object([:])
        let generatedAt = options["generatedAt"]?.stringValue ?? ""
        var callBriefOptions = options
        if case .object(var dict) = callBriefOptions {
            dict["generatedAt"] = .string(generatedAt)
            callBriefOptions = .object(dict)
        }
        let callBrief = CallBrief.generateCallBrief(state: state, options: callBriefOptions)
        let qualitySamples = collectQualitySamples(entries)
        let hasClinicalProjection = entries.contains {
            $0["payload"]?["clinical_event"] != nil
        }
        let interruptions = collectInterruptions(entries)
        let corrections = collectCorrections(entries)
        let aedStatus = detectAedStatus(entries: entries, state: state)
        let videoStatus = detectVideoStatus(toolState)

        let sessionId = state["session_id"]?.stringValue
            ?? inferSessionId(entries)
            ?? "sess_unknown"
        let patientId = options["patientId"]?.stringValue ?? "anonymous"

        let totalCompressions: Tristate<Int> = {
            if let v = intOrNull(cprState["total_compressions"]),
               !(hasClinicalProjection && v == 0) {
                return .known(v)
            }
            if let v = estimateCompressions(entries) { return .known(v) }
            return .unknown
        }()
        let currentRate: Tristate<Int> = {
            if let v = intOrNull(cprState["current_rate"]) { return .known(v) }
            // The ordinary in-memory logger intentionally mirrors JS and does
            // not infer `current_rate` from history. A persisted clinical
            // projection is different: it has no raw frame to return to, so its
            // last retained quality sample is the best handover-safe value.
            if hasClinicalProjection, let v = qualitySamples.last?.rate { return .known(v) }
            return .unknown
        }()
        let averageRate: Tristate<Int> = {
            if let v = intOrNull(cprState["average_rate"]) { return .known(v) }
            if let v = averageNumber(qualitySamples.map { $0.rate }) { return .known(v) }
            return .unknown
        }()
        let qualityScore: Tristate<Int> = {
            if let v = intOrNull(cprState["quality_score"]) { return .known(v) }
            if let v = averageNumber(qualitySamples.map { $0.score }) { return .known(v) }
            return .unknown
        }()

        let fatigueLevel: Tristate<String> = {
            if let s = state["rescuer_state"]?["fatigue_level"]?.stringValue, !s.isEmpty {
                return .known(s)
            }
            if let s = inferLastRescuerField(entries, field: "fatigue_level"), !s.isEmpty {
                return .known(s)
            }
            return .unknown
        }()
        let emotion: Tristate<String> = {
            if let s = state["rescuer_state"]?["emotion"]?.stringValue, !s.isEmpty {
                return .known(s)
            }
            if let s = inferLastRescuerField(entries, field: "emotion"), !s.isEmpty {
                return .known(s)
            }
            return .unknown
        }()

        let emergencyCallStatus: Tristate<String> = {
            // JS: `toolState.emergency_call_status || inferEmergencyCallStatus(entries)`.
            // The `||` returns the left operand if truthy (non-empty string), else the
            // right. If neither yields a value, JS writes `null` -- modelled as `.unknown`.
            if let s = toolState["emergency_call_status"]?.stringValue, !s.isEmpty {
                return .known(s)
            }
            if inferEmergencyCallStatus(entries) { return .known("started") }
            return .unknown
        }()
        let gpsAttached: Tristate<Bool> = {
            // JS: `toolState.gps_attached ?? null`. The `??` returns the value if it is
            // not null/undefined, else null. For a JSON bool this is the bool itself;
            // for an absent key or explicit null, JS writes null (`.unknown`).
            switch toolState.tristate("gps_attached") {
            case .known(.bool(let b)): return .known(b)
            case .known: return .unknown
            case .unknown: return .unknown
            case .absent: return .unknown
            }
        }()
        let recordingStatus: Tristate<String> = {
            // JS: `toolState.recording_status || null`. The `||` returns the value if
            // truthy (non-empty string), else null. An absent key or empty string both
            // yield null (`.unknown`).
            if let s = toolState["recording_status"]?.stringValue, !s.isEmpty {
                return .known(s)
            }
            return .unknown
        }()

        return HandoverJson(
            schema: "firstaid_handover_report_v1",
            sessionId: sessionId,
            patientId: patientId,
            generatedAt: generatedAt,
            initialAssessmentTime: findInitialAssessmentTime(entries),
            cprStartedAt: findCprStartTime(entries: entries, state: state),
            currentStage: denseStringTristate(state["current_stage"]),
            location: callBrief.location,
            callBrief: callBrief,
            symptoms: HandoverSymptoms(
                responsive: boolTristate(facts["responsive"]),
                normalBreathing: boolTristate(facts["normal_breathing"]),
                agonalBreathing: boolTristate(facts["agonal_breathing"]),
                suspectedCardiacArrest: boolTristate(facts["suspected_cardiac_arrest"]),
                summary: buildSymptomSummary(facts)
            ),
            cpr: HandoverCpr(
                totalCompressions: totalCompressions,
                currentRate: currentRate,
                averageRate: averageRate,
                qualityScore: qualityScore,
                interruptions: interruptions,
                corrections: corrections
            ),
            aed: HandoverAed(status: aedStatus),
            rescuer: HandoverRescuer(fatigueLevel: fatigueLevel, emotion: emotion),
            tools: HandoverTools(
                emergencyCallStatus: emergencyCallStatus,
                gpsAttached: gpsAttached,
                recordingStatus: recordingStatus,
                videoRecord: videoStatus
            ),
            timeline: buildTimeline(entries)
        )
    }

    /// Port of `generateHandoverText(report)`.
    public static func generateHandoverText(report: HandoverJson) -> String {
        let patientDisplay = report.patientId == "anonymous" ? Text.anonymous : report.patientId
        let sessionDisplay = report.sessionId.isEmpty ? Text.unknown : report.sessionId
        let callBriefFlags = report.callBrief.flags

        let lines: [String] = [
            Text.reportTitle,
            "\(Text.patientIdLabel)\(patientDisplay)",
            "\(Text.sessionLabel)\(sessionDisplay)",
            "\(Text.initialAssessmentLabel)\(formatDisplayTime(report.initialAssessmentTime))",
            "\(Text.locationLabel)\(formatLocation(report.location.value, flags: callBriefFlags))",
            "\(Text.callBriefLabel)\(formatCallBrief(report.callBrief))",
            "\(Text.symptomsLabel)\(report.symptoms.summary.isEmpty ? Text.noFullDiagnosis : report.symptoms.summary)",
            "\(Text.cprStartLabel)\(formatDisplayTime(report.cprStartedAt))",
            "\(Text.compressionsLabel)\(formatCount(report.cpr.totalCompressions.value, unit: Text.countUnit))",
            "\(Text.avgRateLabel)\(formatRate(report.cpr.averageRate.value))",
            "\(Text.qualityLabel)\(formatScore(report.cpr.qualityScore.value))",
            "\(Text.interruptionsLabel)\(formatInterruptions(report.cpr.interruptions))",
            "\(Text.correctionsLabel)\(formatCorrections(report.cpr.corrections))",
            "\(Text.aedLabel)\(report.aed.status.isEmpty ? Text.unknown : report.aed.status)",
            "\(Text.rescuerLabel)\(formatRescuer(report.rescuer))",
            "\(Text.videoLabel)\(report.tools.videoRecord.isEmpty ? Text.unknown : report.tools.videoRecord)"
        ]
        return lines.joined(separator: "\n")
    }

    // MARK: - Entry normalization

    /// Port of `normalizeEntries`.
    static func normalizeEntries(_ logInput: JSONValue) -> [JSONValue] {
        if let arr = logInput.arrayValue { return arr }
        if let entries = logInput["entries"]?.arrayValue { return entries }
        return []
    }

    /// Port of `inferSessionId`.
    static func inferSessionId(_ entries: [JSONValue]) -> String? {
        for entry in entries {
            if let sid = entry["session_id"]?.stringValue { return sid }
        }
        return nil
    }

    /// Reads the deliberately minimised recovery-log shape while retaining
    /// compatibility with the normal in-memory `SessionLog` shape. The latter
    /// keeps `raw_*` keys for JS parity; persisted snapshots replace those keys
    /// with `clinical_*` projections so source audio, call briefs and arbitrary
    /// tool payloads never need to reach disk.
    static func clinicalEvent(_ entry: JSONValue) -> JSONValue {
        entry["payload"]?["clinical_event"]
            ?? entry["payload"]?["raw_event"]
            ?? .object([:])
    }

    static func clinicalAction(_ entry: JSONValue) -> JSONValue {
        entry["payload"]?["clinical_action"]
            ?? entry["payload"]?["action"]
            ?? .object([:])
    }

    static func clinicalLogEvent(_ entry: JSONValue) -> JSONValue {
        entry["payload"]?["clinical_log_event"]
            ?? entry["payload"]?["raw_log_event"]
            ?? .object([:])
    }

    // MARK: - Entry-time finders

    /// Port of `findInitialAssessmentTime`.
    static func findInitialAssessmentTime(_ entries: [JSONValue]) -> Tristate<String> {
        findEntryTime(entries) { entry in
            let event = clinicalEvent(entry)
            let action = clinicalAction(entry)
            let logEvent = clinicalLogEvent(entry)
            let candidates: [String?] = [
                event["user_input"]?["intent"]?.stringValue,
                event["event_type"]?.stringValue,
                action["intent"]?.stringValue,
                logEvent["type"]?.stringValue,
                logEvent["detail"]?.stringValue,
            ]
            let targets: Set<String> = [
                "patient_unresponsive", "normal_breathing_absent",
                "state_suspected_arrest_handling"
            ]
            return candidates.contains { value in
                guard let value else { return false }
                return targets.contains(value)
            }
        }
    }

    /// Port of `findCprStartTime`.
    static func findCprStartTime(entries: [JSONValue], state: JSONValue) -> Tristate<String> {
        if let s = state["cpr_state"]?["started_at"]?.stringValue {
            return .known(s)
        }
        return findEntryTime(entries) { entry in
            let action = clinicalAction(entry)
            let logEvent = clinicalLogEvent(entry)
            let candidates: [String?] = [
                action["intent"]?.stringValue,
                logEvent["type"]?.stringValue,
                logEvent["detail"]?.stringValue,
            ]
            let targets: Set<String> = [
                "start_cpr_guidance", "start_cpr_loop",
                "start_emergency_call_and_cpr"
            ]
            return candidates.contains { value in
                guard let value else { return false }
                return targets.contains(value)
            }
        }
    }

    /// Port of `findEntryTime`. Returns `.unknown` (JS `null`) when no entry matches.
    static func findEntryTime(
        _ entries: [JSONValue], predicate: (JSONValue) -> Bool
    ) -> Tristate<String> {
        guard let match = entries.first(where: predicate) else { return .unknown }
        if let ts = match["timestamp"]?.stringValue { return .known(ts) }
        return .unknown
    }

    // MARK: - Symptom summary

    /// Port of `buildSymptomSummary`.
    static func buildSymptomSummary(_ facts: JSONValue) -> String {
        var parts: [String] = []
        switch facts.tristate("responsive") {
        case .known(.bool(false)): parts.append(Text.unresponsive)
        case .known(.bool(true)): parts.append(Text.responsive)
        default: break
        }
        switch facts.tristate("normal_breathing") {
        case .known(.bool(false)): parts.append(Text.noNormalBreathing)
        case .known(.bool(true)): parts.append(Text.normalBreathing)
        default: parts.append(Text.breathingUncertain)
        }
        if facts.tristate("agonal_breathing") == .known(.bool(true)) {
            parts.append(Text.agonalBreathing)
        }
        if facts.tristate("suspected_cardiac_arrest") == .known(.bool(true)) {
            parts.append(Text.suspectedHandling)
        }
        return parts.isEmpty ? Text.noFullDiagnosis : parts.joined(separator: Text.comma)
    }

    // MARK: - Collectors

    /// Internal type mirroring the `{ time, rate, score }` shape from
    /// `collectQualitySamples`.
    struct QualitySample {
        let time: String?
        let rate: Int?
        let score: Int?
    }

    /// Port of `collectQualitySamples`.
    static func collectQualitySamples(_ entries: [JSONValue]) -> [QualitySample] {
        var samples: [QualitySample] = []
        for entry in entries {
            guard let cpr = clinicalEvent(entry)["cpr_quality"],
                  cpr.objectValue != nil else { continue }
            samples.append(QualitySample(
                time: entry["timestamp"]?.stringValue,
                rate: intOrNull(cpr["compression_rate"] ?? cpr["compression_rate_bpm"]),
                score: intOrNull(cpr["quality_score"])
            ))
        }
        return samples
    }

    /// Port of `collectInterruptions`.
    static func collectInterruptions(_ entries: [JSONValue]) -> [HandoverInterruption] {
        var interruptions: [HandoverInterruption] = []
        for entry in entries {
            let cpr = clinicalEvent(entry)["cpr_quality"]
            let logEvent = clinicalLogEvent(entry)
            let seconds = intOrNull(cpr?["interruption_seconds"])
            if let seconds, seconds > 0 {
                interruptions.append(HandoverInterruption(
                    time: Tristate<String>.explicit(entry["timestamp"]?.stringValue),
                    seconds: .known(seconds),
                    detail: "cpr_interruption"
                ))
            }
            let logType = logEvent["type"]?.stringValue
            let logDetail = logEvent["detail"]?.stringValue
            if logType == "correction.interruption" || logDetail == "interruption" {
                interruptions.append(HandoverInterruption(
                    time: Tristate<String>.explicit(entry["timestamp"]?.stringValue),
                    seconds: .unknown,
                    detail: logDetail ?? logType ?? ""
                ))
            }
        }
        return interruptions
    }

    /// Port of `collectCorrections`.
    static func collectCorrections(_ entries: [JSONValue]) -> [HandoverCorrection] {
        var corrections: [HandoverCorrection] = []
        let explicitCorrectionIntents: Set<String> = [
            "correct_hand_position", "correct_compression_rate",
            "correct_arm_posture", "correct_compression_interruption",
        ]
        for entry in entries {
            let action = clinicalAction(entry)
            let logEvent = clinicalLogEvent(entry)
            let intent = action["intent"]?.stringValue ?? logEvent["type"]?.stringValue ?? ""
            let isCorrection = intent.hasPrefix("correction.")
                || intent.hasPrefix("correct_")
                || explicitCorrectionIntents.contains(intent)
            guard isCorrection else { continue }
            let detail = action["log_event"]?["detail"]?.stringValue
                ?? logEvent["detail"]?.stringValue
                ?? intent
            corrections.append(HandoverCorrection(
                time: Tristate<String>.explicit(entry["timestamp"]?.stringValue),
                type: intent,
                detail: detail
            ))
        }
        return corrections
    }

    /// Port of `detectAedStatus`.
    static func detectAedStatus(entries: [JSONValue], state: JSONValue) -> String {
        if let s = state["tool_state"]?["aed_status"]?.stringValue, !s.isEmpty {
            return s
        }
        let aedEntry = entries.first { entry in
            let event = clinicalEvent(entry)
            let intent = event["user_input"]?["intent"]?.stringValue
                ?? event["event_type"]?.stringValue
                ?? ""
            return intent.lowercased().contains("aed")
        }
        return aedEntry != nil ? Text.aedEventPresent : Text.unknown
    }

    /// Port of `detectVideoStatus`.
    static func detectVideoStatus(_ toolState: JSONValue) -> String {
        if toolState.tristate("video_shared") == .known(.bool(true)) {
            return Text.videoSharedConfirmed
        }
        if let status = toolState["recording_status"]?.stringValue,
           status == "recording" || status == "saved" {
            return Text.videoLocalSaved
        }
        return Text.unknown
    }

    /// Port of `inferLastRescuerFatigue` / `inferLastRescuerEmotion` via the
    /// shared `inferLastRescuerField` helper.
    static func inferLastRescuerField(_ entries: [JSONValue], field: String) -> String? {
        for entry in entries.reversed() {
            if let value = clinicalEvent(entry)["rescuer_state"]?[field]?.stringValue,
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Port of `inferEmergencyCallStatus`.
    static func inferEmergencyCallStatus(_ entries: [JSONValue]) -> Bool {
        let targetTypes: Set<String> = ["emergency_call", "mock_emergency_call"]
        let action = entries.first { entry in
            let action = clinicalAction(entry)
            let tool = action["tool_actions"] ?? action["tool_action"]
            let tools: [JSONValue]
            if let arr = tool?.arrayValue {
                tools = arr
            } else if let t = tool {
                tools = [t]
            } else {
                tools = []
            }
            return tools.contains { item in
                guard let t = item["type"]?.stringValue else { return false }
                return targetTypes.contains(t)
            }
        }
        return action != nil
    }

    /// Port of `buildTimeline`.
    static func buildTimeline(_ entries: [JSONValue]) -> [HandoverTimelineEntry] {
        let allowedCategories: Set<String> = ["event", "action", "log_event"]
        return entries.compactMap { entry in
            guard let category = entry["category"]?.stringValue,
                  allowedCategories.contains(category) else { return nil }
            let payload = entry["payload"] ?? .object([:])
            let action = clinicalAction(entry)
            let logEvent = clinicalLogEvent(entry)
            return HandoverTimelineEntry(
                time: Tristate<String>.explicit(entry["timestamp"]?.stringValue),
                category: .known(category),
                stage: stringTristate(entry["stage"]),
                type: denseStringTristate(
                    payload["event_type"] ?? payload["intent"] ?? payload["type"]
                    ?? logEvent["type"]
                ),
                detail: denseStringTristate(
                    payload["detail"] ?? logEvent["detail"]
                    ?? action["log_event"]?["detail"]
                )
            )
        }
    }

    // MARK: - Numeric helpers

    /// Port of `estimateCompressions`.
    static func estimateCompressions(_ entries: [JSONValue]) -> Int? {
        for entry in entries.reversed() {
            if let value = clinicalEvent(entry)["cpr_quality"]?["total_compressions"],
                case .int(let n) = value {
                return n
            }
            if let value = clinicalEvent(entry)["cpr_quality"]?["total_compressions"],
                case .double(let d) = value, d == d.rounded() {
                return Int(d)
            }
        }
        return nil
    }

    /// Port of `averageNumber`. JS `Math.round` rounds half toward positive
    /// infinity; `JSNumerics.round` reproduces that exactly.
    static func averageNumber(_ values: [Int?]) -> Int? {
        let valid = values.compactMap { $0 }
        guard !valid.isEmpty else { return nil }
        let sum = valid.reduce(0, +)
        return Int(JSNumerics.round(Double(sum) / Double(valid.count)))
    }

    /// Port of `numberOrNull` in handoverReportGenerator.js (numbers only, no
    /// string parsing). Returns an Int because all cpr_quality numeric fields are
    /// integers on the wire.
    static func intOrNull(_ value: JSONValue?) -> Int? {
        guard let value else { return nil }
        switch value {
        case .int(let n): return n
        case .double(let d) where d.isFinite && d == d.rounded(): return Int(d)
        default: return nil
        }
    }

    // MARK: - Text formatters

    /// Port of `formatLocation`.
    static func formatLocation(_ location: CallBrief.CallBriefLocation?, flags: [String]) -> String {
        guard let location else { return Text.locationMissing }
        var parts: [String] = []
        if let line = location.addressLine.value { parts.append(line) }
        if let landmark = location.landmark.value { parts.append("\(Text.landmark)\(landmark)") }
        if let floor = location.floor.value { parts.append("\(Text.floor)\(floor)") }
        if let note = location.manualNote.value { parts.append("\(Text.manualNote)\(note)") }
        if let lat = location.latitude.value, let lng = location.longitude.value,
           lat.isFinite, lng.isFinite {
            parts.append("\(Text.coordinates)\(CallBrief.formatCoordinate(lat)),\(CallBrief.formatCoordinate(lng))")
        }
        if let accuracy = location.accuracyM.value, accuracy.isFinite {
            parts.append("\(Text.accuracyAbout)\(formatDistance(accuracy))\(Text.meter)")
        }
        if flags.contains("low_accuracy_location") || location.lowAccuracy == .known(true) {
            parts.append(Text.lowAccuracy)
        }
        return parts.isEmpty ? Text.locationMissing : parts.joined(separator: Text.comma)
    }

    /// Port of `formatCallBrief`.
    static func formatCallBrief(_ callBrief: CallBrief.CallBrief) -> String {
        callBrief.script.isEmpty ? Text.notGenerated : callBrief.script
    }

    /// Port of `formatDistance`. Same `toFixed(1)` half-even caveat as
    /// `CallBrief.formatMeters`.
    static func formatDistance(_ value: Double) -> String {
        if value == value.rounded() && value.isFinite {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }

    /// Port of `formatDisplayTime`.
    ///
    /// The JS constructs `new Date(value)` and, if valid, returns
    /// `toISOString().slice(11, 19)` -- the `HH:MM:SS` portion. `Date(value)` is
    /// accepted by the parity harness as an ISO-8601 string with `Z`, so Swift's
    /// `ISO8601DateFormatter` is an exact match. An unparseable value falls back
    /// to the raw string, matching `Number.isNaN(date.valueOf())`.
    static func formatDisplayTime(_ value: Tristate<String>) -> String {
        guard let raw = value.value, !raw.isEmpty else { return Text.noRecord }
        guard let date = HandoverReportGenerator.isoFormatter.date(from: raw) else {
            return raw
        }
        let timeString = HandoverReportRenderer.isoFull.string(from: date)
        // toISOString() is always 24 chars: YYYY-MM-DDTHH:MM:SS.sssZ; slice(11,19) = HH:MM:SS.
        let start = timeString.index(timeString.startIndex, offsetBy: 11)
        let end = timeString.index(timeString.startIndex, offsetBy: 19)
        return String(timeString[start..<end])
    }

    /// Port of `formatCount`.
    static func formatCount(_ value: Int?, unit: String) -> String {
        guard let value else { return Text.noRecord }
        return "\(value) \(unit)"
    }

    /// Port of `formatRate`.
    static func formatRate(_ value: Int?) -> String {
        guard let value else { return Text.noRecord }
        return "\(value)\(Text.perMin)"
    }

    /// Port of `formatScore`.
    static func formatScore(_ value: Int?) -> String {
        guard let value else { return Text.noRecord }
        return "\(value)\(Text.per100)"
    }

    /// Port of `formatInterruptions`.
    static func formatInterruptions(_ interruptions: [HandoverInterruption]) -> String {
        guard !interruptions.isEmpty else { return Text.noRecord }
        return interruptions.map { item in
            let secondsPart: String = {
                if let s = item.seconds.value { return " \(s) \(Text.secondsUnit)" }
                return ""
            }()
            return "\(formatDisplayTime(item.time))\(secondsPart)"
        }.joined(separator: Text.semicolon)
    }

    /// Port of `formatCorrections`.
    static func formatCorrections(_ corrections: [HandoverCorrection]) -> String {
        guard !corrections.isEmpty else { return Text.noRecord }
        return corrections.map { item in
            "\(formatDisplayTime(item.time)) \(item.detail)"
        }.joined(separator: Text.semicolon)
    }

    /// Port of `formatRescuer`.
    static func formatRescuer(_ rescuer: HandoverRescuer) -> String {
        var parts: [String] = []
        if let emotion = rescuer.emotion.value { parts.append(emotion) }
        if let fatigue = rescuer.fatigueLevel.value { parts.append(fatigue) }
        return parts.isEmpty ? Text.noRecord : parts.joined(separator: Text.comma)
    }

    // MARK: - Tristate conveniences

    /// Maps a `JSONValue?` to `Tristate<String>` (SPARSE): nil/absent -> `.absent`,
    /// `.null` -> `.unknown`, `.string(s)` -> `.known(s)`, other -> `.unknown`.
    ///
    /// Used for timeline `stage`, where JS writes `stage: entry.stage` — an
    /// `undefined` value is omitted by `JSON.stringify`, matching `.absent`.
    static func stringTristate(_ value: JSONValue?) -> Tristate<String> {
        guard let value else { return .absent }
        if case .string(let s) = value { return .known(s) }
        return .unknown
    }

    /// Maps a `JSONValue?` to `Tristate<String>` (DENSE): nil/absent -> `.unknown`,
    /// matching JS `value || null` which always emits (either the truthy string or
    /// `null`). Empty strings are treated as falsy (`.unknown`), matching JS `||`.
    ///
    /// Used for `current_stage` and timeline `type`/`detail`, where JS writes
    /// `state.current_stage || null` or `... || null` — the key is always present
    /// in the output.
    static func denseStringTristate(_ value: JSONValue?) -> Tristate<String> {
        guard let value else { return .unknown }
        if case .string(let s) = value, !s.isEmpty { return .known(s) }
        return .unknown
    }

    /// Maps a `JSONValue?` to `Tristate<Bool>` (DENSE): nil/absent -> `.unknown`,
    /// matching JS `facts.responsive ?? null` which always emits (either the bool
    /// or `null`).
    static func boolTristate(_ value: JSONValue?) -> Tristate<Bool> {
        guard let value else { return .unknown }
        if case .bool(let b) = value { return .known(b) }
        return .unknown
    }

    // MARK: - Date formatters

    /// Parses the ISO-8601 timestamps the parity harness emits (always with `Z`,
    /// sometimes with fractional seconds).
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

/// Renderer-internal date formatter namespace. `ISO8601DateFormatter` only emits
/// fractional seconds when the value has them; we need a formatter that always
/// produces the full `toISOString()` shape so `slice(11, 19)` lands on `HH:MM:SS`.
private enum HandoverReportRenderer {
    /// Mirrors JS `Date.prototype.toISOString()`: `YYYY-MM-DDTHH:mm:ss.sssZ` with
    /// exactly 3 fractional digits and a `Z` zone designator.
    static let isoFull: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return f
    }()
}
