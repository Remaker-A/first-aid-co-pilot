import Testing
import Foundation
import FirstAidDomain
@testable import FirstAidVisionMath

/// Replays the generated corpus through `CprMetricsTracker` and diffs every field
/// of every frame against what `src/vision/cprMetrics.js` actually produced.
///
/// This is the load-bearing test. The readable ports in `CprMetricsTests` document
/// intent, but they assert on a handful of end states; the tracker is a stateful
/// floating-point filter where a wrong EMA update or an off-by-one window prune
/// shows up as a rate that is 0.2 bpm out on frame 180 and correct everywhere else.
/// Only a frame-by-frame diff against the real JS catches that.
///
/// Regenerate with `node scripts/parity/genVisionMathFixtures.mjs`.
@Suite("Vision math JS parity")
struct CprMetricsParityTests {

    /// 1e-9 rather than an exact match. Every value the JS emits has already been
    /// through `Math.round(v * 10^n) / 10^n`, so the two sides agree to far better
    /// than this in practice -- but `Math.hypot` is not required to be
    /// bit-identical to `hypot(3)`, and pinning exact equality would make the suite
    /// hostage to a libm revision rather than to a real behaviour change.
    static let tolerance = 1e-9

    @Test("corpus loads and is the expected schema")
    func corpusLoads() throws {
        let corpus = try #require(
            VisionFixtures.corpus,
            "missing or unreadable \(VisionFixtures.url.path) -- run: node scripts/parity/genVisionMathFixtures.mjs"
        )
        #expect(corpus.schema == VisionFixtures.expectedSchema)
        #expect(corpus.source == "src/vision/cprMetrics.js")
        // Guards against a corpus that decodes but is empty, which would make the
        // parameterised replay below pass without executing a single frame.
        #expect(corpus.cases.count >= 40)
        #expect(corpus.cases.allSatisfy { !$0.frames.isEmpty })
    }

    @Test("every fixture frame matches the JS output", arguments: VisionFixtures.cases)
    func replayMatchesJavaScript(fixture: VisionFixtures.Case) throws {
        let tracker = CprMetricsTracker(options: fixture.options)

        for (index, frame) in fixture.frames.enumerated() {
            let actual = try #require(
                tracker.track(frame: frame.poseFrame, atMs: frame.t),
                "\(fixture.name) frame \(index): tracker returned nil for a finite timestamp"
            )
            expectEqual(actual, frame.output, context: "\(fixture.name) frame \(index) (t=\(frame.t))")
        }
    }

    /// Field-by-field rather than `#expect(actual == expected)` so a failure names
    /// the field that diverged. A whole-struct diff on an 18-field type printed as
    /// two dumps is close to unreadable, and the field name is usually the entire
    /// diagnosis.
    private func expectEqual(_ actual: CprQuality, _ expected: CprQuality, context: String) {
        #expect(actual.compressionsStarted == expected.compressionsStarted, "\(context): compressions_started")
        #expect(actual.started == expected.started, "\(context): started")
        expectClose(actual.compressionRate, expected.compressionRate, "\(context): compression_rate")
        expectClose(actual.currentRate, expected.currentRate, "\(context): current_rate")
        expectClose(actual.averageRate, expected.averageRate, "\(context): average_rate")
        expectClose(actual.interruptionSeconds, expected.interruptionSeconds, "\(context): interruption_seconds")
        #expect(actual.handPosition == expected.handPosition, "\(context): hand_position")
        #expect(actual.handPositionBasis == expected.handPositionBasis, "\(context): hand_position_basis")
        #expect(actual.armStraight == expected.armStraight, "\(context): arm_straight")
        #expect(actual.armPosture == expected.armPosture, "\(context): arm_posture")
        #expect(actual.qualityScore == expected.qualityScore, "\(context): quality_score")
        #expect(actual.totalCompressions == expected.totalCompressions, "\(context): total_compressions")
        expectClose(actual.confidence, expected.confidence, "\(context): confidence")
        #expect(actual.visionReady == expected.visionReady, "\(context): vision_ready")
        expectClose(actual.poseCoverage, expected.poseCoverage, "\(context): pose_coverage")
        expectClose(actual.frameStability, expected.frameStability, "\(context): frame_stability")
        #expect(actual.observedWindowMs == expected.observedWindowMs, "\(context): observed_window_ms")
        expectClose(actual.timestampMs, expected.timestampMs, "\(context): timestamp_ms")
    }

    /// Compares within tolerance while keeping nil distinct from any number --
    /// a nil-vs-0 mismatch is precisely the gating bug this port must not have.
    private func expectClose(_ actual: Double?, _ expected: Double?, _ label: String) {
        switch (actual, expected) {
        case (nil, nil):
            break
        case (let a?, let e?):
            #expect(abs(a - e) <= Self.tolerance, "\(label): \(a) vs \(e)")
        default:
            Issue.record("\(label): \(String(describing: actual)) vs \(String(describing: expected))")
        }
    }

    /// Pins every default in `CprMetricsOptions` against the `DEFAULT_CPR_METRICS_OPTIONS`
    /// block the generator copied straight out of the JS.
    ///
    /// Without this the parity replay would still pass after a default drifted: the
    /// fixtures record only each case's *overrides*, so a case using the default
    /// would compare Swift-with-wrong-default against JS-with-right-default and
    /// diverge -- but a default that no fixture happens to exercise would sail
    /// through. This closes that gap by checking the table directly, including that
    /// no key has been added or removed on either side.
    @Test("option defaults match DEFAULT_CPR_METRICS_OPTIONS")
    func optionDefaultsMatchJavaScript() throws {
        let corpus = try #require(VisionFixtures.corpus)
        let js = corpus.defaults
        let swift = CprMetricsOptions()

        func number(_ key: String) throws -> Double {
            guard case .number(let value)? = js[key] else {
                Issue.record("JS default `\(key)` missing or not a number")
                throw ExpectationFailed()
            }
            return value
        }

        #expect(js["mirrorX"] == .bool(swift.mirrorX))
        #expect(js["handPositionReference"] == .string(swift.handPositionReference.rawValue))

        let numeric: [(String, Double)] = [
            ("minConfidence", swift.minConfidence),
            ("visibilityFloor", swift.visibilityFloor),
            ("rateWindowMs", swift.rateWindowMs),
            ("minRateCycles", Double(swift.minRateCycles)),
            ("recentRateCycles", Double(swift.recentRateCycles)),
            ("minRateBpm", swift.minRateBpm),
            ("maxRateBpm", swift.maxRateBpm),
            ("readinessWindowMs", swift.readinessWindowMs),
            ("readinessCoverageFloor", swift.readinessCoverageFloor),
            ("readinessStabilityFloor", swift.readinessStabilityFloor),
            ("readinessConfidenceFloor", swift.readinessConfidenceFloor),
            ("frameJitterToleranceRatio", swift.frameJitterToleranceRatio),
            ("frameJitterXToleranceRatio", swift.frameJitterXToleranceRatio),
            ("frameScaleJitterToleranceRatio", swift.frameScaleJitterToleranceRatio),
            ("baselineAlpha", swift.baselineAlpha),
            ("interruptionWindowMs", swift.interruptionWindowMs),
            ("motionAmplitude", swift.motionAmplitude),
            ("interruptionTriggerSeconds", swift.interruptionTriggerSeconds),
            ("armStraightDeg", swift.armStraightDeg),
            ("handReferenceWindowMs", swift.handReferenceWindowMs),
            ("handReferenceMinSamples", Double(swift.handReferenceMinSamples)),
            ("relativeHandXToleranceRatio", swift.relativeHandXToleranceRatio),
            ("relativeHandYToleranceRatio", swift.relativeHandYToleranceRatio),
            ("handXToleranceRatio", swift.handXToleranceRatio),
            ("handYTopRatio", swift.handYTopRatio),
            ("handYBottomRatio", swift.handYBottomRatio),
            ("rateLowBpm", swift.rateLowBpm),
            ("rateHighBpm", swift.rateHighBpm),
        ]
        for (key, swiftValue) in numeric {
            #expect(try number(key) == swiftValue, "default `\(key)`")
        }

        // Neither side may grow a tunable the other has not seen.
        let covered = Set(numeric.map(\.0)).union(["mirrorX", "handPositionReference"])
        #expect(Set(js.keys) == covered, "options table drifted: \(Set(js.keys).symmetricDifference(covered))")
    }

    /// Thrown only to abandon a `#expect` helper that already recorded its own issue.
    private struct ExpectationFailed: Error {}
}
