import Foundation

/// Optional prose augmenter for a rule-owned proactive cue.
///
/// Implementations must return `nil` for every model/runtime failure. The live
/// coordinator owns the deterministic fallback (`cue.templateText`) and never
/// lets an augmenter alter a stage, a CPR correction, or a tool action.
public protocol ProactiveCuePolishing: AnyObject {
    func polish(_ cue: ProactiveCue) async -> String?
}

/// The iOS-only delivery seam for a pre-approved proactive cue.
///
/// A deliverer is responsible for checking the speech / interruption window
/// immediately before it starts audio. Returning `false` means the cue is
/// discarded rather than queued, since companion language loses value after
/// its eight-second validity window.
@MainActor
public protocol ProactiveCueDelivering: AnyObject {
    var canDeliverProactiveCue: Bool { get }
    func deliverProactiveCue(_ cue: ProactiveCue, text: String) -> Bool
}
