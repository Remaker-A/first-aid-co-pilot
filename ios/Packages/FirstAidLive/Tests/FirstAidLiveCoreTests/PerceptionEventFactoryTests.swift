import Testing
import FirstAidDomain

@testable import FirstAidLiveCore

@Suite("Perception event factory")
struct PerceptionEventFactoryTests {

    /// This fails if the GPS tool result is flattened, which makes the reducer
    /// ignore it because it reads the nested metadata.tool_result envelope.
    @Test("GPS event has the reducer tool-result envelope")
    func attachedLocationEvent() {
        let sample = EmergencyLocationSample(
            addressLine: "上海市黄浦区人民大道 200 号",
            latitude: 31.2304,
            longitude: 121.4737,
            accuracyM: 8,
            capturedAt: "2026-08-11T10:00:00Z"
        )
        let event = PerceptionEventFactory(
            sessionID: "test",
            clock: MutableClock(epochMs: 1_786_442_400_000),
            idGenerator: SequentialIDGenerator()
        ).attachedGPSLocation(sample)

        let toolResult = event.metadata["tool_result"]
        let location = toolResult?["location"]
        #expect(toolResult?["type"]?.stringValue == "attach_gps_location")
        #expect(toolResult?["status"]?.stringValue == "attached")
        #expect(location?["address_line"]?.stringValue == "上海市黄浦区人民大道 200 号")
        #expect(location?["latitude"]?.doubleValue == 31.2304)
        #expect(location?["longitude"]?.doubleValue == 121.4737)
        #expect(location?["accuracy_m"]?.doubleValue == 8)
        #expect(location?["provider"]?.stringValue == "core_location")
        #expect(location?["captured_at"]?.stringValue == "2026-08-11T10:00:00Z")
    }

    @Test("automatic arrest follow-ups are device events scoped to S4 and S5")
    func automaticAdvanceEvents() throws {
        let factory = PerceptionEventFactory(
            sessionID: "test",
            clock: MutableClock(epochMs: 1_786_442_400_000),
            idGenerator: SequentialIDGenerator()
        )

        let arrest = try #require(factory.automaticAdvance(from: .s4SuspectedArrest))
        #expect(arrest.eventType == .deviceStateUpdate)
        #expect(arrest.source == .device)
        #expect(arrest.stageHint == .s4SuspectedArrest)
        #expect(arrest.metadata["auto_advance"]?.boolValue == true)
        #expect(arrest.metadata["auto_advance_from"]?.stringValue == "S4_SUSPECTED_ARREST")
        #expect(arrest.deviceState == nil)

        let emergencyCall = try #require(factory.automaticAdvance(from: .s5CallEmergency))
        #expect(emergencyCall.eventType == .deviceStateUpdate)
        #expect(emergencyCall.source == .device)
        #expect(emergencyCall.stageHint == .s5CallEmergency)
        #expect(emergencyCall.deviceState?["emergency_call_started"]?.boolValue == true)
        #expect(emergencyCall.deviceState?["emergency_call_status"]?.stringValue == "started")

        #expect(factory.automaticAdvance(from: .s6CprReady) == nil)
    }

    @Test("S6 speech readiness carries an actionable compression-start observation")
    func s6SpeechReadinessStartsCompressions() {
        let factory = PerceptionEventFactory(
            sessionID: "test",
            clock: MutableClock(epochMs: 1_786_442_400_000),
            idGenerator: SequentialIDGenerator()
        )

        let s6 = factory.transcript(
            "开始按压",
            stage: .s6CprReady,
            asrConfidence: nil,
            options: .init(paraphraseRecovery: .enabled)
        )
        #expect(s6.resolved.intent == Intent("continue_cpr"))
        #expect(s6.event.userInput?.intent == Intent("continue_cpr"))
        #expect(s6.event.cprQuality?["compressions_started"]?.boolValue == true)

        let s5 = factory.transcript(
            "继续",
            stage: .s5CallEmergency,
            asrConfidence: 0.9,
            options: .init(paraphraseRecovery: .enabled)
        )
        #expect(s5.event.cprQuality == nil)
    }
}
