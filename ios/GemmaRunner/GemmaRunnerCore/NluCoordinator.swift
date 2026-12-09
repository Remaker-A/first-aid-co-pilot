import Foundation

// MARK: - FastIntentMatch

/// A resolved intent hint carried across turns by the coordinator.
///
/// Ported from `LiveFastIntentRouter.kt:3-6`. `intent` is the slim NLU label;
/// `confidence` is the fixed label confidence (`NluResponseGuard.nluLabelConfidence`,
/// `0.7`). Only a non-clarify, non-blank resolution becomes one of these — the
/// coordinator never caches an ambiguous/low-confidence reading as a hard hint.
public struct FastIntentMatch: Sendable, Equatable {
    public let intent: String
    public let confidence: Double

    public init(intent: String, confidence: Double) {
        self.intent = intent
        self.confidence = confidence
    }
}

// MARK: - NluCoordinator

/// Read/throttle side of the "ack now, Gemma corrects next turn" strategy.
///
/// Ported from `LiveNluCoordinator.kt`. Because the single on-device Gemma
/// driver is far from real-time, the live hot path never blocks on NLU: a
/// regex/phonetic miss is committed immediately and the transcript is resolved
/// asynchronously. This coordinator owns the two guards that keep that
/// background work from flooding the shared driver:
///
/// - a small **LRU cache** keyed by transcript, so a repeated utterance carries
///   the previously-resolved intent on its next turn (and is never re-resolved
///   while the entry is fresh);
/// - a **per-minute call budget** (sliding window) plus in-flight de-duplication,
///   so bursty ASR finals cannot queue unbounded generations.
///
/// Implemented as an `actor` so the locking Android does with `synchronized(lock)`
/// is handled by Swift's actor isolation. Every method is the moral equivalent
/// of a `synchronized` Kotlin method; callers do not await the model here.
public actor NluCoordinator {

    // MARK: Defaults (verbatim from LiveNluCoordinator.kt:162-168)

    /// `DEFAULT_MAX_CACHE_ENTRIES = 64`.
    public static let defaultMaxCacheEntries = 64
    /// `DEFAULT_MAX_CALLS_PER_MINUTE = 10`.
    public static let defaultMaxCallsPerMinute = 10
    /// `DEFAULT_CACHE_TTL_MS = 5 * 60_000L`.
    public static let defaultCacheTtlMs: Int64 = 5 * 60_000
    /// `DEFAULT_MIN_TRANSCRIPT_CHARS = 2`.
    public static let defaultMinTranscriptChars = 2
    /// `DEFAULT_MAX_TRANSCRIPT_CHARS = 60`.
    public static let defaultMaxTranscriptChars = 60
    /// `WINDOW_MS = 60_000L` (sliding budget window).
    public static let windowMs: Int64 = 60_000

    private let maxCacheEntries: Int
    private let maxCallsPerMinute: Int
    private let cacheTtlMs: Int64
    private let minTranscriptChars: Int
    private let maxTranscriptChars: Int

    /// LRU cache: insertion-ordered keys (oldest at front) + a value map.
    /// `LinkedHashMap(..., accessOrder = true)` in Kotlin moves a accessed entry
    /// to the back on read AND write; we mirror that by re-inserting on read in
    /// `cachedIntent`.
    private var cache: [String: CachedNlu] = [:]
    private var cacheOrder: [String] = []
    private var callWindow: [Int64] = []
    private var inFlight: Set<String> = []

    public init(
        maxCacheEntries: Int = NluCoordinator.defaultMaxCacheEntries,
        maxCallsPerMinute: Int = NluCoordinator.defaultMaxCallsPerMinute,
        cacheTtlMs: Int64 = NluCoordinator.defaultCacheTtlMs,
        minTranscriptChars: Int = NluCoordinator.defaultMinTranscriptChars,
        maxTranscriptChars: Int = NluCoordinator.defaultMaxTranscriptChars
    ) {
        self.maxCacheEntries = maxCacheEntries
        self.maxCallsPerMinute = maxCallsPerMinute
        self.cacheTtlMs = cacheTtlMs
        self.minTranscriptChars = minTranscriptChars
        self.maxTranscriptChars = maxTranscriptChars
    }

    // MARK: Read

    /// The most recent confident NLU intent cached for `transcript`, or `nil`
    /// when there is no fresh positive entry. Used as the last fallback after
    /// the regex hint and phonetic net both miss.
    public func cachedIntent(_ transcript: String, nowMs: Int64) -> FastIntentMatch? {
        guard let key = normalize(transcript) else { return nil }
        return cachedIntent(forKey: key, nowMs: nowMs)
    }

    public func cachedIntent(
        _ transcript: String,
        stage: String,
        nowMs: Int64
    ) -> FastIntentMatch? {
        guard let key = Self.cacheKey(transcript: transcript, stage: stage,
                                      minChars: minTranscriptChars, maxChars: maxTranscriptChars) else {
            return nil
        }
        return cachedIntent(forKey: key, nowMs: nowMs)
    }

    private func cachedIntent(forKey key: String, nowMs: Int64) -> FastIntentMatch? {
        guard let entry = cache[key] else { return nil }
        if nowMs - entry.atMs > cacheTtlMs {
            // Expired — evict so the next turn re-resolves.
            cache.removeValue(forKey: key)
            cacheOrder.removeAll { $0 == key }
            return nil
        }
        // accessOrder=true: a read bumps this entry to most-recently-used.
        touch(key)
        return entry.match
    }

    // MARK: Reserve / complete / abort

    /// Reserve a slot to resolve `transcript` asynchronously. Returns the cache
    /// key to pass back to `completeResolve`, or `nil` when the call should be
    /// skipped because the transcript is out of bounds, already resolved (fresh
    /// cache entry), already in flight, or the per-minute budget is exhausted.
    public func beginResolve(_ transcript: String, nowMs: Int64) -> String? {
        guard let key = normalize(transcript) else { return nil }
        return beginResolve(forKey: key, nowMs: nowMs)
    }

    public func beginResolve(_ transcript: String, stage: String, nowMs: Int64) -> String? {
        guard let key = Self.cacheKey(transcript: transcript, stage: stage,
                                      minChars: minTranscriptChars, maxChars: maxTranscriptChars) else {
            return nil
        }
        return beginResolve(forKey: key, nowMs: nowMs)
    }

    private func beginResolve(forKey key: String, nowMs: Int64) -> String? {
        if inFlight.contains(key) { return nil }

        if let entry = cache[key], nowMs - entry.atMs <= cacheTtlMs {
            // Already resolved recently (hit or confident miss) — don't re-run.
            return nil
        }

        pruneWindow(nowMs)
        if callWindow.count >= maxCallsPerMinute { return nil }

        callWindow.append(nowMs)
        inFlight.insert(key)
        return key
    }

    /// Record the outcome of a resolution started via `beginResolve`. A non-nil
    /// `match` becomes the cached correction for the next identical turn; a nil
    /// `match` is cached as a confident "no intent" so the same utterance is not
    /// re-resolved until the entry expires.
    public func completeResolve(key: String, match: FastIntentMatch?, nowMs: Int64) {
        inFlight.remove(key)
        cache[key] = CachedNlu(match: match, atMs: nowMs)
        touch(key)
        evictIfNeeded()
    }

    /// Release an in-flight slot started via `beginResolve` without caching an
    /// outcome (the resolver errored or was cancelled), so the transcript can
    /// be retried later within budget instead of being stuck in flight forever.
    public func abortResolve(key: String) {
        inFlight.remove(key)
    }

    // MARK: Internals

    private func pruneWindow(_ nowMs: Int64) {
        let windowStart = nowMs - NluCoordinator.windowMs
        while let first = callWindow.first, first < windowStart {
            callWindow.removeFirst()
        }
    }

    /// Move `key` to most-recently-used (back of `cacheOrder`).
    private func touch(_ key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }

    /// Evict the least-recently-used entry while the cache exceeds its cap.
    /// Mirrors `LinkedHashMap.removeEldestEntry { size > maxCacheEntries }`,
    /// which fires on insert (after the new entry is in).
    private func evictIfNeeded() {
        while cacheOrder.count > maxCacheEntries {
            guard let eldest = cacheOrder.first else { break }
            cacheOrder.removeFirst()
            cache.removeValue(forKey: eldest)
        }
    }

    /// `normalize`: trim → reject empty → code-point count in [min, max] →
    /// return trimmed. Matches `LiveNluCoordinator.kt:152-158`. Kotlin's
    /// `codePointCount` counts Unicode code points; `String.count` in Swift
    /// counts grapheme clusters, which can under-count for combining marks but
    /// matches for the CJK/ASCII inputs this coordinator sees. To stay faithful
    /// to code-point counting we walk `unicodeScalars`.
    private func normalize(_ transcript: String) -> String? {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let codePointCount = trimmed.unicodeScalars.count
        if codePointCount < minTranscriptChars || codePointCount > maxTranscriptChars {
            return nil
        }
        return trimmed
    }

    public nonisolated static func cacheKey(
        transcript: String,
        stage: String,
        minChars: Int = NluCoordinator.defaultMinTranscriptChars,
        maxChars: Int = NluCoordinator.defaultMaxTranscriptChars
    ) -> String? {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let stageName = stage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stageName.isEmpty else { return nil }
        let count = trimmed.unicodeScalars.count
        guard count >= minChars, count <= maxChars else { return nil }
        return stageName + "\u{001F}" + trimmed
    }

    private struct CachedNlu: Sendable {
        let match: FastIntentMatch?
        let atMs: Int64
    }
}

// MARK: - LiveNluResolution → FastIntentMatch

/// Promote a `LiveNluResolution` to a `FastIntentMatch` hint, or `nil` when the
/// model declined (blank intent) or asked for clarification. Ported from
/// `LiveNluResolution.toFastIntentMatch()` (`LiveNluCoordinator.kt:177-181`).
/// Kept separate so the coordinator never caches a low-confidence/ambiguous
/// reading as a hard intent.
public extension NluCoordinator {
    static func toFastIntentMatch(_ resolution: LiveNluResolution) -> FastIntentMatch? {
        let name = resolution.intent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty || resolution.needsClarification { return nil }
        return FastIntentMatch(intent: name, confidence: resolution.confidence)
    }
}
