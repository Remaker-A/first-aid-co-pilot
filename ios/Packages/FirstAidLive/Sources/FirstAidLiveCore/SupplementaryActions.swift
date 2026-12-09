import FirstAidDomain
import Foundation

/// Taps for the stages the state machine advances but offers no button for.
///
/// `buildStateAction` attaches a `primary_button` at S1, S2, S3, S5 and S6 only.
/// Three of the remaining stages still expect an event before anything moves:
///
/// - **S4 (疑似心脏骤停)** advances to S5 on *any* event once the decision is
///   START_CPR (`StageTransition.next`: `decision == .startCpr ? .s5CallEmergency
///   : current`). It is an announcement, not a question -- but with no button and
///   no microphone there is nothing to produce that event, so the flow stops dead
///   one stage before the 120 call and two before compressions.
/// - **S7 (CPR loop)** hands off to S8 only when assistance is reported.
/// - **S8 (AED/assistance)** returns to S7 on an actionable camera reading or an
///   explicit completion. With the camera off, the rescuer can never get back to
///   the compression loop.
///
/// So this is not a shortcut panel: without it a tap-only rescue cannot reach
/// chest compressions at all. Every intent below is one the engine already
/// accepts — nothing new is invented — and `SupplementaryActionTests` drives each
/// one through the real `LiveSession` to prove it still advances the stage it
/// claims to, so the table cannot quietly drift from the transition rules.
///
/// The right long-term fix is for the shared state machine to carry buttons for
/// these stages, which would also fix Android and the Node CLI. Until then this
/// lives in the app layer, where it costs nothing to change.
public enum SupplementaryActions {

    /// How hard the control should push.
    ///
    /// This is a safety property, not styling. Rendering an optional branch at the
    /// same weight as the only-way-forward is what produced the S7 ⇄ S8 ping-pong
    /// in the field: at S7 the biggest control on screen said 「AED 到了」, so it
    /// got tapped, which jumped to S8, whose biggest control said 「继续按压」,
    /// which jumped back. Nothing was broken -- the screen just kept advertising a
    /// detour as the main road.
    public enum Prominence: Equatable, Sendable {
        /// The only tap that moves the rescue on. Render full-width.
        case primary
        /// A branch that exists only if something happened in the room. Render
        /// small and quiet -- it must not compete with the instruction text.
        case optional
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public let label: String
        public let intent: Intent
        public let prominence: Prominence
        public var id: String { intent.rawValue }

        public init(label: String, intent: Intent, prominence: Prominence) {
            self.label = label
            self.intent = intent
            self.prominence = prominence
        }
    }

    public static func forStage(_ stage: AgentStage) -> [Item] {
        switch stage {
        case .s4SuspectedArrest:
            // Any event advances; sending the intent the stage is *about* keeps
            // the session log honest about why it moved. Genuinely the only way
            // forward, so it earns the full-width treatment.
            return [Item(label: "知道了，继续", intent: .suspectedCardiacArrest, prominence: .primary)]

        case .s7CprLoop:
            // S7 is where the rescuer is *working*. The correct behaviour here is
            // to keep compressing to the metronome and not touch the phone at
            // all, so this is strictly "an AED arrived in the room" -- optional.
            return [Item(label: "AED 到了", intent: .aedAvailable, prominence: .optional)]

        case .s8Assistance:
            // The only way back to compressions, and getting back promptly is the
            // whole point of the stage.
            return [Item(label: "继续按压", intent: Intent("continue_cpr"), prominence: .primary)]

        default:
            return []
        }
    }
}
