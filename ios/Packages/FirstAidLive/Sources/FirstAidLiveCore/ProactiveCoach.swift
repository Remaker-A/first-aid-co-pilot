import FirstAidDomain
import Foundation

/// A low-priority, rule-owned companion reminder.
///
/// A cue is deliberately not a `GuidanceAction`: it cannot advance a medical
/// stage, issue a tool action, or replace a deterministic correction. The UI
/// may optionally ask a model to polish `templateText`, but the template is
/// always available as the safe fallback.
public struct ProactiveCue: Equatable, Sendable, Identifiable {
    public enum Kind: String, Equatable, Hashable, Sendable, CaseIterable {
        case handSwitch
        case aedReminder
        case reassure
    }

    public let id: String
    public let kind: Kind
    /// The stage at which the rule admitted this cue. Delivery must re-check
    /// that the live session is still in this same safe context.
    public let stage: AgentStage
    public let templateText: String
    public let displayText: String
    public let tone: String
    public let createdAtMs: Int64
    public let expiresAtMs: Int64

    public init(
        id: String,
        kind: Kind,
        stage: AgentStage,
        templateText: String,
        displayText: String,
        tone: String,
        createdAtMs: Int64,
        expiresAtMs: Int64
    ) {
        self.id = id
        self.kind = kind
        self.stage = stage
        self.templateText = templateText
        self.displayText = displayText
        self.tone = tone
        self.createdAtMs = createdAtMs
        self.expiresAtMs = expiresAtMs
    }

    public func isExpired(at nowMs: Int64) -> Bool {
        nowMs >= expiresAtMs
    }
}

/// The immutable inputs to one proactive-cue evaluation.
///
/// The live view model assembles this from its current stage, CPR timer and
/// camera-derived correction. Keeping it as a value makes the policy runnable
/// without a camera, microphone, state reducer, or model runtime.
public struct ProactiveSnapshot: Equatable, Sendable {
    public let stage: AgentStage
    public let cprStartedAtMs: Int64?
    public let nowMs: Int64
    public let aedAvailable: Bool
    public let visionReliable: Bool
    public let correction: CprCorrectionAdvice?
    /// The last deterministic TTS delivery. Reassurance may not begin a stable
    /// window until this has been quiet for forty-five seconds.
    public let higherPriorityGuidanceAtMs: Int64?

    public init(
        stage: AgentStage,
        cprStartedAtMs: Int64?,
        nowMs: Int64,
        aedAvailable: Bool,
        visionReliable: Bool,
        correction: CprCorrectionAdvice?,
        higherPriorityGuidanceAtMs: Int64? = nil
    ) {
        self.stage = stage
        self.cprStartedAtMs = cprStartedAtMs
        self.nowMs = nowMs
        self.aedAvailable = aedAvailable
        self.visionReliable = visionReliable
        self.correction = correction
        self.higherPriorityGuidanceAtMs = higherPriorityGuidanceAtMs
    }
}

/// The pure, low-priority policy for companion prompts during active CPR.
///
/// It intentionally owns only cue cadence. All clinical corrections continue
/// through `RuleFeedbackEngine` and `CprCorrectionAdvice`; the model and the
/// audio sink both sit outside this type.
public struct ProactiveCoach: Sendable {
    public static let cueTtlMs: Int64 = 8_000
    public static let aedDelayMs: Int64 = 30_000
    public static let handSwitchCycleMs: Int64 = 120_000
    public static let handSwitchLeadMs: Int64 = 15_000
    public static let reassuranceStableMs: Int64 = 45_000
    public static let reassuranceCooldownMs: Int64 = 120_000

    private var activeCprStartedAtMs: Int64?
    private var aedCueIssued = false
    private var handSwitchCyclesIssued: Set<Int64> = []
    private var stableSinceMs: Int64?
    private var lastReassuranceAtMs: Int64?
    /// Delivery telemetry retained by cue type. Cadence is deliberately reserved
    /// at issuance (not delivery), but the successful timestamps make the
    /// lifecycle auditable without letting failed cues reopen a stale window.
    private var deliveredAtMsByKind: [ProactiveCue.Kind: Int64] = [:]
    /// A backwards wall-clock jump must never reopen a cadence slot or cause
    /// an old cue to appear. We simply suppress policy output until the clock
    /// catches back up to the last observed instant.
    private var lastEvaluatedAtMs: Int64?

    public init() {}

    /// Produces at most one cue. Calling it repeatedly with the same snapshot
    /// never reissues a cue, even if the caller later discards that cue because
    /// speech was busy; proactive language must not be queued or replayed late.
    public mutating func evaluate(_ snapshot: ProactiveSnapshot) -> ProactiveCue? {
        guard snapshot.stage == .s7CprLoop, let startedAtMs = snapshot.cprStartedAtMs else {
            stableSinceMs = nil
            return nil
        }

        resetForNewCprSessionIfNeeded(startedAtMs)
        guard snapshot.nowMs >= startedAtMs,
              lastEvaluatedAtMs.map({ snapshot.nowMs >= $0 }) ?? true
        else {
            stableSinceMs = nil
            return nil
        }
        lastEvaluatedAtMs = snapshot.nowMs

        let elapsedMs = snapshot.nowMs - startedAtMs

        // AED arrival takes the rescue flow out of the companion lane even if
        // the reducer has not yet painted S8. Never let a low-priority nudge
        // compete with preparation/use of an available AED.
        guard !snapshot.aedAvailable else {
            stableSinceMs = nil
            return nil
        }

        if !aedCueIssued,
           elapsedMs >= Self.aedDelayMs,
           elapsedMs - Self.aedDelayMs < Self.cueTtlMs {
            aedCueIssued = true
            return cue(kind: .aedReminder, nowMs: snapshot.nowMs, suffix: "once")
        }

        if elapsedMs >= Self.handSwitchCycleMs - Self.handSwitchLeadMs {
            let cycle = (elapsedMs - (Self.handSwitchCycleMs - Self.handSwitchLeadMs))
                / Self.handSwitchCycleMs
            let cueAtMs = (Self.handSwitchCycleMs - Self.handSwitchLeadMs)
                + cycle * Self.handSwitchCycleMs
            if elapsedMs - cueAtMs < Self.cueTtlMs,
               !handSwitchCyclesIssued.contains(cycle) {
                handSwitchCyclesIssued.insert(cycle)
                return cue(kind: .handSwitch, nowMs: snapshot.nowMs, suffix: "cycle-\(cycle)")
            }
        }

        let guidanceRecentlyDelivered = snapshot.higherPriorityGuidanceAtMs.map {
            snapshot.nowMs - $0 < Self.reassuranceStableMs
        } ?? false
        guard snapshot.visionReliable, snapshot.correction?.kind == .good,
              !guidanceRecentlyDelivered
        else {
            stableSinceMs = nil
            return nil
        }

        if stableSinceMs == nil { stableSinceMs = snapshot.nowMs }
        guard let stableSinceMs, snapshot.nowMs - stableSinceMs >= Self.reassuranceStableMs else {
            return nil
        }
        guard lastReassuranceAtMs.map({ snapshot.nowMs - $0 >= Self.reassuranceCooldownMs }) ?? true else {
            return nil
        }

        lastReassuranceAtMs = snapshot.nowMs
        return cue(kind: .reassure, nowMs: snapshot.nowMs, suffix: "\(snapshot.nowMs)")
    }

    /// Records a successful presentation. Cadence is reserved when a cue is
    /// issued, not here, so a failed/expired cue cannot be replayed after its
    /// clinical moment is gone. This method intentionally remains an explicit
    /// lifecycle hook for delivery telemetry and future policy expansion.
    public mutating func markDelivered(_ cue: ProactiveCue) {
        deliveredAtMsByKind[cue.kind] = cue.createdAtMs
    }

    /// Discards an undeliverable cue. See `markDelivered(_:)`: discarding does
    /// not reopen its cadence slot.
    public mutating func discard(_: ProactiveCue) {}

    private mutating func resetForNewCprSessionIfNeeded(_ startedAtMs: Int64) {
        guard activeCprStartedAtMs != startedAtMs else { return }
        activeCprStartedAtMs = startedAtMs
        aedCueIssued = false
        handSwitchCyclesIssued = []
        stableSinceMs = nil
        lastReassuranceAtMs = nil
        deliveredAtMsByKind = [:]
        lastEvaluatedAtMs = nil
    }

    private func cue(kind: ProactiveCue.Kind, nowMs: Int64, suffix: String) -> ProactiveCue {
        let text: String
        switch kind {
        case .aedReminder:
            text = "如有旁人，请尽快取 AED；你继续按压。"
        case .handSwitch:
            text = "如有同伴，准备快速换手，尽量不停按压。"
        case .reassure:
            text = "保持这个节奏，继续按压。"
        }
        return ProactiveCue(
            id: "\(kind.rawValue)-\(nowMs)-\(suffix)",
            kind: kind,
            stage: .s7CprLoop,
            templateText: text,
            displayText: text,
            tone: "calm_firm",
            createdAtMs: nowMs,
            expiresAtMs: nowMs + Self.cueTtlMs
        )
    }
}
