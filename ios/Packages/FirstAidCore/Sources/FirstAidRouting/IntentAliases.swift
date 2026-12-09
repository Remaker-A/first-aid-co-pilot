import Foundation
import FirstAidDomain

/// The `INTENT_ALIASES` table from `src/voice/intentResolver.js`.
///
/// Six granular intents fold into three canonical ones. The granular names are
/// legal wire values -- the breathing NLU emits `normal_breathing_absent` and
/// `nlu_slots.json` lists it under `S3_CHECK_BREATHING.allowed_intents` -- so this
/// is a normalisation applied on the way *out*, not a validation rejecting input.
///
/// Both forms are kept visible throughout this module (`ResolvedIntent.rawIntent`
/// versus `.intent`) because they answer different questions. Conformance diffs
/// against the Node core compare the normalised value; anything auditing which
/// rule actually fired needs the raw one.
public enum IntentAliases {
    public static let table: [Intent: Intent] = [
        // Breathing: three granular observations collapse onto the two facts the
        // reducer stores. `breathing_absent` and `normal_breathing_absent` are
        // distinct observations of the same conclusion -- no normal breathing.
        .normalBreathingPresent: .normalBreathing,
        .normalBreathingAbsent: .noNormalBreathing,
        .breathingAbsent: .noNormalBreathing,
        // Response: the short forms Gemma sometimes emits.
        .init("unresponsive"): .patientUnresponsive,
        .init("responsive"): .patientResponsive,
    ]

    /// Port of `normalizeIntent`: empty and nil both become nil, then the alias
    /// table is applied. Anything unaliased passes through unchanged, which is what
    /// keeps the open `Intent` vocabulary open.
    public static func normalize(_ intent: Intent?) -> Intent? {
        guard let intent, !intent.rawValue.isEmpty else { return nil }
        return table[intent] ?? intent
    }
}
