// swift-tools-version: 5.9
import PackageDescription

// FirstAidCore -- the platform-free half of the FirstAid Copilot agent, ported
// from the Node reference implementation under /src.
//
// This package declares ZERO dependencies and none of its targets may import
// AVFoundation, UIKit, CoreML, or any other Apple framework. That is a
// deliberate, compiler-enforced boundary: docs/Android_Development_Prep.md §11
// requires that the platform layer never mutates `current_stage`, never bypasses
// `sessionReducer`, and never issues a tool action unreviewed by ActionValidator.
// Keeping the rules in a dependency-free package makes those violations
// impossible to write rather than merely forbidden by convention.
//
// It also means the tests run on macOS in seconds with no simulator and no code
// signing, which matters when the iOS provisioning profile is a 7-day
// free-provisioning cert. Run them with scripts/ios/swiftTest.sh -- XCTest is not
// shipped with the Command Line Tools, so the suite uses swift-testing and needs a
// few framework search-path flags that the wrapper supplies.
//
// All targets are declared up front, each with a placeholder source, so that
// parallel work never has to edit this manifest and collide.
let package = Package(
    name: "FirstAidCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "FirstAidCore", targets: [
            "FirstAidDomain",
            "FirstAidKnowledge",
            "FirstAidVisionMath",
            "FirstAidRouting",
            "FirstAidEngine",
            "FirstAidDispatch",
            "FirstAidReport",
        ]),
    ],
    targets: [
        // Protocol vocabularies: AgentStage, PerceptionEvent, GuidanceAction, plus
        // the Tristate/FactSlot helpers that keep JS null-vs-absent semantics
        // explicit and the JSNumerics helpers that keep arithmetic byte-identical.
        // Port of src/domain/*.
        .target(name: "FirstAidDomain"),

        // knowledge/*.json loaded from the bundle, replacing the node:fs reads in
        // src/knowledge/knowledgeBase.js. Resources are synced by
        // scripts/ios/syncSharedAssets.sh -- never edit them under ios/.
        .target(
            name: "FirstAidKnowledge",
            dependencies: ["FirstAidDomain"],
            resources: [.copy("Resources/knowledge")]
        ),

        // Pure CPR metrics math, ported from src/vision/cprMetrics.js. The JS is the
        // source of truth over CprMetricsDeriver.kt: it has 35 passing tests and an
        // explicit 23-field options table, and it is free of Android glue.
        // Knows nothing about MediaPipe, Vision, or cameras.
        .target(name: "FirstAidVisionMath", dependencies: ["FirstAidDomain"]),

        // Transcript -> intent. The fast regex table from src/voice/stt.js, the
        // safety-guard layer from src/voice/intentResolver.js (including the
        // INTENT_ALIASES normalisation), phonetic recovery from
        // src/voice/phoneticIntent.js, and the rule-based breathing NLU whose only
        // specification is EdgeTinyNluResolverTest.kt.
        .target(name: "FirstAidRouting", dependencies: ["FirstAidDomain", "FirstAidKnowledge"]),

        // The rule state machine and its guards: sessionReducer, stateMachine,
        // cprStartRule, ruleFeedbackEngine, actionValidator, guidanceArbitration,
        // cprEventGuards. This is where medical authority lives.
        .target(name: "FirstAidEngine", dependencies: ["FirstAidDomain", "FirstAidKnowledge"]),

        // GuidanceDispatcher plus the sink protocols the app target conforms to.
        // The sinks themselves (TTS, metronome, UI, tools) are platform code.
        .target(name: "FirstAidDispatch", dependencies: ["FirstAidDomain", "FirstAidEngine"]),

        // SessionLog, HandoverReportGenerator, HandoverNarrative, CallBrief.
        // FirstAidKnowledge: HandoverNarrative's hard guards reuse
        // KnowledgeBase.gemmaAllowedIntents(stage:) + ValidationOptions(knowledge:).
        .target(name: "FirstAidReport", dependencies: ["FirstAidDomain", "FirstAidEngine", "FirstAidKnowledge"]),

        .testTarget(name: "FirstAidCoreTests", dependencies: ["FirstAidDomain", "FirstAidKnowledge"]),

        // The two fixture files are generated from the Node core by
        // scripts/parity/gen*Fixtures.mjs and replayed to prove the ports agree
        // with the reference implementation frame-for-frame.
        .testTarget(
            name: "FirstAidVisionMathTests",
            dependencies: ["FirstAidVisionMath"],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "FirstAidRoutingTests",
            dependencies: ["FirstAidRouting", "FirstAidDomain", "FirstAidKnowledge"],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "FirstAidEngineTests", dependencies: ["FirstAidEngine", "FirstAidDomain", "FirstAidKnowledge"]),
        .testTarget(name: "FirstAidDispatchTests", dependencies: ["FirstAidDispatch"]),
        .testTarget(
            name: "FirstAidReportTests",
            dependencies: ["FirstAidReport"],
            resources: [.process("Resources")]
        ),

        // Runs the shared conformance corpus generated from the Node core by
        // scripts/ios/genConformance.mjs. The Kotlin suite consumes the same corpus,
        // so a semantic change in /src turns both ports red on exactly what moved.
        .testTarget(
            name: "FirstAidConformanceTests",
            dependencies: [
                "FirstAidDomain", "FirstAidKnowledge", "FirstAidVisionMath",
                "FirstAidRouting", "FirstAidEngine", "FirstAidDispatch", "FirstAidReport",
            ],
            resources: [.copy("Resources")]
        ),
    ]
)
