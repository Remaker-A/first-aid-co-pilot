import FirstAidLiveCore
import GemmaRunnerCore

/// Maps the Live package's narrow rule-owned cue into GemmaRunnerCore's
/// polishing request. This is intentionally the only place both type systems
/// meet, keeping `FirstAidLive` free of LiteRT/Gemma imports.
public final class GemmaProactiveCuePolisher: ProactiveCuePolishing {
    private let polisher: GemmaProactivePolisher

    public init(polisher: GemmaProactivePolisher) {
        self.polisher = polisher
    }

    public func polish(_ cue: ProactiveCue) async -> String? {
        guard let kind = ProactiveCueKind(rawValue: cue.kind.rawValue) else { return nil }
        return await polisher.polish(ProactivePolishRequest(
            kind: kind,
            stage: cue.stage.rawValue,
            templateText: cue.templateText,
            tone: cue.tone
        ))
    }
}
