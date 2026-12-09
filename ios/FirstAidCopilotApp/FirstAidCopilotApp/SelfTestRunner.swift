import FirstAidDispatch
import FirstAidDomain
import FirstAidLiveCore
import FirstAidLiveUI
import FirstAidNluBridge
import Foundation
import GemmaRunnerCore
import UIKit
import os

/// Replays a scripted rescue through the real pipeline on the device and prints
/// one line per turn, then exits.
///
/// This exists because the environment has no UI-automation tooling available
/// (no idb, no accessibility-granted osascript), so there is otherwise no way to
/// confirm that the *device* build does what the macOS test suite says it does.
/// The suite in `FirstAidLive/Tests` covers the same script against
/// `LiveSession` directly; what only this can show is that the real
/// `AVSpeechSynthesizer` speaks, the real `CHHapticEngine` starts its metronome
/// at S7, and neither of them crashes on hardware.
///
/// Run it with: `SELF_TEST=1 DEVELOPMENT_TEAM=... scripts/ios/Run-FirstAidCopilotAppOnDevice.sh`
///
/// Adding `NLU=1` prewarms the real Gemma stack first and appends the `NLU_PROBE`
/// block, which times `resolveNow` against the L4 deadline on the actual device.
/// Without it the augmentor is nil, the probe is skipped, and the run is
/// byte-for-byte the deterministic build.
@MainActor
enum SelfTestRunner {
    private struct StageNluSuiteRecord: Codable {
        let type: String
        let id: String
        let input: String
        let stage: String
        let expectedLabel: String
        let actualLabel: String
        let disposition: String?
        let latencyMs: Int?
        let thermal: String
        let guardReason: String?
        let outcome: String

        enum CodingKeys: String, CodingKey {
            case type, id, input, stage, disposition, thermal, outcome
            case expectedLabel = "expected_label"
            case actualLabel = "actual_label"
            case latencyMs = "latency_ms"
            case guardReason = "guard_reason"
        }
    }

    private struct StageNluSuiteSummary: Codable {
        let type = "gemma_stage_nlu_suite_summary"
        let total: Int
        let correct: Int
        let accuracy: Double
        let confirmTotal: Int
        let confirmCorrect: Int
        let noneTotal: Int
        let noneRejected: Int

        enum CodingKeys: String, CodingKey {
            case type, total, correct, accuracy
            case confirmTotal = "confirm_total"
            case confirmCorrect = "confirm_correct"
            case noneTotal = "none_total"
            case noneRejected = "none_rejected"
        }
    }

    /// One scripted turn. Buttons cover the five the state machine offers;
    /// `intent` covers the transitions that have no button (AED arriving,
    /// resuming after assistance).
    private enum Step {
        case start
        case button(RescuerButton)
        case speak(String)
        case intent(Intent)
        case confirmGemma
        case handover
    }

    private static let script: [(label: String, step: Step)] = [
        // Deliberately opens by *speaking*, with no start tap, because that is
        // how the freeze was reported from the field: turn on the microphone,
        // talk, and the coach repeats 「我会继续给你一步一步提示」 forever. An
        // event reaching the reducer before `session_started` leaves
        // `scope.adult_likely` unconfirmed, which pins the session at S0
        // permanently. If this first line prints `stage=S0_INIT`, the auto-start
        // in `LiveSessionViewModel.ensureSessionStarted` has regressed.
        ("语音先开口（未点开始）", .speak("他没有反应")),
        ("现场安全", .button(.markSceneSafe)),
        ("语音：他没有反应", .speak("他没有反应")),
        ("语音：他完全不动，没有呼吸", .speak("他完全不动，没有呼吸")),
        // The next three are `SupplementaryActions` -- real on-screen buttons at
        // S4/S7/S8 now, not synthetic injections. Before they existed this step
        // was the one the real UI could not perform, so the flow stopped here.
        ("点“知道了，继续”(S4)", .intent(.suspectedCardiacArrest)),
        ("已拨打120", .button(.markEmergencyCalled)),
        ("开始按压", .button(.markCprReady)),
        ("AED 到了", .intent(.aedAvailable)),
        ("继续按压", .intent(Intent("continue_cpr"))),
        ("急救员到达", .handover),
    ]

    private static let gemmaDemoScript: [(label: String, step: Step)] = [
        ("开始", .start),
        ("现场安全", .button(.markSceneSafe)),
        ("Gemma S2 无反应", .speak("我已经拍肩叫过他了，整个人还是毫无动静")),
        ("Gemma S3 无正常呼吸", .speak("盯着胸口看了十秒，完全看不到规律起伏")),
        ("确认疑似心搏骤停", .intent(.suspectedCardiacArrest)),
        ("Gemma S5 已联系120", .speak("和120那边已经保持通话了")),
        ("确认 Gemma S5 理解", .confirmGemma),
        ("Gemma S6 开始按压", .speak("双手都摆到胸口中间了，可以照着节拍来了")),
        ("S7 开放问答", .speak("他为什么会突然倒下？")),
        ("AED 到了", .intent(.aedAvailable)),
        ("继续按压", .intent(Intent("continue_cpr"))),
        ("急救员到达", .handover),
    ]

    /// S3 utterances for the `--nlu` latency probe.
    ///
    /// Chosen to be things the deterministic stack has no literal hook for, since a
    /// phrase L0/L1 can already answer would never reach L4 in a real turn. Kept to
    /// four: `NluCoordinator` allows ten model calls per minute, and the probe should
    /// not eat the whole window.
    private static let nluProbes = [
        "他现在这个样子我也说不好",
        "胸口那块我盯着看了半天",
        "他喉咙里有点咕噜咕噜的响",
        "整个人瘫着，一动不动",
    ]

    /// Bytes this process may still allocate before the kernel kills it.
    ///
    /// `os_proc_available_memory` is the public reading of the jetsam headroom, and
    /// it is the difference between a report that says "terminated due to signal 9"
    /// and one that says how much room was left when it happened. Zero outside a
    /// memory-limited process, so a `0` here means "not measurable", not "no room".
    private static func availableMemoryMB() -> Int {
        os_proc_available_memory() / (1024 * 1024)
    }

    /// Thermal state, because a latency number without it is not reproducible: the
    /// same generation measured 410 ms on a cool device and blew a 700 ms deadline
    /// after twenty minutes of hammering the same phone.
    private static var thermal: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    /// Skip the medical script and run only the NLU probe.
    ///
    /// Isolation, not convenience: if the probe survives alone but not after the
    /// script, the cause is cumulative (memory, thermals, an audio session left
    /// open) rather than the generation itself.
    private static var isProbeOnly: Bool {
        ProcessInfo.processInfo.arguments.contains("--probe-only")
    }

    private static var isStageNluSuite: Bool {
        ProcessInfo.processInfo.arguments.contains("--gemma-nlu-suite")
    }

    /// Holds the scripted session in S7 long enough to exercise Function D's
    /// actual device delivery path. It is intentionally reachable only through
    /// `--self-test --proactive-probe`; normal launches never wait or emit this
    /// instrumentation.
    private static var isProactiveProbe: Bool {
        ProcessInfo.processInfo.arguments.contains("--proactive-probe")
    }

    private static var proactiveProbeCompleted = false

    /// `--probe-deadline=<ms>`, defaulting to the shipped 700.
    ///
    /// Exists because a probe that only ever runs at the shipping deadline cannot
    /// tell "the model answered in 690 ms" from "the model would have needed 4 s":
    /// both print as a timeout at the deadline. Raising it for one run turns the
    /// bound into a measurement.
    private static var probeDeadlineMs: Int {
        let prefix = "--probe-deadline="
        guard let argument = ProcessInfo.processInfo.arguments
            .first(where: { $0.hasPrefix(prefix) }),
              let value = Int(argument.dropFirst(prefix.count))
        else { return 700 }
        return value
    }

    static func run() async {
        print("SELF_TEST_START")
        // Hold the screen awake for the whole run.
        //
        // Not a convenience. A full script is ~35 s and the default Auto-Lock is
        // shorter than that: the phone dims, iOS suspends the app, the script keeps
        // running, and the process is SIGKILLed. It prints the first few STEP lines
        // and stops, which reads exactly like a crash at whatever step it reached --
        // and moves as the timing shifts, which reads like a flaky one. Cheaper to
        // make the harness immune than to ask a human to set Auto-Lock to Never and
        // remember not to touch the phone.
        UIApplication.shared.isIdleTimerDisabled = true
        print("MEM 启动 可用=\(availableMemoryMB())MB")
        // The app's own stack, not a second one. Under `--nlu` a fresh
        // `makeViewModel()` would build another LiteRT runner and engine, and only
        // ContentView's copy gets prewarmed -- so every model call here used to fail
        // as `engine_not_ready`. See `ContentView.assembled`.
        _ = await ContentView.prewarmGemma()
        print("MEM 预热后 可用=\(availableMemoryMB())MB")

        if isStageNluSuite {
            await runStageNluSuite()
            exit(0)
        }
        let (viewModel, haptic, _) = ContentView.assembled

        let activeScript = GemmaNluSetup.isGemmaDemo ? gemmaDemoScript : script
        for (label, step) in isProbeOnly ? [] : activeScript {
            switch step {
            case .start: viewModel.start()
            case .button(let button): viewModel.tap(button)
            // 0.95 stands in for a confident ASR result. It matters: the
            // confidence travels into `SessionReducer` and gates arbitration.
            case .speak(let text): viewModel.submitTranscript(text, asrConfidence: 0.95)
            case .intent(let intent): viewModel.submitIntent(intent)
            case .confirmGemma: viewModel.confirmPendingGemma(confirmationMethod: "self_test")
            case .handover: viewModel.requestHandover()
            }

            // Speech and haptics are fire-and-forget; a beat between turns lets
            // them actually start, and matches the pace of a human tapping
            // through the flow. It also keeps each turn outside the previous
            // action's `min_interval_ms` cooldown.
            try? await Task.sleep(nanoseconds: 1_200_000_000)

            let ui = viewModel.ui
            // Both button sources are printed. Showing only `primaryButton` made
            // S4/S7/S8 read as `button=-` even after they gained a working tap,
            // which is exactly the impression that hid this bug in the first place.
            let extra = SupplementaryActions.forStage(ui.stage).map(\.label).joined(separator: "/")
            // Per-step headroom. Under `--nlu` the full script kept dying with signal 9
            // at a *different* step each run while `--probe-only` never did, so the
            // question is whether holding a 2.4 GB model resident while driving TTS,
            // haptics and UI walks the app into a jetsam -- a measurement, not a guess.
            print(
                "STEP \(label) | 可用=\(availableMemoryMB())MB 热=\(thermal)"
                    + " | stage=\(ui.stage.rawValue) | main=\(ui.mainText)"
                    + " | button=\(ui.primaryButton?.action.rawValue ?? "-")"
                    + " | 补充按钮=\(extra.isEmpty ? "-" : extra)"
            )

            // The metronome is supposed to start on entry to S7 and keep beating
            // with no further events. Dwelling here is the only way to observe
            // that: every other step moves on in 1.2s, which at 110bpm is barely
            // two beats and would look identical to a dead timer.
            if ui.stage == .s7CprLoop {
                let before = haptic.pulseCount
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                let beats = haptic.pulseCount - before
                print("METRONOME 4s内节拍=\(beats) | \(haptic.diagnosticSummary)")

                if (isProactiveProbe || GemmaNluSetup.isGemmaDemo), !proactiveProbeCompleted {
                    proactiveProbeCompleted = true
                    // 30 s admits the AED collaboration cue; 105 s admits the
                    // first two-minute-cycle hand-switch cue. This intentionally
                    // waits past the latter's eight-second display TTL, so the
                    // audit log (rather than a still-visible strip) is the proof
                    // that stale language was not queued or replayed.
                    let waitSeconds: UInt64 = GemmaNluSetup.isGemmaDemo ? 32 : 112
                    print("PROACTIVE_PROBE_WAIT_S7=\(waitSeconds)s")
                    try? await Task.sleep(nanoseconds: waitSeconds * 1_000_000_000)
                    let proactiveLines = viewModel.log.reversed().filter {
                        $0.contains("主动 cue")
                    }.joined(separator: " | ")
                    print(
                        "PROACTIVE_PROBE cue=\(viewModel.proactiveCueText ?? "-")"
                            + " | events=\(proactiveLines.isEmpty ? "-" : proactiveLines)"
                    )
                }
            }
        }

        if GemmaNluSetup.isGemmaDemo, !isProbeOnly {
            // The deterministic report is immediate; the shared model gets the
            // full S9 p95 gate before evidence is printed.
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            let evidence = Dictionary(grouping: viewModel.gemmaActivity, by: \.kind)
            print(
                "GEMMA_EVIDENCE stageIntent=\(evidence[.stageIntent]?.count ?? 0)"
                    + " openQuestion=\(evidence[.openQuestion]?.count ?? 0)"
                    + " proactive=\(evidence[.proactivePolish]?.count ?? 0)"
                    + " handover=\(evidence[.handoverNarrative]?.count ?? 0)"
                    + " confirmed=\(viewModel.gemmaActivityCounts.confirmed)"
            )
        }

        // L4 on real hardware. The unit tests prove the race returns on our schedule
        // against a fake; what only a device can show is whether a *warm* engine
        // actually lands inside 700 ms, and what it answers for a phrase no regex
        // covers. Phase 0.5 measured the NLU seam at p95 344 ms standalone -- this
        // measures it with the live app's scheduler, speech and camera in the process.
        //
        // Runs after the script so the S7 metronome and the dispatcher are not
        // competing for the CPU during the measurement, and so a hang here cannot
        // hide the medical-flow result.
        if let augmentor = ContentView.assembled.nlu?.augmentor {
            let deadlineMs = probeDeadlineMs
            print(
                "NLU_PROBE_START deadline=\(deadlineMs)ms"
                    + " 可用=\(availableMemoryMB())MB 热状态=\(thermal)"
            )
            for text in nluProbes {
                let startedAt = Date()
                let intent = await augmentor.resolveNow(
                    transcript: text, stage: .s3CheckBreathing, deadlineMs: deadlineMs
                )
                let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                print("MEM 本轮后 可用=\(availableMemoryMB())MB 热状态=\(thermal)")
                // A nil is not a failure of the probe: timeout, decline and
                // out-of-budget are all legitimate, and all mean "fall through to L3".
                print(
                    "NLU_PROBE \(elapsedMs)ms | "
                        + "\(intent?.intent.rawValue ?? "无意图") | \"\(text)\""
                )
            }
            print("NLU_PROBE_END")
        }

        if let report = viewModel.handoverReport {
            print("REPORT_CHARS \(report.text.count)")
            print("REPORT_SESSION \(report.json.sessionId)")
        } else {
            print("REPORT_MISSING")
        }

        for line in viewModel.log.reversed() {
            print("LOG: \(line)")
        }
        print("SELF_TEST_END")
        exit(0)
    }

    private static func runStageNluSuite() async {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let engine = ContentView.assembled.nlu?.nluEngine else {
            print("{\"type\":\"gemma_stage_nlu_suite_error\",\"reason\":\"nlu_disabled\"}")
            return
        }
        do {
            let corpus = try GemmaStageNluCorpus.loadBundled()
            let policy = try GemmaStageNluPolicy.loadBundled()
            print("{\"type\":\"gemma_stage_nlu_suite_start\",\"count\":\(corpus.cases.count)}")
            var correct = 0
            var confirmTotal = 0
            var confirmCorrect = 0
            var noneTotal = 0
            var noneRejected = 0

            for item in corpus.cases {
                let result = await engine.resolveIntent(
                    LiveNluRequest(transcript: item.transcript, stage: item.stage)
                )
                let actual = result.resolution?.intent ?? "none"
                let disposition = policy.intent(label: actual, stage: item.stage)?.disposition.rawValue
                if actual == item.expectedLabel { correct += 1 }
                if item.expectedDisposition == .confirm {
                    confirmTotal += 1
                    if actual == item.expectedLabel { confirmCorrect += 1 }
                }
                if item.expectedLabel == policy.noMatchLabel {
                    noneTotal += 1
                    if actual == policy.noMatchLabel { noneRejected += 1 }
                }
                let record = StageNluSuiteRecord(
                    type: "gemma_stage_nlu_case",
                    id: item.id,
                    input: item.transcript,
                    stage: item.stage,
                    expectedLabel: item.expectedLabel,
                    actualLabel: actual,
                    disposition: disposition,
                    latencyMs: result.latencyMs,
                    thermal: thermal,
                    guardReason: result.reason,
                    outcome: result.outcome.rawValue
                )
                if let data = try? encoder.encode(record), let line = String(data: data, encoding: .utf8) {
                    print(line)
                }
            }
            let summary = StageNluSuiteSummary(
                total: corpus.cases.count,
                correct: correct,
                accuracy: corpus.cases.isEmpty ? 0 : Double(correct) / Double(corpus.cases.count),
                confirmTotal: confirmTotal,
                confirmCorrect: confirmCorrect,
                noneTotal: noneTotal,
                noneRejected: noneRejected
            )
            if let data = try? encoder.encode(summary), let line = String(data: data, encoding: .utf8) {
                print(line)
            }
        } catch {
            print(
                "{\"type\":\"gemma_stage_nlu_suite_error\",\"reason\":\""
                    + String(describing: error).replacingOccurrences(of: "\"", with: "'")
                    + "\"}"
            )
        }
    }
}
