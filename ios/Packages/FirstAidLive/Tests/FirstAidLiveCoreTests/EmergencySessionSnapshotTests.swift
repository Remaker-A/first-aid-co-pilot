import Foundation
import Testing
import FirstAidDomain
import FirstAidEngine
import FirstAidReport
@testable import FirstAidLiveCore

@Suite("Emergency session recovery snapshot")
struct EmergencySessionSnapshotTests {

    @Test("Snapshot retains recoverable facts while excluding raw rescue input")
    func snapshotSanitizesSensitiveInput() throws {
        var state = SessionState.initial(
            sessionID: "sess_recovery",
            timestamp: "2026-08-10T12:00:00.000Z"
        )
        state.currentStage = .s7CprLoop
        state.confirmedFacts.responsive.value = .known(false)
        state.confirmedFacts.normalBreathing.value = .known(false)
        state.cprState.started = true
        state.location = .object(["address": .string("Secret address")])
        state.lastEvent = .object([
            "user_input": .object([
                "transcript": .string("他没有呼吸"),
                "raw": .string("他没有呼吸"),
            ]),
        ])
        state.extra = ["debug_note": .string("do not persist")]
        state.toolState.gpsAttached = true
        state.toolState.gpsAvailable = true
        state.toolState.recordingStatus = "recording"
        state.toolState.network = "wifi"

        let log = SessionLog(
            sessionId: "sess_recovery",
            startedAt: "2026-08-10T12:00:00.000Z",
            now: { "2026-08-10T12:00:01.000Z" }
        )
        log.recordEvent(event: .object([
            "event_type": .string("user_response"),
            "timestamp": .string("2026-08-10T12:00:01.000Z"),
            "user_input": .object([
                "transcript": .string("他没有呼吸"),
                "raw": .string("他没有呼吸"),
                "intent": .string("no_normal_breathing"),
            ]),
        ]), state: JSONValue.encodingOrEmpty(state))
        log.recordAction(action: .object([
            "action_id": .string("act_sensitive"),
            "intent": .string("start_cpr_guidance"),
            "log_event": .object([
                "type": .string("emergency_call_started"),
                "detail": .string("free-text detail must not persist"),
            ]),
        ]), state: JSONValue.encodingOrEmpty(state))

        let snapshot = EmergencySessionSnapshot.capture(
            state: state,
            log: log.toJSON(),
            presentation: RecoveryPresentation(
                stage: .s7CprLoop,
                mainText: "持续 CPR",
                secondaryText: "目标 100-120 次/分钟",
                statusTags: ["跟着节拍"],
                banner: "alert",
                primaryButton: nil,
                visualOverlayMode: "cpr_loop",
                correctionArrow: nil
            ),
            metronomeBpm: 110,
            now: "2026-08-10T12:00:01.000Z"
        )

        let data = try JSONEncoder().encode(snapshot)
        let stored = String(decoding: data, as: UTF8.self)
        let decoded = try JSONDecoder().decode(EmergencySessionSnapshot.self, from: data)

        #expect(snapshot.state.currentStage == .s7CprLoop)
        #expect(snapshot.state.confirmedFacts.normalBreathing.resolved == false)
        #expect(snapshot.state.cprState.started)
        #expect(snapshot.state.location == nil)
        #expect(snapshot.state.lastEvent == nil)
        #expect(snapshot.state.extra.isEmpty)
        #expect(snapshot.state.toolState.gpsAttached == false)
        #expect(snapshot.state.toolState.gpsAvailable == nil)
        #expect(snapshot.state.toolState.recordingStatus == nil)
        #expect(snapshot.state.toolState.network == nil)
        #expect(decoded.state.currentStage == .s7CprLoop)
        #expect(decoded.state.confirmedFacts.normalBreathing.resolved == false)
        #expect(decoded.state.location == nil)
        #expect(decoded.state.lastEvent == nil)
        #expect(decoded.state.actionControl.cooldowns.isEmpty)
        #expect(!stored.contains("他没有呼吸"))
        #expect(!stored.contains("Secret address"))
        #expect(!stored.contains("do not persist"))
        #expect(!stored.contains("\"transcript\""))
        #expect(!stored.contains("\"raw\""))
        #expect(!stored.contains("raw_event"))
        #expect(!stored.contains("\"location\""))
        #expect(!stored.contains("\"last_event\":"))
        #expect(!stored.contains("gps_attached"))
        #expect(!stored.contains("gps_available"))
        #expect(!stored.contains("recording_status"))
        #expect(!stored.contains("\"network\""))
        #expect(!stored.contains("free-text detail must not persist"))
        #expect(!stored.contains("\"detail\""))
    }

    @Test("Expired, malformed, or unsupported snapshots are removed safely")
    func storePurgesUnsafeSnapshots() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EmergencySessionSnapshotTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = FileEmergencySessionStore(
            directory: directory,
            fileProtectionApplier: { _ in }
        )
        var state = SessionState.initial(
            sessionID: "sess_expiring",
            timestamp: "2026-08-10T12:00:00.000Z"
        )
        state.currentStage = .s5CallEmergency
        let snapshot = EmergencySessionSnapshot.capture(
            state: state,
            log: SessionLog(
                sessionId: "sess_expiring",
                startedAt: "2026-08-10T12:00:00.000Z"
            ).toJSON(),
            presentation: RecoveryPresentation(
                stage: .s5CallEmergency,
                mainText: "呼叫 120",
                secondaryText: "说明情况",
                statusTags: [],
                banner: "alert",
                primaryButton: nil,
                visualOverlayMode: nil,
                correctionArrow: nil
            ),
            metronomeBpm: nil,
            now: "2026-08-10T12:00:00.000Z"
        )

        try store.save(snapshot, urgency: .immediate)
        #expect(store.loadRecoverable(now: "2026-08-10T12:00:01.000Z")?.sessionID == "sess_expiring")

        // A process interrupted while staging a replacement leaves at most this
        // known file; any load removes it before considering the durable record.
        try Data("partial JSON".utf8).write(to: store.temporaryURL)
        _ = store.loadStored(now: "2026-08-10T12:00:01.000Z")
        #expect(!FileManager.default.fileExists(atPath: store.temporaryURL.path))

        try store.markReportOnly(sessionID: "sess_expiring")
        #expect(store.loadRecoverable(now: "2026-08-10T12:00:02.000Z") == nil)
        #expect(store.loadStored(now: "2026-08-10T12:00:02.000Z")?.disposition == .reportOnly)

        try Data("not JSON".utf8).write(to: store.snapshotURL)
        #expect(store.loadRecoverable(now: "2026-08-10T12:00:03.000Z") == nil)
        #expect(!FileManager.default.fileExists(atPath: store.snapshotURL.path))

        try store.save(snapshot, urgency: .immediate)
        #expect(store.loadRecoverable(now: "2026-08-11T12:00:00.000Z") == nil)
        #expect(!FileManager.default.fileExists(atPath: store.snapshotURL.path))

        var unsupported = snapshot
        unsupported.schemaVersion = 99
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(unsupported).write(to: store.snapshotURL)
        #expect(store.loadRecoverable(now: "2026-08-10T12:00:03.000Z") == nil)
        #expect(!FileManager.default.fileExists(atPath: store.snapshotURL.path))
    }

    @Test("A failed file-protection application never leaves a usable snapshot")
    func storeFailsClosedWhenProtectionCannotBeApplied() throws {
        enum ProtectionFailure: Error { case unavailable }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EmergencySessionProtectionTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = FileEmergencySessionStore(
            directory: directory,
            fileProtectionApplier: { _ in throw ProtectionFailure.unavailable }
        )
        let state = SessionState.initial(
            sessionID: "sess_protection",
            timestamp: "2026-08-10T12:00:00.000Z"
        )
        let snapshot = EmergencySessionSnapshot.capture(
            state: state,
            log: SessionLog(sessionId: "sess_protection").toJSON(),
            presentation: RecoveryPresentation(
                stage: .s1SceneSafe,
                mainText: "检查现场安全",
                secondaryText: "",
                statusTags: [],
                banner: "info",
                primaryButton: nil,
                visualOverlayMode: nil,
                correctionArrow: nil
            ),
            metronomeBpm: nil,
            now: "2026-08-10T12:00:00.000Z"
        )

        var didFail = false
        do {
            try store.save(snapshot, urgency: .immediate)
        } catch {
            didFail = true
        }
        #expect(didFail)
        #expect(!FileManager.default.fileExists(atPath: store.snapshotURL.path))
        #expect(!FileManager.default.fileExists(atPath: store.temporaryURL.path))
    }

    @Test("Sanitized log rehydrates with a continued sequence")
    func snapshotLogRehydratesForHandover() throws {
        let original = SessionLog(
            sessionId: "sess_log",
            startedAt: "2026-08-10T12:00:00.000Z",
            now: { "2026-08-10T12:00:01.000Z" }
        )
        original.recordEvent(event: .object([
            "event_id": .string("evt_1"),
            "event_type": .string("cpr_quality"),
            "timestamp": .string("2026-08-10T12:00:01.000Z"),
            "cpr_quality": .object([
                "total_compressions": .int(24),
                "compression_rate": .int(110),
                "quality_score": .int(88),
            ]),
        ]))
        let restored = SessionLog(restoring: EmergencySessionSnapshot.sanitize(log: original.toJSON()))
        let next = restored.recordEvent(event: .object([
            "event_id": .string("evt_2"),
            "event_type": .string("device_state"),
        ]))

        #expect(next.sequenceId == 2)
        #expect(restored.toJSON().entries.first?.payload["clinical_event"]?["cpr_quality"]?["total_compressions"] == .int(24))
    }

    @Test("Restoring a CPR session waits for an explicit recovery confirmation")
    func restoredCprSessionDoesNotReplayUntilConfirmed() throws {
        let clock = MutableClock(epochMs: 1_786_000_000_000)
        let ids = SequentialIDGenerator()
        var state = SessionState.initial(sessionID: "sess_cpr", timestamp: clock.nowISO8601())
        state.currentStage = .s7CprLoop
        state.scope.adultLikely.value = .known(true)
        state.scope.sceneSafe.value = .known(true)
        state.confirmedFacts.responsive.value = .known(false)
        state.confirmedFacts.normalBreathing.value = .known(false)
        state.cprState.started = true
        state.cprState.startedAt = clock.nowISO8601()

        let originalLog = SessionLog(sessionId: "sess_cpr", startedAt: clock.nowISO8601())
        let snapshot = EmergencySessionSnapshot.capture(
            state: state,
            log: originalLog.toJSON(),
            presentation: RecoveryPresentation(
                stage: .s7CprLoop,
                mainText: "持续按压",
                secondaryText: "100–120 次/分钟",
                statusTags: [],
                banner: "alert",
                primaryButton: nil,
                visualOverlayMode: "cpr_loop",
                correctionArrow: nil
            ),
            metronomeBpm: 110,
            now: clock.nowISO8601()
        )

        let recovered = LiveSession(restoring: snapshot, clock: clock, idGenerator: ids)
        #expect(recovered.sessionID == "sess_cpr")
        #expect(recovered.state?.currentStage == .s7CprLoop)
        #expect(recovered.log.toJSON().entries.isEmpty)

        let events = PerceptionEventFactory(sessionID: recovered.sessionID, clock: clock, idGenerator: ids)
        let confirmed = recovered.submit(events.recoveryConfirmed(stage: .s7CprLoop))
        #expect(confirmed.state.currentStage == .s7CprLoop)
        #expect(confirmed.action?.intent == "continue_cpr_loop")
    }

    @Test("Sanitized logs retain the clinical fields needed for handover")
    func restoredSnapshotGeneratesClinicalHandover() throws {
        var state = SessionState.initial(
            sessionID: "sess_handover",
            timestamp: "2026-08-10T12:00:00.000Z"
        )
        state.currentStage = .s8Assistance
        state.confirmedFacts.responsive.value = .known(false)
        state.confirmedFacts.normalBreathing.value = .known(false)
        state.cprState.started = true
        state.cprState.startedAt = "2026-08-10T12:03:00.000Z"
        state.toolState.emergencyCallStatus = "started"
        state.toolState.aedStatus = "available"

        let log = SessionLog(
            sessionId: "sess_handover",
            startedAt: "2026-08-10T12:00:00.000Z",
            now: { "2026-08-10T12:03:20.000Z" }
        )
        log.recordEvent(event: .object([
            "event_type": .string("cpr_quality"),
            "timestamp": .string("2026-08-10T12:03:20.000Z"),
            "cpr_quality": .object([
                "total_compressions": .int(46),
                "compression_rate": .int(110),
                "quality_score": .int(87),
            ]),
        ]), state: JSONValue.encodingOrEmpty(state))

        let snapshot = EmergencySessionSnapshot.capture(
            state: state,
            log: log.toJSON(),
            presentation: RecoveryPresentation(
                stage: .s8Assistance,
                mainText: "使用 AED",
                secondaryText: "按设备提示操作",
                statusTags: [],
                banner: "warning",
                primaryButton: nil,
                visualOverlayMode: "aed_assistance",
                correctionArrow: nil
            ),
            metronomeBpm: nil,
            now: "2026-08-10T12:03:20.000Z"
        )
        let recovered = LiveSession(restoring: snapshot)
        let report = recovered.generateHandoverReport()

        #expect(report.json.cprStartedAt == .known("2026-08-10T12:03:00.000Z"))
        #expect(report.json.cpr.totalCompressions == .known(46))
        #expect(report.json.cpr.currentRate == .known(110))
        #expect(report.json.cpr.qualityScore == .known(87))
        #expect(report.json.aed.status == "available")
        #expect(report.json.tools.emergencyCallStatus == .known("started"))
    }
}
