#if os(iOS)
import AVFoundation
import FirstAidLiveCore
import Foundation
import Speech

/// Continuous Chinese speech recognition for the duration of a rescue.
///
/// Three things make this harder than the usual "tap to dictate" recogniser, and
/// each one is a design constraint below rather than an afterthought:
///
/// 1. **It runs for minutes, not seconds.** `SFSpeechRecognitionTask` stops on its
///    own after roughly a minute (and again on every endpoint it detects), so a
///    session that outlives one task has to start fresh tasks transparently.
/// 2. **The speaker is talking to the microphone.** The coach speaks guidance
///    through the same device that is listening, so its own "他没有正常呼吸" comes
///    back as a recognition result. `setCoachSpeaking(_:)` stops feeding audio for
///    the duration, and `AsrFinalGate` catches whatever still slips through.
/// 3. **A rescuer cannot retry.** Anything recoverable -- a task ending, an audio
///    interruption from an incoming call -- has to recover itself, silently.
@MainActor
public final class SpeechRecognizerService: NSObject {

    // MARK: - Configuration

    public struct Options: Sendable {
        public var locale: Locale
        /// Keep recognition on the device.
        ///
        /// Privacy is the stated reason in the usage strings ("语音只在本机处理"),
        /// but reliability is the bigger one: a rescue happens wherever the patient
        /// collapsed, which is frequently somewhere with no usable signal. Server
        /// recognition would stall exactly when it matters.
        ///
        /// Honoured only when `SFSpeechRecognizer.supportsOnDeviceRecognition` is
        /// true; otherwise the service degrades to server recognition and reports
        /// it through `isOnDevice` so the UI can say so.
        public var requireOnDevice: Bool
        public var addsPunctuation: Bool
        /// Hardware echo cancellation on the input node.
        ///
        /// Off by default, deliberately. It is the most direct answer to problem 2
        /// above, but enabling it changes the input node's format and gain profile,
        /// and an unverified audio change on the one path that must work during a
        /// resuscitation is the wrong default. The shipped defence is the
        /// deterministic pair (`setCoachSpeaking` + `AsrFinalGate`); this is the
        /// first thing to A/B once there is a device to measure on.
        public var echoCancellationEnabled: Bool
        public var endpointConfiguration: SpeechEndpointConfiguration

        public init(
            locale: Locale = Locale(identifier: "zh-CN"),
            requireOnDevice: Bool = true,
            addsPunctuation: Bool = false,
            echoCancellationEnabled: Bool = false,
            endpointConfiguration: SpeechEndpointConfiguration = .default
        ) {
            self.locale = locale
            self.requireOnDevice = requireOnDevice
            self.addsPunctuation = addsPunctuation
            self.echoCancellationEnabled = echoCancellationEnabled
            self.endpointConfiguration = endpointConfiguration
        }
    }

    public typealias Availability = SpeechRecognitionAvailability

    // MARK: - Outputs

    /// The in-flight hypothesis. Display only -- never reduced. It changes on
    /// almost every audio buffer and is frequently wrong mid-utterance.
    public var onPartial: ((String) -> Void)?

    /// A finalised utterance and its measured confidence.
    ///
    /// `confidence` is nil when the recogniser scored nothing; see `AsrConfidence`
    /// for why that is reported as nil rather than 0. **Callers must gate this
    /// through `AsrFinalGate` before reducing it** -- this service deliberately
    /// does not, because the gate also needs the resolved intent, which only the
    /// session layer can produce.
    public var onFinal: ((SpeechRecognitionFinal) -> Void)?

    /// Fine-grained half-duplex state for the VoiceDock. `MicState` remains the
    /// separate clinical self-hearing gate.
    public var onPhaseChange: ((VoiceTurnPhase) -> Void)?

    /// A single utterance failed to finalise but the recogniser remains usable.
    /// The session layer turns this into an audible, stage-owned clarification.
    public var onRecoverableTurnFailure: ((UInt64, SpeechRecoverableFailureReason) -> Void)?

    public var onStateChange: ((MicState) -> Void)?

    /// Human-readable diagnostics for the on-screen log. Carries the measured
    /// confidence on every final, which is the only way to find out whether this
    /// hardware scores utterances at all -- if it reports 0 for everything, spoken
    /// facts are silently unscored and the S2 critical bypass can never fire.
    public var onDiagnostic: ((String) -> Void)?

    /// A recognition failure the rescuer needs told about, in words.
    ///
    /// Distinct from `onDiagnostic`, which feeds the developer log: this one is
    /// for the error banner. Distinct from `onStateChange(.error)` too, which
    /// carries the fact of a failure but not its cause.
    public var onFailure: ((String) -> Void)?

    public private(set) var micState: MicState = .off {
        didSet {
            guard micState != oldValue else { return }
            onStateChange?(micState)
        }
    }

    /// Whether the active recogniser is running on-device. Read after `start()`.
    public private(set) var isOnDevice = false

    /// Proof that audio is reaching the recogniser, for the diagnostics sheet.
    ///
    /// A microphone that says 「聆听中」 and never produces a word has two
    /// completely different causes -- no audio arriving, or audio arriving and
    /// the recogniser returning nothing -- and on a device with no console there
    /// was no way to tell them apart. `appended` rising with a non-zero `peak`
    /// rules the first one out in about a second.
    public var audioFlow: SpeechAudioFlow { bridge.stats() }

    /// Whether the feed is currently muted because the coach is speaking.
    public var isMutedForPlayback: Bool { bridge.isMuted }

    // MARK: - Internals

    private let options: Options
    private let recognizer: SFSpeechRecognizer?
    private let audioEngine = AVAudioEngine()
    private let bridge = AudioBridge()
    private let terminalPartialCandidate: TerminalPartialCandidate

    private var task: SFSpeechRecognitionTask?
    private var lifecycle = SpeechTurnLifecycle()
    private var endpointPollTask: Task<Void, Never>?
    private var finalizationWatchdogTask: Task<Void, Never>?
    private var responseGraceTask: Task<Void, Never>?
    private var responseWatchdogTask: Task<Void, Never>?
    private var coachSpeaking = false
    private var interactionSuspended = false
    private var partialUpdateCount = 0
    private var lastPartialText = ""
    private var lastPartialChangedAtMs: Int64?
    private var endpointAtMs: Int64?
    private var finalDeliveredAtMs: Int64?
    private var responseReadyAtMs: Int64?
    /// What the caller asked for, as opposed to whether audio is currently
    /// flowing. `rotateTask` and interruption recovery both key off this.
    private var wantsToListen = false
    private var tapInstalled = false
    /// Consecutive task failures with no successful result in between. Guards
    /// against a restart loop when the recogniser is broken rather than merely
    /// finished.
    private var consecutiveFailures = 0
    private var interruptionObserver: NSObjectProtocol?
    /// When the current utterance first produced a partial. Cleared on each final.
    private var firstPartialAt: Date?
    /// Bumped on every teardown so a callback from a task we already replaced can
    /// be recognised and dropped.
    ///
    /// `SFSpeechRecognitionTask.cancel()` is asynchronous: the cancelled task
    /// still delivers its terminal error, and it arrives *after* the replacement
    /// task is live. Without this guard that stale error spent a slot in the
    /// failure budget and, worse, scheduled another rotation -- which cancelled
    /// the healthy task 250 ms after creating it. A task that short never
    /// survives long enough to report a partial, so the symptom was a permanently
    /// 「聆听中」 microphone that recognised nothing.
    private var taskGeneration = 0
    /// Set once the on-device model has proved unusable, so `rotateTask` stops
    /// asking for it. Not an option: it is a fact discovered at runtime.
    private var onDeviceUnavailable = false

    private static let maxConsecutiveFailures = 3
    private static let restartDelayNs: UInt64 = 250_000_000
    private static let endpointPollNs: UInt64 = 50_000_000

    public init(options: Options = Options()) {
        self.options = options
        self.recognizer = SFSpeechRecognizer(locale: options.locale)
        self.terminalPartialCandidate = TerminalPartialCandidate(
            minimumStableMs: options.endpointConfiguration.trailingSilenceMs
        )
        super.init()
        observeInterruptions()
    }

    deinit {
        // Safe from any thread; the rest of teardown belongs to `stop()`, which
        // the owner calls. NotificationCenter removal is the one piece that must
        // not be missed even if it does not.
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    // MARK: - Authorisation

    /// Asks for both permissions the microphone path needs.
    ///
    /// Two separate grants: speech recognition (`SFSpeechRecognizer`) and the
    /// microphone itself (`AVAudioSession`). Having one and not the other is a
    /// perfectly reachable state, and it fails at `start()` with a much less
    /// obvious error, so both are resolved here.
    public func authorize() async -> Availability {
        guard recognizer != nil else {
            return .unavailable("设备不支持 \(options.locale.identifier) 语音识别")
        }

        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        switch speechStatus {
        case .authorized: break
        case .denied: return .denied("语音识别权限被拒绝，请在设置中开启")
        case .restricted: return .denied("此设备不允许语音识别")
        case .notDetermined: return .denied("语音识别权限未确定")
        @unknown default: return .denied("语音识别权限状态未知")
        }

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else { return .denied("麦克风权限被拒绝，请在设置中开启") }

        guard recognizer?.isAvailable == true else {
            return .unavailable("语音识别暂时不可用")
        }
        return .ready
    }

    // MARK: - Lifecycle

    public func start() {
        guard !wantsToListen else { return }
        guard let recognizer, recognizer.isAvailable else {
            fail("语音识别不可用")
            return
        }

        wantsToListen = true
        consecutiveFailures = 0

        do {
            try configureAudioSession()
            try startEngineIfNeeded()
        } catch {
            fail("音频启动失败: \(error.localizedDescription)")
            return
        }

        apply(lifecycle.startListening())
        updatePlaybackBlock()
    }

    public func stop() {
        wantsToListen = false
        cancelTimers()
        apply(lifecycle.stop())

        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        audioEngine.stop()
        // Hands the session back to playback rather than deactivating it: the
        // metronome and the spoken guidance both outlive the microphone.
        LiveAudioSession.shared.endRecording()
        micState = .off
        publishPhase()
    }

    /// Called when the coach starts and stops speaking.
    ///
    /// Stops appending audio rather than tearing the engine down. Restarting
    /// `AVAudioEngine` per utterance costs about a tenth of a second and swallows
    /// the first syllable of whatever the rescuer says next -- which, at S2, could
    /// be the "没" of "没有反应".
    public func setCoachSpeaking(_ speaking: Bool) {
        let changed = speaking != coachSpeaking
        coachSpeaking = speaking
        if changed, speaking, let responseReadyAtMs {
            onDiagnostic?(
                "ASR responseReady→ttsDidStart=\(Self.monotonicMs() - responseReadyAtMs)ms"
            )
        }
        updatePlaybackBlock()
    }

    /// Holds the microphone across a modal interaction such as the 120 call
    /// sheet. Kept separate from synthesizer playback so a `didFinish` callback
    /// cannot resume listening while the sheet still covers the workflow.
    public func setInteractionSuspended(_ suspended: Bool) {
        interactionSuspended = suspended
        updatePlaybackBlock()
    }

    private func updatePlaybackBlock() {
        let blocked = coachSpeaking || interactionSuspended
        bridge.setMuted(blocked)
        guard wantsToListen else { return }
        if blocked {
            responseGraceTask?.cancel()
            responseGraceTask = nil
            responseWatchdogTask?.cancel()
            responseWatchdogTask = nil
            if lifecycle.phase != .speaking {
                apply(lifecycle.playbackStarted())
            }
            micState = .speaking
            publishPhase()
            return
        }

        guard lifecycle.phase == .speaking else { return }
        lifecycle.playbackEnded()
        publishPhase()
        apply(lifecycle.cooldownExpired())
        if !coachSpeaking {
            onDiagnostic?("ASR ttsTail→listening=0ms")
        }
    }

    /// Signals that the semantic pipeline has either scheduled its immediate
    /// response or deliberately chosen not to speak. A short grace catches the
    /// synthesizer's asynchronous `didStart`; otherwise listening resumes.
    public func markResponseReady(for turnID: UInt64) {
        lifecycle.responseReady(turnID: turnID)
        guard lifecycle.phase == .awaitingResponse else { return }
        let nowMs = Self.monotonicMs()
        responseReadyAtMs = nowMs
        if let finalDeliveredAtMs {
            onDiagnostic?(
                "ASR final→responseReady=\(nowMs - finalDeliveredAtMs)ms turn=\(turnID)"
            )
        }
        responseWatchdogTask?.cancel()
        responseWatchdogTask = nil
        responseGraceTask?.cancel()
        let delay = UInt64(options.endpointConfiguration.responseStartGraceMs) * 1_000_000
        responseGraceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, self.wantsToListen else { return }
            self.responseGraceTask = nil
            self.apply(self.lifecycle.responseStartGraceExpired())
        }
    }

    /// A user action or critical output supersedes an in-flight voice fragment.
    public func cancelCurrentTurn(reason: SpeechTurnCancellationReason) {
        guard wantsToListen else { return }
        onDiagnostic?(
            "ASR turn_cancelled: turn=\(lifecycle.activeTurnID.map(String.init) ?? "-")"
                + " reason=\(reason.rawValue)"
        )
        let wasSpeaking = lifecycle.phase == .speaking
        apply(lifecycle.stop())
        if wasSpeaking {
            apply(lifecycle.playbackStarted())
        } else {
            apply(lifecycle.startListening())
        }
    }

    // MARK: - Audio

    /// Delegated to `LiveAudioSession` rather than configured here, because the
    /// metronome wants the same session for output and the two must not overwrite
    /// each other's category.
    private func configureAudioSession() throws {
        guard LiveAudioSession.shared.activateForRecording() else {
            throw NSError(
                domain: "FirstAidLive.Speech", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "无法配置录音音频会话"]
            )
        }
    }

    private func startEngineIfNeeded() throws {
        guard !audioEngine.isRunning else { return }
        let input = audioEngine.inputNode

        if options.echoCancellationEnabled {
            // Best-effort: a failure here degrades to the gate-only defence,
            // which is the shipped behaviour anyway.
            try? input.setVoiceProcessingEnabled(true)
        }

        // Read the format *after* any voice-processing change -- enabling it
        // rewrites the node's format, and a tap installed with the stale one
        // throws at runtime.
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            throw NSError(
                domain: "FirstAidLive.Speech", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "输入设备采样率为 0（麦克风被占用？）"]
            )
        }

        if tapInstalled {
            input.removeTap(onBus: 0)
            tapInstalled = false
        }
        // The tap block runs on a realtime audio thread. It captures `bridge`
        // and nothing else on purpose: `bridge` is the only member safe to touch
        // from there, and reaching for `self` would hop the main actor on every
        // buffer.
        let bridge = self.bridge
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            bridge.append(buffer)
        }
        tapInstalled = true

        audioEngine.prepare()
        try audioEngine.start()
    }

    // MARK: - Recognition task

    /// Starts the recognition task named by the pure lifecycle. No previous
    /// utterance may survive this boundary: response playback always resumes
    /// through a fresh request rather than joining speech from both sides of it.
    private func beginRecognition(turnID: UInt64) {
        guard wantsToListen, lifecycle.phase == .listening,
              lifecycle.activeTurnID == turnID, let recognizer else { return }
        cancelRecognitionTask()
        bridge.resetEndpoint(configuration: options.endpointConfiguration)
        firstPartialAt = nil
        partialUpdateCount = 0
        lastPartialText = ""
        lastPartialChangedAtMs = nil
        endpointAtMs = nil
        finalDeliveredAtMs = nil
        responseReadyAtMs = nil
        onPartial?("")

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if options.requireOnDevice, !onDeviceUnavailable, recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
            isOnDevice = true
        } else {
            isOnDevice = false
            if options.requireOnDevice, !onDeviceUnavailable {
                onDiagnostic?("⚠️ 本机离线识别不可用，已降级为服务器识别")
            }
        }
        if #available(iOS 16.0, *) {
            request.addsPunctuation = options.addsPunctuation
        }
        // Everything a rescuer says to this app is a short phrase --
        // 「他没有反应」, 「开始」, 「AED 到了」 -- not free dictation. `.search` is
        // the hint for short utterances and endpoints sooner than the default,
        // which is the single biggest lever on how long the coach appears to sit
        // there after the rescuer stops talking. How much sooner is hardware
        // behaviour, so `speechLatencyMs` below measures it rather than assuming.
        request.taskHint = .search

        bridge.installRequest(request)
        micState = bridge.isMuted ? .speaking : .listening
        publishPhase()

        let generation = taskGeneration
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            // Callbacks arrive off the main actor.
            Task { @MainActor [weak self] in
                self?.handle(result: result, error: error, generation: generation)
            }
        }
        startEndpointPolling()
    }

    private func handle(
        result: SFSpeechRecognitionResult?, error: Error?, generation: Int
    ) {
        // A task we have already torn down. Its result is stale and its error is
        // our own cancellation; acting on either would fight the live task.
        guard generation == taskGeneration else { return }

        if let result {
            let text = result.bestTranscription.formattedString
            if result.isFinal {
                consecutiveFailures = 0
                handleFinal(result)
                firstPartialAt = nil
                return
            } else if !text.isEmpty {
                // A partial is proof the whole path works -- audio in, words out
                // -- so it clears the budget just as a final does. Resetting only
                // on finals meant a stretch of speech that never endpointed could
                // still accumulate strikes from unrelated task errors.
                consecutiveFailures = 0
                // Stamped on the first partial of an utterance, so the diagnostic
                // on the final measures what the rescuer actually experiences:
                // from "the phone had heard something" to "the coach reacted".
                if firstPartialAt == nil { firstPartialAt = Date() }
                let nowMs = Self.monotonicMs()
                if text != lastPartialText {
                    partialUpdateCount += 1
                    lastPartialText = text
                    lastPartialChangedAtMs = nowMs
                }
                lifecycle.notePartial()
                bridge.notePartial(text, atMs: nowMs)
                publishPhase()
                onPartial?(text)
            }
        }

        guard let error, wantsToListen else { return }
        if result?.isFinal != true {
            let failure = error as NSError
            // Logged unconditionally, including the benign ones. This channel
            // used to be silent: the only thing that reached the run log was a
            // successful final, so a recogniser that returned nothing but errors
            // was indistinguishable from one that was never fed any audio.
            onDiagnostic?(
                AsrErrorPolicy.describe(
                    domain: failure.domain, code: failure.code,
                    message: failure.localizedDescription
                )
            )

            switch AsrErrorPolicy.action(for: failure, isOnDevice: isOnDevice) {
            case .rotateQuietly:
                // Silence and self-inflicted cancellations. Not failures, and
                // charging them to the budget is what used to stop the
                // microphone three quiet stretches into a resuscitation.
                break

            case .fallBackToServer:
                onDeviceUnavailable = true
                consecutiveFailures = 0
                onDiagnostic?("⚠️ 本机离线模型不可用（未下载中文听写？），改用服务器识别")

            case .countAsFailure:
                consecutiveFailures += 1
                if consecutiveFailures >= Self.maxConsecutiveFailures {
                    fail(
                        "语音识别连续失败 \(consecutiveFailures) 次，已停止"
                            + "（最后一次：\(failure.domain) \(failure.code)）"
                    )
                    return
                }
            }
        }

        retireEndedTask()
        let effects = lifecycle.recognitionEndedWithoutFinal()
        if effects.contains(where: {
            if case .startRecognition = $0 { return true }
            return false
        }) {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: Self.restartDelayNs)
                guard let self, self.wantsToListen else { return }
                self.apply(effects)
            }
        } else {
            apply(effects)
        }
    }

    private func handleFinal(_ result: SFSpeechRecognitionResult) {
        let transcript = result.bestTranscription
        let text = transcript.formattedString
        let turnID = lifecycle.activeTurnID
        let segments = transcript.segments.map {
            AsrConfidence.Segment(confidence: Double($0.confidence), duration: $0.duration)
        }
        let confidence = AsrConfidence.weightedMean(segments)

        guard let turnID,
              let final = terminalPartialCandidate.final(
                  turnID: turnID,
                  terminalText: text,
                  lastPartial: lastPartialText,
                  lastPartialChangedAtMs: lastPartialChangedAtMs,
                  endpointAtMs: endpointAtMs,
                  confidence: confidence
              )
        else {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onDiagnostic?(
                    "ASR terminal_empty: turn=\(turnID.map(String.init) ?? "-")"
                        + " partialChars=\(lastPartialText.count)"
                )
                onDiagnostic?(
                    "ASR terminal_recovery_no_candidate: turn=\(turnID.map(String.init) ?? "-")"
                )
            }
            retireEndedTask()
            apply(lifecycle.recognitionEndedWithoutFinal())
            return
        }

        if final.origin == .terminalPartialRecovery {
            let stableMs = if let lastPartialChangedAtMs, let endpointAtMs,
                              endpointAtMs >= lastPartialChangedAtMs {
                endpointAtMs - lastPartialChangedAtMs
            } else {
                Int64(0)
            }
            onDiagnostic?(
                "ASR terminal_empty: turn=\(turnID) partialChars=\(lastPartialText.count)"
            )
            onDiagnostic?(
                "ASR terminal_recovery_candidate: turn=\(turnID)"
                    + " chars=\(final.text.count) stable=\(stableMs)ms"
            )
        }

        let latency = firstPartialAt.map { Int(Date().timeIntervalSince($0) * 1000) }
        let endpointToFinal = bridge.endpointAgeMs(atMs: Self.monotonicMs())
        let flow = bridge.stats()
        onDiagnostic?(
            "ASR final: \"\(final.text)\" conf="
                + (final.confidence.map { String(format: "%.2f", $0) } ?? "未评分")
                + " origin=\(final.origin.rawValue)"
                + " segs=\(segments.count) onDevice=\(isOnDevice)"
                + " partials=\(partialUpdateCount) finalChars=\(final.text.count)"
                + " audio=\(flow.currentTurnAudioMs)ms"
                + " noiseRms=\(String(format: "%.4f", flow.noiseFloorRms))"
                + " activity→endpoint=\(flow.lastActivityToEndpointMs.map { "\($0)ms" } ?? "?")"
                + " partial→final=\(latency.map { "\($0)ms" } ?? "?")"
                + " endpoint→final=\(endpointToFinal.map { "\($0)ms" } ?? "?")"
        )
        retireEndedTask()
        apply(
            lifecycle.finalReceived(
                text: final.text,
                confidence: final.confidence,
                origin: final.origin
            )
        )
    }

    private func cancelRecognitionTask() {
        guard task != nil || bridge.hasRequest else { return }
        // Before the cancel, not after: the cancellation error can be delivered
        // synchronously, and it must already be stale by the time it lands.
        taskGeneration &+= 1
        bridge.finishCurrentRequest()
        task?.cancel()
        task = nil
        endpointPollTask?.cancel()
        endpointPollTask = nil
        finalizationWatchdogTask?.cancel()
        finalizationWatchdogTask = nil
    }

    private func retireEndedTask() {
        taskGeneration &+= 1
        bridge.finishCurrentRequest()
        task = nil
        endpointPollTask?.cancel()
        endpointPollTask = nil
        finalizationWatchdogTask?.cancel()
        finalizationWatchdogTask = nil
    }

    private func gracefullyFinishRecognition(turnID: UInt64) {
        guard wantsToListen, lifecycle.activeTurnID == turnID else { return }
        endpointPollTask?.cancel()
        endpointPollTask = nil
        let nowMs = Self.monotonicMs()
        endpointAtMs = nowMs
        bridge.markEndpoint(atMs: nowMs)
        bridge.finishCurrentRequest()
        task?.finish()
        publishPhase()
        onDiagnostic?(
            "ASR endpoint: turn=\(turnID)"
                + " trailing=\(options.endpointConfiguration.trailingSilenceMs)ms"
                + " finalizer=endAudio+finish"
        )

        finalizationWatchdogTask?.cancel()
        let delay = UInt64(options.endpointConfiguration.finalizationTimeoutMs) * 1_000_000
        finalizationWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, self.wantsToListen,
                  self.lifecycle.phase == .finalizing,
                  self.lifecycle.activeTurnID == turnID else { return }
            self.finalizationWatchdogTask = nil
            self.onDiagnostic?("ASR final_timeout: turn=\(turnID)")
            self.retireEndedTask()
            self.apply(self.lifecycle.finalTimedOut())
        }
    }

    private func startEndpointPolling() {
        endpointPollTask?.cancel()
        endpointPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.endpointPollNs)
                guard let self, self.wantsToListen else { return }
                let eligible = !self.bridge.isMuted && !LiveAudioSession.shared.isInterrupted
                if self.bridge.shouldFinishEndpoint(
                    atMs: Self.monotonicMs(), isEligible: eligible
                ) {
                    self.apply(self.lifecycle.endpointDetected())
                    return
                }
            }
        }
    }

    private func apply(_ effects: [SpeechTurnEffect]) {
        publishPhase()
        for effect in effects {
            switch effect {
            case .startRecognition(let turnID):
                beginRecognition(turnID: turnID)
            case .finishRecognition(let turnID):
                gracefullyFinishRecognition(turnID: turnID)
            case .cancelRecognition:
                cancelRecognitionTask()
                onPartial?("")
            case .deliverFinal(let final):
                finalDeliveredAtMs = Self.monotonicMs()
                scheduleResponseWatchdog(turnID: final.turnID)
                onFinal?(final)
            case .recoverableFailure(let turnID, let reason):
                scheduleResponseWatchdog(turnID: turnID)
                onRecoverableTurnFailure?(turnID, reason)
            }
        }
        publishPhase()
    }

    private func scheduleResponseWatchdog(turnID: UInt64) {
        responseWatchdogTask?.cancel()
        let delay = UInt64(options.endpointConfiguration.responseWatchdogMs) * 1_000_000
        responseWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, self.wantsToListen,
                  self.lifecycle.phase == .awaitingResponse,
                  self.lifecycle.activeTurnID == turnID else { return }
            self.responseWatchdogTask = nil
            self.onDiagnostic?("ASR response_watchdog: turn=\(turnID)")
            self.apply(self.lifecycle.responseWatchdogExpired())
        }
    }

    private func publishPhase() {
        onPhaseChange?(lifecycle.phase)
    }

    private func cancelTimers() {
        endpointPollTask?.cancel()
        finalizationWatchdogTask?.cancel()
        responseGraceTask?.cancel()
        responseWatchdogTask?.cancel()
        endpointPollTask = nil
        finalizationWatchdogTask = nil
        responseGraceTask = nil
        responseWatchdogTask = nil
    }

    private static func monotonicMs() -> Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }

    private func fail(_ message: String) {
        wantsToListen = false
        cancelTimers()
        apply(lifecycle.fail())
        micState = .error
        publishPhase()
        onDiagnostic?("❌ \(message)")
        // Also raised to the screen, not just the log. `micState == .error` only
        // turns the voice button red; on its own it tells the rescuer that
        // something is wrong and nothing about what, which is the state a
        // simulator (no audio input) or a revoked permission leaves them in.
        onFailure?(message)
    }

    // MARK: - Interruptions

    /// A phone call, a Siri invocation, or another app grabbing the session all
    /// stop the engine without stopping us. Without this the microphone goes dead
    /// for the rest of the rescue and nothing on screen says why.
    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleInterruption(notification)
            }
        }
    }

    private func handleInterruption(_ notification: Notification) {
        guard
            let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: raw)
        else { return }

        switch type {
        case .began:
            cancelTimers()
            apply(lifecycle.stop())
            audioEngine.stop()
            micState = wantsToListen ? .error : .off
            publishPhase()
            onDiagnostic?("音频被中断（来电或其他应用占用）")

        case .ended:
            guard wantsToListen else { return }
            let optionsRaw = notification.userInfo?[
                AVAudioSessionInterruptionOptionKey
            ] as? UInt ?? 0
            guard AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            else {
                onDiagnostic?("音频中断结束，但系统不允许自动恢复")
                return
            }
            do {
                try configureAudioSession()
                try startEngineIfNeeded()
                apply(lifecycle.startListening())
                updatePlaybackBlock()
                onDiagnostic?("音频已恢复")
            } catch {
                fail("音频恢复失败: \(error.localizedDescription)")
            }

        @unknown default:
            return
        }
    }
}

extension SpeechRecognizerService: LiveSpeechRecognizing {}

// MARK: - Audio thread bridge

/// Counters proving audio is (or is not) reaching the recogniser.
///
/// File scope rather than nested inside `SpeechRecognizerService`, which is
/// `@MainActor`: this is written from a realtime audio thread, and nesting it
/// invites the enclosing isolation to be inferred onto it.
public struct SpeechAudioFlow: Equatable, Sendable {
    /// Buffers handed to the recognition request.
    public var appended: Int = 0
    /// Buffers dropped because the coach was speaking.
    public var droppedWhileMuted: Int = 0
    /// Peak sample magnitude of the most recent buffer, 0...1. Always 0 for a
    /// non-float input format, which no current device produces.
    public var peak: Float = 0
    /// RMS of the most recent buffer and cumulative unmuted audio duration.
    public var rms: Double = 0
    public var appendedAudioMs: Int = 0
    public var currentTurnAudioMs: Int = 0
    public var noiseFloorRms: Double = 0.005
    public var lastActivityToEndpointMs: Int?

    public init(
        appended: Int = 0,
        droppedWhileMuted: Int = 0,
        peak: Float = 0,
        rms: Double = 0,
        appendedAudioMs: Int = 0,
        currentTurnAudioMs: Int = 0,
        noiseFloorRms: Double = 0.005,
        lastActivityToEndpointMs: Int? = nil
    ) {
        self.appended = appended
        self.droppedWhileMuted = droppedWhileMuted
        self.peak = peak
        self.rms = rms
        self.appendedAudioMs = appendedAudioMs
        self.currentTurnAudioMs = currentTurnAudioMs
        self.noiseFloorRms = noiseFloorRms
        self.lastActivityToEndpointMs = lastActivityToEndpointMs
    }
}

/// The only object the audio tap touches.
///
/// Exists because the tap block runs on a realtime thread while everything else
/// here is main-actor isolated. Both fields it guards change from the main actor
/// (the request on task rotation, the mute flag when the coach speaks) and are
/// read from the audio thread on every buffer, so both need a lock -- and the
/// lock has to be uncontended and non-allocating, which `NSLock` around two
/// property accesses is.
private final class AudioBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var muted = false
    private var flow = SpeechAudioFlow()
    private var endpoint = SpeechEndpointDetector()
    private var endpointAtMs: Int64?

    func stats() -> SpeechAudioFlow {
        lock.lock()
        defer { lock.unlock() }
        return flow
    }

    var isMuted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return muted
    }

    var hasRequest: Bool {
        lock.lock()
        defer { lock.unlock() }
        return request != nil
    }

    func installRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock()
        let previous = request
        request = newRequest
        lock.unlock()
        // Outside the lock: `endAudio` can call back synchronously.
        previous?.endAudio()
    }

    func finishCurrentRequest() {
        lock.lock()
        let previous = request
        request = nil
        lock.unlock()
        previous?.endAudio()
    }

    func resetEndpoint(configuration: SpeechEndpointConfiguration) {
        lock.lock()
        endpoint = SpeechEndpointDetector(configuration: configuration)
        endpointAtMs = nil
        flow.currentTurnAudioMs = 0
        flow.noiseFloorRms = endpoint.estimatedNoiseFloorRms
        flow.lastActivityToEndpointMs = nil
        lock.unlock()
    }

    func notePartial(_ text: String, atMs: Int64) {
        lock.lock()
        endpoint.notePartial(text, atMs: atMs)
        lock.unlock()
    }

    func shouldFinishEndpoint(atMs: Int64, isEligible: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return endpoint.shouldFinish(atMs: atMs, isEligible: isEligible)
    }

    func markEndpoint(atMs: Int64) {
        lock.lock()
        endpointAtMs = atMs
        flow.lastActivityToEndpointMs = endpoint.lastActivityAgeMs(atMs: atMs)
        lock.unlock()
    }

    func endpointAgeMs(atMs: Int64) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard let endpointAtMs, atMs >= endpointAtMs else { return nil }
        return Int(atMs - endpointAtMs)
    }

    func setMuted(_ newValue: Bool) {
        lock.lock()
        muted = newValue
        lock.unlock()
    }

    /// Drops the buffer entirely while muted rather than appending silence.
    /// Playback is a hard turn boundary; the main-actor lifecycle starts a fresh
    /// request after the synthesizer's echo tail.
    func append(_ buffer: AVAudioPCMBuffer) {
        // Outside the lock, and strided: this runs on a realtime audio thread on
        // every buffer, so it gets a few dozen comparisons and no allocation.
        let levels = Self.levels(of: buffer)
        let sampleRate = buffer.format.sampleRate
        let durationMs = sampleRate > 0
            ? max(1, Int((Double(buffer.frameLength) / sampleRate) * 1_000))
            : 0
        let nowMs = Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)

        lock.lock()
        let target = muted ? nil : request
        if muted {
            flow.droppedWhileMuted &+= 1
        } else {
            flow.appended &+= 1
            flow.appendedAudioMs &+= durationMs
            if target != nil {
                endpoint.noteAudio(rms: levels.rms, durationMs: durationMs, atMs: nowMs)
                flow.currentTurnAudioMs = endpoint.capturedAudioDurationMs
                flow.noiseFloorRms = endpoint.estimatedNoiseFloorRms
            }
        }
        flow.peak = levels.peak
        flow.rms = levels.rms
        lock.unlock()

        target?.append(buffer)
    }

    /// Loudest sample in the buffer, so the diagnostics sheet can tell a
    /// microphone that is delivering silence from one that is not delivering.
    private static func levels(of buffer: AVAudioPCMBuffer) -> (peak: Float, rms: Double) {
        guard let channel = buffer.floatChannelData?[0] else { return (0, 0) }
        let frames = Int(buffer.frameLength)
        var highest: Float = 0
        var sumSquares: Double = 0
        var samples = 0
        var index = 0
        while index < frames {
            let sample = channel[index]
            highest = max(highest, abs(sample))
            sumSquares += Double(sample * sample)
            samples += 1
            index += 16
        }
        let rms = samples > 0 ? sqrt(sumSquares / Double(samples)) : 0
        return (highest, rms)
    }
}
#endif
