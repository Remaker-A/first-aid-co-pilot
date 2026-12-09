import Foundation
@testable import FirstAidVisionMath

/// Loads the parity corpus written by `scripts/parity/genVisionMathFixtures.mjs`.
///
/// The file is read from the source tree via `#filePath` rather than
/// `Bundle.module`. `Package.swift` declares this test target without a `resources:`
/// entry and the manifest is shared with other in-flight ports, so adding one would
/// mean editing a file several agents touch. Reading from the source tree also
/// removes a whole class of confusion where a stale copy of the corpus is bundled
/// and the suite passes against yesterday's numbers.
enum VisionFixtures {

    struct Landmark: Decodable, Sendable {
        var x: Double
        var y: Double
        var visibility: Double
    }

    struct Frame: Decodable, Sendable {
        var t: Double
        /// Keyed by BlazePose index as a string, because JSON object keys are strings.
        var landmarks: [String: Landmark]
        var output: CprQuality

        var poseFrame: PoseFrame {
            var byIndex: [Int: PoseLandmark] = [:]
            for (key, value) in landmarks {
                guard let index = Int(key) else { continue }
                byIndex[index] = PoseLandmark(x: value.x, y: value.y, visibility: value.visibility)
            }
            return PoseFrame(landmarks: byIndex)
        }
    }

    struct Case: Decodable, Sendable {
        var name: String
        /// Named `summary` rather than `description` so it cannot collide with
        /// `CustomStringConvertible`, which swift-testing reaches for when rendering
        /// a parameterised argument.
        var summary: String
        /// Only the overrides the JS caller passed. The tracker starts from its own
        /// defaults and applies these, so a drifted default fails the replay rather
        /// than being masked by a fixture that restated every field.
        var options: CprMetricsOptions
        var frames: [Frame]

        enum CodingKeys: String, CodingKey {
            case name
            case summary = "description"
            case options
            case frames
        }
    }

    struct Corpus: Decodable, Sendable {
        var schema: String
        var generator: String
        var source: String
        /// Raw so the defaults test can assert on key *presence*, not just value.
        var defaults: [String: ScalarValue]
        var cases: [Case]
    }

    /// A JSON scalar, enough for the options table (numbers, bools, one string).
    enum ScalarValue: Decodable, Equatable, Sendable {
        case number(Double)
        case bool(Bool)
        case string(String)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Double.self) {
                self = .number(value)
            } else {
                self = .string(try container.decode(String.self))
            }
        }
    }

    static let expectedSchema = "vision_math_fixtures.v1"

    static let url: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Resources/vision_fixtures.json")

    /// Nil when the corpus is missing or unreadable. `corpusLoads` asserts on that
    /// separately, so a load failure cannot make the parameterised replay vacuously
    /// pass with zero cases.
    static let corpus: Corpus? = try? JSONDecoder().decode(
        Corpus.self, from: Data(contentsOf: url)
    )

    static var cases: [Case] { corpus?.cases ?? [] }
}

extension VisionFixtures.Case: CustomStringConvertible {
    /// Surfaces the scenario name in test output instead of a struct dump.
    var description: String { name }
}
