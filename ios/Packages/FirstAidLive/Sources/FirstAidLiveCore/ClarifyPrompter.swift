import Foundation
import FirstAidDomain
import FirstAidKnowledge
import FirstAidRouting

/// L3 of the voice-robustness stack: turn a recognition miss into a **spoken**
/// stage-specific question, and after two consecutive misses into a pointer at the
/// button that is already on screen.
///
/// Loaded from `knowledge/clarify_prompts.json`.
///
/// ## The failure this exists to remove
///
/// A miss today produces silence, and not by omission -- by three mechanisms
/// composing. No fact is written, so `StageTransition` keeps the stage; the stage
/// re-emits the guidance it already emitted; `ThrottleChecker.isRepeatTts` sees the
/// same text inside 60s and blanks `tts.text`. The rescuer hears nothing, concludes
/// the phone did not hear them, and repeats the phrasing that just failed. Every
/// widening layer above (L0/L1/L2) reduces how often that happens; none of them can
/// make the remaining cases audible.
///
/// ## Why the question is stage-specific
///
/// 「我没听懂，请再说一遍」 carries no information: it does not tell the rescuer what
/// answer would work, so the second attempt is a coin flip on the same vocabulary.
/// 「他有没有正常呼吸？有就说有呼吸，没有就说没有呼吸」 both re-asks and *teaches the
/// closed set* -- and the set it names is exactly what `stage_answers.json` scores
/// against, so an answer given in those words is guaranteed to land.
///
/// ## Ownership
///
/// This is app-layer feedback, not a state-machine decision. It writes no
/// `PerceptionEvent`, names no stage, and cannot advance anything -- deliberately,
/// because the engine's rule is that perception reports facts and the state machine
/// decides. It speaks through a synthetic dispatch, which is also what lets it be
/// heard: `ThrottleChecker` guards the reducer's output, and this never goes through
/// the reducer.
public struct ClarifyPrompter: Sendable {

    // MARK: - Types

    public struct Prompt: Equatable, Sendable {
        public let stage: AgentStage
        /// Spoken and shown. Kept inside `policy.max_zh_chars`.
        public let text: String
        /// The on-screen hint, naming the words that will work.
        public let secondary: String
        /// The button to point at, when this stage has one and the miss streak has
        /// reached the tap threshold.
        public let button: RescuerButton?
        public let buttonLabel: String?
        /// How many consecutive misses produced this prompt, 1-based.
        public let missCount: Int

        public var isTapGuidance: Bool { button != nil }
    }

    public enum SilentReason: String, Equatable, Sendable {
        /// The turn committed an intent -- nothing to clarify.
        case turnProducedFact = "turn_produced_fact"
        /// No prompt is authored for this stage (S0/S4/S9), so stay quiet rather
        /// than say something with no information in it.
        case stageHasNoPrompt = "stage_has_no_prompt"
        /// `clarify_prompts.json` did not load. Degrades to today's behaviour.
        case tableUnavailable = "table_unavailable"
    }

    public enum Decision: Equatable, Sendable {
        case speak(Prompt)
        /// A miss, but the last clarification was too recent. The streak still
        /// advanced, so the tap escalation is not postponed by throttling.
        case throttled(nextEligibleInMs: Int)
        case silent(SilentReason)
    }

    /// The authored table. Immutable and shared; the streak lives on the instance.
    public struct Table: Sendable {
        struct Tap: Sendable {
            let text: String
            let button: RescuerButton
            let label: String
        }

        struct StagePrompt: Sendable {
            let ask: String
            let secondary: String
            let tap: Tap?
            /// Per-stage override of `policy.min_interval_ms`. S7/S8 raise it: the
            /// rescuer is compressing and a fast re-ask costs rhythm.
            let minIntervalMs: Int?
        }

        let minIntervalMs: Int
        let repeatIntervalMs: Int
        let tapAfterConsecutiveMisses: Int
        let maxZhChars: Int
        let stages: [String: StagePrompt]

        public static let shared = Table(raw: Table.loadRaw())

        public var isAvailable: Bool { !stages.isEmpty }
        /// Exposed so `ClarifyPromptsTests` can assert every authored line against
        /// the length budget without reaching into the JSON a second time.
        public var authoredStages: [String] { stages.keys.sorted() }

        init(raw: JSONValue?) {
            let policy = raw?["policy"] ?? .object([:])
            self.minIntervalMs = policy["min_interval_ms"]?.intValue ?? 3500
            self.repeatIntervalMs = policy["repeat_interval_ms"]?.intValue ?? 9000
            self.tapAfterConsecutiveMisses = max(1, policy["tap_after_consecutive_misses"]?.intValue ?? 2)
            self.maxZhChars = policy["max_zh_chars"]?.intValue ?? 30

            var table: [String: StagePrompt] = [:]
            for (stage, config) in raw?["stages"]?.objectValue ?? [:] {
                guard let ask = config["ask"]?.stringValue, !ask.isEmpty else { continue }
                var tap: Tap?
                if let rawTap = config["tap"],
                   let text = rawTap["text"]?.stringValue, !text.isEmpty,
                   let name = rawTap["button"]?.stringValue,
                   // An unknown button name is dropped rather than trapped: the
                   // five `RescuerButton` cases are what `AgentTurnRunner` actually
                   // attaches, and pointing at a button that is not on screen would
                   // be worse than re-asking.
                   let button = RescuerButton(rawValue: name) {
                    tap = Tap(text: text, button: button, label: rawTap["label"]?.stringValue ?? "")
                }
                table[stage] = StagePrompt(
                    ask: ask,
                    secondary: config["secondary"]?.stringValue ?? "",
                    tap: tap,
                    minIntervalMs: config["min_interval_ms"]?.intValue
                )
            }
            self.stages = table
        }

        static func loadRaw() -> JSONValue? {
            let bundle = KnowledgeBaseLoader.resourceBundle
            let url = bundle.url(
                forResource: "clarify_prompts", withExtension: "json", subdirectory: "knowledge"
            ) ?? bundle.url(forResource: "clarify_prompts", withExtension: "json")
            guard let url, let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(JSONValue.self, from: data)
        }

        /// Number of CJK characters, matching `countZhChars` in
        /// `src/engine/actionValidator.js`.
        public static func zhCharCount(_ text: String) -> Int {
            text.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        }
    }

    // MARK: - State

    private let table: Table
    /// Consecutive misses at the current stage. Reset by a committed fact and by a
    /// stage change -- a streak at S2 says nothing about how well S3 is going.
    private var consecutiveMisses = 0
    private var lastSpokenAtMs: Int64?
    private var streakStage: AgentStage?

    public init(table: Table = .shared) {
        self.table = table
    }

    public var isAvailable: Bool { table.isAvailable }
    /// Exposed for the diagnostic line and for tests.
    public var missStreak: Int { consecutiveMisses }

    // MARK: - Decision

    /// What to do about one finished transcript turn.
    ///
    /// A "miss" is `intent == nil` **or** `needsClarification`, which is wider than
    /// it looks and deliberately so: a hedged breathing claim resolves *with*
    /// `clarify_breathing` and still needs the re-ask, because `clarify_breathing`
    /// writes no fact and leaves the stage where it was.
    public mutating func decide(
        resolved: ResolvedIntent, stage: AgentStage, nowMs: Int64
    ) -> Decision {
        if streakStage != stage {
            streakStage = stage
            consecutiveMisses = 0
            // `lastSpokenAtMs` is intentionally *not* cleared. It is a rate limit on
            // the coach's voice, and the rescuer's ears do not reset when the
            // protocol advances.
        }

        let missed = resolved.intent == nil || resolved.needsClarification
        guard missed else {
            consecutiveMisses = 0
            return .silent(.turnProducedFact)
        }

        guard table.isAvailable else { return .silent(.tableUnavailable) }
        guard let authored = table.stages[stage.rawValue] else {
            // Counted even though nothing is said, so a streak that starts at S4
            // (automatic, no input expected) is still visible in the log.
            consecutiveMisses += 1
            return .silent(.stageHasNoPrompt)
        }

        consecutiveMisses += 1
        let escalated = consecutiveMisses >= table.tapAfterConsecutiveMisses
        let tap = escalated ? authored.tap : nil

        // Interval: once the tap has been offered, back off. The correct next move
        // is for the rescuer to use their hands, and continuing to interrogate them
        // at 3.5s intervals actively gets in the way of that.
        let interval = escalated && authored.tap != nil
            ? table.repeatIntervalMs
            : (authored.minIntervalMs ?? table.minIntervalMs)

        if let lastSpokenAtMs {
            let elapsed = nowMs - lastSpokenAtMs
            if elapsed < Int64(interval) {
                return .throttled(nextEligibleInMs: Int(Int64(interval) - elapsed))
            }
        }

        lastSpokenAtMs = nowMs
        return .speak(
            Prompt(
                stage: stage,
                text: tap?.text ?? authored.ask,
                secondary: tap.map { $0.label.isEmpty ? authored.secondary : "点「\($0.label)」" }
                    ?? authored.secondary,
                button: tap?.button,
                buttonLabel: tap?.label,
                missCount: consecutiveMisses
            )
        )
    }

    /// Clears the streak without evaluating a turn -- for a button tap or a direct
    /// intent report, both of which prove the rescuer is being understood by some
    /// route even if the microphone is not working.
    public mutating func noteHandled() {
        consecutiveMisses = 0
    }

    public mutating func reset() {
        consecutiveMisses = 0
        lastSpokenAtMs = nil
        streakStage = nil
    }

    // MARK: - Dispatch shape

    /// The synthetic guidance action that speaks `prompt`.
    ///
    /// A hand-built action rather than a reducer output, because the reducer is the
    /// one thing that must not emit this: `ThrottleChecker.isRepeatTts` would blank
    /// a repeated clarification, which is the exact failure being fixed. It also
    /// carries no `stage` or `next_stage`, so it cannot move the protocol even by
    /// accident.
    ///
    /// `priority` stays `normal`: `critical` maps to `interrupt` in `TtsSink`, and
    /// cutting off an in-flight compression instruction to ask a question is the
    /// wrong trade.
    public static func action(for prompt: Prompt) -> JSONValue {
        // `main_text` / `secondary_text` / `primary_button{label,action}` are what
        // `UiSink.deliver` reads and `LiveUiState.applying` parses; a different
        // spelling renders as an empty strip.
        var ui: [String: JSONValue] = [
            "main_text": .string(prompt.text),
            "secondary_text": .string(prompt.secondary),
        ]
        if let button = prompt.button {
            ui["primary_button"] = .object([
                "label": .string(prompt.buttonLabel ?? ""),
                "action": .string(button.rawValue),
            ])
        }
        return .object([
            "intent": .string("clarify_user_input"),
            "priority": .string("normal"),
            "tts": .object([
                "text": .string(prompt.text),
                "tone": .string("calm_firm"),
                "speed": .string("normal"),
                "interrupt_policy": .string("queue"),
            ]),
            "ui": .object(ui),
        ])
    }
}
