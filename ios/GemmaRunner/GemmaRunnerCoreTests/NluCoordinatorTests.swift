import Foundation
import Testing
@testable import GemmaRunnerCore

/// `NluCoordinator` — ported from `LiveNluCoordinator.kt`. Owns the LRU cache
/// + per-minute budget + in-flight dedup that keep the async Gemma resolution
/// from flooding the shared driver. Every test pins one Android behavior; the
/// dedup and confident-miss cases are mutation-first red cases.
///
/// Note on style: every `await` is bound to a local before being asserted on.
/// `#expect` takes an autoclosure, so awaiting inside it is at best noisy and at
/// worst does not compile — materialize the value first.
@Suite("NLU coordinator")
struct NluCoordinatorTests {

    // MARK: Constant pins — LiveNluCoordinator.kt:162-168

    @Test("Constants match Android")
    func constantsMatchAndroid() {
        #expect(NluCoordinator.defaultMaxCacheEntries == 64)
        #expect(NluCoordinator.defaultMaxCallsPerMinute == 10)
        #expect(NluCoordinator.defaultCacheTtlMs == 5 * 60_000)
        #expect(NluCoordinator.defaultMinTranscriptChars == 2)
        #expect(NluCoordinator.defaultMaxTranscriptChars == 60)
        #expect(NluCoordinator.windowMs == 60_000)
    }

    // MARK: cachedIntent — read

    @Test("A cached match is returned on a hit")
    func cachedIntentReturnsMatchOnHit() async throws {
        let c = NluCoordinator()
        let key = await c.beginResolve("他没有呼吸了", nowMs: 0)
        #expect(key == "他没有呼吸了")
        await c.completeResolve(
            key: try #require(key),
            match: FastIntentMatch(intent: "no_normal_breathing", confidence: 0.7),
            nowMs: 1
        )
        let hit = await c.cachedIntent("他没有呼吸了", nowMs: 2)
        #expect(hit?.intent == "no_normal_breathing")
        #expect(abs((hit?.confidence ?? -1) - 0.7) < 1e-9)
    }

    @Test("An unknown transcript reads nil")
    func cachedIntentReturnsNilWhenAbsent() async {
        let c = NluCoordinator()
        let hit = await c.cachedIntent("没有缓存过", nowMs: 0)
        #expect(hit == nil)
    }

    @Test("An expired entry reads nil and is evicted")
    func cachedIntentReturnsNilAndEvictsWhenExpired() async throws {
        let c = NluCoordinator()
        let key = try #require(await c.beginResolve("他没有呼吸了", nowMs: 0))
        await c.completeResolve(
            key: key, match: FastIntentMatch(intent: "no_normal_breathing", confidence: 0.7), nowMs: 0
        )
        // TTL boundary: cacheTtlMs == 5 * 60_000. nowMs - atMs == ttl is NOT
        // expired (strictly greater-than, matching `nowMs - entry.atMs > cacheTtlMs`).
        let fresh = await c.cachedIntent("他没有呼吸了", nowMs: NluCoordinator.defaultCacheTtlMs)
        #expect(fresh != nil)
        // One ms past TTL -> expired, evicted.
        let expired = await c.cachedIntent("他没有呼吸了", nowMs: NluCoordinator.defaultCacheTtlMs + 1)
        #expect(expired == nil)
    }

    // MARK: beginResolve — normalize gates

    @Test("A blank transcript is rejected")
    func beginResolveRejectsBlankTranscript() async {
        let c = NluCoordinator()
        let key = await c.beginResolve("   ", nowMs: 0)
        #expect(key == nil)
    }

    @Test("A too-short transcript is rejected")
    func beginResolveRejectsTooShortTranscript() async {
        // minTranscriptChars = 2 (code points). A single char is too short.
        let c = NluCoordinator()
        let tooShort = await c.beginResolve("a", nowMs: 0)
        #expect(tooShort == nil)
        // Two chars is acceptable.
        let ok = await c.beginResolve("ab", nowMs: 0)
        #expect(ok != nil)
    }

    @Test("A too-long transcript is rejected")
    func beginResolveRejectsTooLongTranscript() async {
        // maxTranscriptChars = 60. 61 chars is too long.
        let c = NluCoordinator()
        let tooLong = await c.beginResolve(String(repeating: "a", count: 61), nowMs: 0)
        #expect(tooLong == nil)
        let atLimit = await c.beginResolve(String(repeating: "a", count: 60), nowMs: 0)
        #expect(atLimit != nil)
    }

    // MARK: beginResolve — in-flight dedup (mutation-first)

    /// If the in-flight dedup were removed, the second beginResolve for the
    /// same transcript would return a second key and the caller could queue two
    /// generations for one utterance. This test proves dedup is present.
    @Test("A second begin for an in-flight transcript is deduped")
    func beginResolveDedupsInFlight() async {
        let c = NluCoordinator()
        let first = await c.beginResolve("他没有呼吸了", nowMs: 0)
        let second = await c.beginResolve("他没有呼吸了", nowMs: 1)
        #expect(first != nil)
        #expect(second == nil, "in-flight dedup must reject a second begin for the same transcript")
    }

    @Test("A fresh cache hit suppresses a re-run")
    func beginResolveReturnsNilWhenFreshCacheHit() async throws {
        let c = NluCoordinator()
        let key = try #require(await c.beginResolve("他没有呼吸了", nowMs: 0))
        await c.completeResolve(
            key: key, match: FastIntentMatch(intent: "no_normal_breathing", confidence: 0.7), nowMs: 1
        )
        // Fresh cache entry -> don't re-run.
        let rerun = await c.beginResolve("他没有呼吸了", nowMs: 2)
        #expect(rerun == nil)
    }

    // MARK: beginResolve — per-minute budget

    @Test("The budget is exhausted after ten calls")
    func beginResolveExhaustsBudgetAfterTenCalls() async {
        let c = NluCoordinator()
        // 10 distinct transcripts all succeed (each is in-flight, none cached).
        for i in 0..<10 {
            let key = await c.beginResolve("utt\(i)", nowMs: 0)
            #expect(key != nil, "call \(i) should be within budget")
        }
        // 11th distinct transcript -> budget exhausted.
        let over = await c.beginResolve("utt10", nowMs: 0)
        #expect(over == nil)
    }

    @Test("The budget window slides after windowMs")
    func budgetWindowSlidesAfterWindowMs() async {
        let c = NluCoordinator()
        for i in 0..<10 {
            _ = await c.beginResolve("utt\(i)", nowMs: 0)
        }
        let blocked = await c.beginResolve("utt10", nowMs: 0)
        #expect(blocked == nil)
        // One ms past the 60s window -> the old timestamps prune, budget resets.
        let afterWindow = await c.beginResolve("utt10", nowMs: NluCoordinator.windowMs + 1)
        #expect(afterWindow != nil)
    }

    // MARK: completeResolve — confident miss

    /// A null match is cached as a confident "no intent" so the same utterance
    /// is not re-resolved until expiry. If this were not cached, beginResolve
    /// would re-run the model every turn for an utterance the model already
    /// declined. Mutation-first: proves the nil-match is cached.
    @Test("A nil match is cached as a confident miss")
    func completeResolveCachesConfidentMiss() async throws {
        let c = NluCoordinator()
        let key = try #require(await c.beginResolve("他好像有点喘", nowMs: 0))
        await c.completeResolve(key: key, match: nil, nowMs: 1)
        // cachedIntent returns nil (no positive match)...
        let read = await c.cachedIntent("他好像有点喘", nowMs: 2)
        #expect(read == nil)
        // ...but beginResolve also returns nil because the confident miss is fresh.
        let rerun = await c.beginResolve("他好像有点喘", nowMs: 2)
        #expect(rerun == nil, "a confident miss must be cached so the utterance is not re-resolved")
    }

    // MARK: abortResolve

    @Test("abortResolve releases the in-flight slot without caching")
    func abortResolveReleasesInFlightSlot() async throws {
        let c = NluCoordinator()
        let key = try #require(await c.beginResolve("他没有呼吸了", nowMs: 0))
        // While in flight, a second begin is deduped.
        let deduped = await c.beginResolve("他没有呼吸了", nowMs: 1)
        #expect(deduped == nil)
        await c.abortResolve(key: key)
        // After abort, the slot is free; begin succeeds again (not cached).
        let again = await c.beginResolve("他没有呼吸了", nowMs: 2)
        #expect(again != nil)
    }

    // MARK: LRU eviction — LinkedHashMap removeEldestEntry

    @Test("The oldest entry is evicted when over cap")
    func lruEvictionEvictsOldestWhenOverCap() async throws {
        // The eviction behavior under test is the 64-entry LRU cap, not the
        // per-minute budget. Fill 64 entries at a single timestamp, so raise the
        // budget above 64 or beginResolve returns nil after the 10th call and the
        // `#require` below fails.
        let c = NluCoordinator(maxCallsPerMinute: 128)
        // Fill exactly to the cap (64). Each write bumps the just-written key
        // to MRU, so the first-written ("utt00") is the LRU.
        for i in 0..<64 {
            let key = try #require(await c.beginResolve("utt\(String(format: "%02d", i))", nowMs: 0))
            await c.completeResolve(
                key: key,
                match: FastIntentMatch(intent: "no_normal_breathing", confidence: 0.7),
                nowMs: 0
            )
        }
        // Do NOT read any entry between fill and the over-cap insert: a
        // `cachedIntent` read bumps its key to MRU (accessOrder = true), which
        // would change which key is the LRU and invalidate the eviction target.
        // After the fill, "utt00" is the LRU (front of cacheOrder).
        // Insert one past the cap -> evicts the LRU ("utt00").
        let key = try #require(await c.beginResolve("utt64", nowMs: 0))
        await c.completeResolve(
            key: key, match: FastIntentMatch(intent: "no_normal_breathing", confidence: 0.7), nowMs: 0
        )
        let evicted = await c.cachedIntent("utt00", nowMs: 1)
        #expect(evicted == nil, "LRU should have evicted utt00")
        let kept = await c.cachedIntent("utt01", nowMs: 1)
        #expect(kept != nil)
    }

    @Test("A read bumps its entry to most-recently-used")
    func cachedIntentBumpsEntryToMru() async throws {
        // See lruEvictionEvictsOldestWhenOverCap: raise the budget so the
        // 64-entry fill loop at nowMs=0 is not budget-blocked.
        let c = NluCoordinator(maxCallsPerMinute: 128)
        for i in 0..<64 {
            let key = try #require(await c.beginResolve("utt\(String(format: "%02d", i))", nowMs: 0))
            await c.completeResolve(
                key: key,
                match: FastIntentMatch(intent: "no_normal_breathing", confidence: 0.7),
                nowMs: 0
            )
        }
        // Read the LRU ("utt00") -> bumps it to MRU (accessOrder = true).
        let bumped = await c.cachedIntent("utt00", nowMs: 1)
        #expect(bumped != nil)
        // Insert one past the cap -> now "utt01" is the LRU and gets evicted.
        let key = try #require(await c.beginResolve("utt64", nowMs: 0))
        await c.completeResolve(
            key: key, match: FastIntentMatch(intent: "no_normal_breathing", confidence: 0.7), nowMs: 0
        )
        let survived = await c.cachedIntent("utt00", nowMs: 1)
        #expect(survived != nil, "bumped entry should survive")
        let newLru = await c.cachedIntent("utt01", nowMs: 1)
        #expect(newLru == nil, "new LRU should be evicted")
    }

    // MARK: toFastIntentMatch — LiveNluCoordinator.kt:177-181

    @Test("A valid resolution is promoted to a hint")
    func toFastIntentMatchPromotesValidResolution() {
        let r = LiveNluResolution(intent: "no_normal_breathing", confidence: 0.7, needsClarification: false)
        let match = NluCoordinator.toFastIntentMatch(r)
        #expect(match?.intent == "no_normal_breathing")
        #expect(abs((match?.confidence ?? -1) - 0.7) < 1e-9)
    }

    @Test("A blank intent is not promoted")
    func toFastIntentMatchBlankIntentReturnsNil() {
        let r = LiveNluResolution(intent: "", confidence: 0.7, needsClarification: false)
        #expect(NluCoordinator.toFastIntentMatch(r) == nil)
        let blank = LiveNluResolution(intent: "   ", confidence: 0.7, needsClarification: false)
        #expect(NluCoordinator.toFastIntentMatch(blank) == nil)
    }

    @Test("A clarify resolution is not promoted")
    func toFastIntentMatchNeedsClarificationReturnsNil() {
        let r = LiveNluResolution(intent: "clarify_breathing", confidence: 0.0, needsClarification: true)
        #expect(NluCoordinator.toFastIntentMatch(r) == nil)
    }
}
