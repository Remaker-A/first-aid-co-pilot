#if os(iOS)
import AVFoundation
import FirstAidDomain
import FirstAidLiveCore
import Foundation

/// Low-priority speech delivery for feature C over the same synthesizer normal
/// guidance owns. It never queues beyond the answer's five-second speech TTL.
@MainActor
public final class OpenQuestionSpeechCoordinator {
    public struct Context: Sendable {
        public let currentQuestionID: String?
        public let currentStage: AgentStage
        public let emergencyCallPresented: Bool

        public init(
            currentQuestionID: String?,
            currentStage: AgentStage,
            emergencyCallPresented: Bool
        ) {
            self.currentQuestionID = currentQuestionID
            self.currentStage = currentStage
            self.emergencyCallPresented = emergencyCallPresented
        }
    }

    private let playbackMonitor: SpeechPlaybackMonitor
    private let clock: Clock
    private var pending: [UUID: Task<Void, Never>] = [:]
    private var activeQuestionID: String?
    private var observerID: UUID?

    public init(playbackMonitor: SpeechPlaybackMonitor, clock: Clock = SystemClock()) {
        self.playbackMonitor = playbackMonitor
        self.clock = clock
        observerID = playbackMonitor.addSpeakingObserver { [weak self] speaking in
            guard !speaking else { return }
            self?.activeQuestionID = nil
        }
    }

    deinit {
        if let observerID { playbackMonitor.removeSpeakingObserver(observerID) }
    }

    public func schedule(
        text: String,
        ticket: OpenQuestionSpeechTicket,
        context: @escaping @MainActor () -> Context
    ) {
        guard !text.isEmpty else { return }
        let taskID = UUID()
        pending[taskID] = Task { [weak self] in
            guard let self else { return }
            defer { self.pending.removeValue(forKey: taskID) }

            while !Task.isCancelled {
                let current = context()
                // Identity, stage, tool sheet and expiry are terminal failures,
                // not reasons to replay later.
                guard ticket.questionID == current.currentQuestionID,
                      ticket.stage == current.currentStage,
                      !current.emergencyCallPresented,
                      self.clock.nowMs() <= ticket.expiresAtMs else { return }

                if OpenQuestionSpeechPolicy.canStart(
                    ticket,
                    currentQuestionID: current.currentQuestionID,
                    currentStage: current.currentStage,
                    nowMs: self.clock.nowMs(),
                    isSpeaking: self.playbackMonitor.isSpeakingNow,
                    emergencyCallPresented: current.emergencyCallPresented
                ), self.activeQuestionID == nil,
                   !LiveAudioSession.shared.isInterrupted,
                   LiveAudioSession.shared.activateForPlayback() {
                    // Re-check after audio-session activation; critical guidance
                    // can start during that call.
                    guard !self.playbackMonitor.isSpeakingNow else { continue }
                    let utterance = AVSpeechUtterance(string: text)
                    utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
                    self.activeQuestionID = ticket.questionID
                    self.playbackMonitor.reservePlayback(for: utterance)
                    self.playbackMonitor.synthesizer.speak(utterance)
                    return
                }

                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    /// Cancels queued answer speech. If the synthesizer is currently speaking a
    /// question utterance, stop it before the next critical dispatch is made.
    public func cancelAll() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
        if activeQuestionID != nil {
            playbackMonitor.synthesizer.stopSpeaking(at: .immediate)
        }
        activeQuestionID = nil
    }
}
#endif
