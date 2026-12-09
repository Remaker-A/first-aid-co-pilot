import Foundation
import FirstAidDomain
import FirstAidLiveCore
import FirstAidRouting
import GemmaRunnerCore

/// Stage-aware bridge from GemmaRunnerCore labels to live-session candidates.
@MainActor
public final class GemmaNluAugmentor: LiveNluAugmenting {
    public enum ResolveOutcome: Sendable, Equatable {
        case throttled
        case resolved(String)
        case declined
    }

    private let resolver: LiveNluResolver
    private let coordinator: NluCoordinator
    private let clock: Clock
    private let policy: GemmaStageNluPolicy?
    private let cacheTtlMs: Int64
    private let maxCacheEntries: Int

    private var hints: [String: Hint] = [:]
    private var hintOrder: [String] = []

    public var onResolution: (@MainActor (_ transcript: String, _ outcome: ResolveOutcome) -> Void)?
    public var onEngineResult: (@MainActor (_ transcript: String, _ stage: AgentStage, _ result: LiveNluEngineResult) -> Void)?

    public init(
        resolver: LiveNluResolver,
        clock: Clock = SystemClock(),
        maxCacheEntries: Int = NluCoordinator.defaultMaxCacheEntries,
        maxCallsPerMinute: Int = NluCoordinator.defaultMaxCallsPerMinute,
        cacheTtlMs: Int64 = NluCoordinator.defaultCacheTtlMs,
        minTranscriptChars: Int = NluCoordinator.defaultMinTranscriptChars,
        maxTranscriptChars: Int = NluCoordinator.defaultMaxTranscriptChars,
        policy: GemmaStageNluPolicy? = try? GemmaStageNluPolicy.loadBundled()
    ) {
        self.resolver = resolver
        self.clock = clock
        self.policy = policy
        self.cacheTtlMs = cacheTtlMs
        self.maxCacheEntries = maxCacheEntries
        self.coordinator = NluCoordinator(
            maxCacheEntries: maxCacheEntries,
            maxCallsPerMinute: maxCallsPerMinute,
            cacheTtlMs: cacheTtlMs,
            minTranscriptChars: minTranscriptChars,
            maxTranscriptChars: maxTranscriptChars
        )
    }

    public func cachedCandidate(
        for transcript: String,
        stage: AgentStage
    ) -> GemmaIntentCandidate? {
        guard stagePolicy(stage) != nil,
              let key = Self.cacheKey(transcript: transcript, stage: stage) else { return nil }
        guard let hint = hints[key] else { return nil }
        let now = clock.nowMs()
        guard now - hint.atMs <= cacheTtlMs else {
            hints.removeValue(forKey: key)
            hintOrder.removeAll { $0 == key }
            return nil
        }
        touch(key)
        return makeCandidate(
            transcript: transcript,
            stage: stage,
            hint: hint,
            createdAtMs: now
        )
    }

    public func noteDeterministicMiss(transcript: String, stage: AgentStage) {
        guard stagePolicy(stage) != nil else { return }
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = clock.nowMs()

        Task { [weak self] in
            guard let self else { return }
            guard let key = await self.coordinator.beginResolve(
                trimmed, stage: stage.rawValue, nowMs: now
            ) else {
                self.onResolution?(transcript, .throttled)
                return
            }
            let result = await self.resolver.resolveIntent(
                LiveNluRequest(transcript: trimmed, stage: stage.rawValue)
            )
            await self.complete(
                result,
                key: key,
                transcript: transcript,
                stage: stage
            )
        }
    }

    public func resolveNow(
        transcript: String,
        stage: AgentStage,
        deadlineMs: Int
    ) async -> GemmaIntentCandidate? {
        guard stagePolicy(stage) != nil else { return nil }
        if let cached = cachedCandidate(for: transcript, stage: stage) {
            return cached
        }

        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key = await coordinator.beginResolve(
            trimmed, stage: stage.rawValue, nowMs: clock.nowMs()
        ) else { return nil }

        let resolver = self.resolver
        let box = RaceBox()
        let work = Task { [weak self] in
            let result = await resolver.resolveIntent(
                LiveNluRequest(transcript: trimmed, stage: stage.rawValue)
            )
            if !box.resolve(result) {
                await self?.complete(
                    result,
                    key: key,
                    transcript: transcript,
                    stage: stage
                )
            }
        }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, deadlineMs)) * 1_000_000)
            box.timeout()
        }
        defer { timeout.cancel() }

        guard case .resolved(let result) = await box.value else {
            _ = work
            return nil
        }
        _ = work
        let candidate = await complete(
            result,
            key: key,
            transcript: transcript,
            stage: stage
        )
        guard !Task.isCancelled else { return nil }
        return candidate
    }

    @discardableResult
    private func complete(
        _ result: LiveNluEngineResult,
        key: String,
        transcript: String,
        stage: AgentStage
    ) async -> GemmaIntentCandidate? {
        onEngineResult?(transcript, stage, result)
        guard result.outcome == .accepted,
              let resolution = result.resolution,
              let label = resolution.intent,
              let rule = stagePolicy(stage)?.intents.first(where: { $0.label == label }) else {
            await coordinator.completeResolve(key: key, match: nil, nowMs: clock.nowMs())
            onResolution?(transcript, .declined)
            return nil
        }

        let match = FastIntentMatch(intent: label, confidence: resolution.confidence)
        await coordinator.completeResolve(key: key, match: match, nowMs: clock.nowMs())
        let hint = Hint(
            label: label,
            disposition: Self.disposition(rule.disposition),
            confidence: resolution.confidence,
            latencyMs: result.latencyMs,
            atMs: clock.nowMs()
        )
        store(hint: hint, forKey: key)
        onResolution?(transcript, .resolved(label))
        return makeCandidate(
            transcript: transcript,
            stage: stage,
            hint: hint,
            createdAtMs: clock.nowMs()
        )
    }

    private func stagePolicy(_ stage: AgentStage) -> GemmaStageNluPolicy.StagePolicy? {
        policy?.stage(named: stage.rawValue)
    }

    private func makeCandidate(
        transcript: String,
        stage: AgentStage,
        hint: Hint,
        createdAtMs: Int64
    ) -> GemmaIntentCandidate {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        return GemmaIntentCandidate(
            id: "gemma-nlu-\(UUID().uuidString.lowercased())",
            transcript: trimmed,
            stage: stage,
            intent: IntentAliases.normalize(Intent(hint.label)) ?? Intent(hint.label),
            disposition: hint.disposition,
            confidence: hint.confidence,
            latencyMs: hint.latencyMs,
            createdAtMs: createdAtMs,
            expiresAtMs: createdAtMs + Int64(policy?.confirmationTTLms ?? 8_000)
        )
    }

    private struct Hint {
        let label: String
        let disposition: GemmaIntentDisposition
        let confidence: Double
        let latencyMs: Int?
        let atMs: Int64
    }

    private func store(hint: Hint, forKey key: String) {
        hints[key] = hint
        touch(key)
        while hintOrder.count > maxCacheEntries {
            let eldest = hintOrder.removeFirst()
            hints.removeValue(forKey: eldest)
        }
    }

    private func touch(_ key: String) {
        hintOrder.removeAll { $0 == key }
        hintOrder.append(key)
    }

    private static func cacheKey(transcript: String, stage: AgentStage) -> String? {
        NluCoordinator.cacheKey(transcript: transcript, stage: stage.rawValue)
    }

    private static func disposition(
        _ value: GemmaStageNluPolicy.Disposition
    ) -> GemmaIntentDisposition {
        switch value {
        case .direct: return .direct
        case .confirm: return .confirm
        case .clarify: return .clarify
        }
    }

    private final class RaceBox: @unchecked Sendable {
        enum Outcome: Sendable {
            case resolved(LiveNluEngineResult)
            case timedOut
        }

        private let lock = NSLock()
        private var continuation: CheckedContinuation<Outcome, Never>?
        private var settled: Outcome?
        private var isSettled = false

        var value: Outcome {
            get async {
                await withCheckedContinuation { continuation in
                    lock.lock()
                    if let settled {
                        lock.unlock()
                        continuation.resume(returning: settled)
                    } else {
                        self.continuation = continuation
                        lock.unlock()
                    }
                }
            }
        }

        @discardableResult
        func resolve(_ result: LiveNluEngineResult) -> Bool { settle(.resolved(result)) }

        @discardableResult
        func timeout() -> Bool { settle(.timedOut) }

        private func settle(_ outcome: Outcome) -> Bool {
            lock.lock()
            if isSettled { lock.unlock(); return false }
            isSettled = true
            let continuation = continuation
            self.continuation = nil
            if continuation == nil { settled = outcome }
            lock.unlock()
            continuation?.resume(returning: outcome)
            return true
        }
    }
}
