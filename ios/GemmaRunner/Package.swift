// swift-tools-version: 5.9
import PackageDescription

// Three layers, and the split between them is load-bearing:
//
// - `GemmaRunnerCore` has NO dependencies, on purpose. That is what lets the
//   whole NLU stack (policy, guards, coordinator, scheduler, engine) build and
//   test on macOS in seconds with no simulator and no code signing. Do not add a
//   dependency here.
// - `GemmaRunnerLiteRT` is the only target that imports LiteRT-LM. Its sources
//   are wrapped in `#if os(iOS)` because `CLiteRTLM.xcframework` is an iOS-only
//   binary target, so on macOS this target compiles to nothing and `swift test`
//   still runs.
// - `FirstAidNluBridge` joins the two type universes (GemmaRunnerCore's
//   `String` labels vs FirstAidCore's `Intent`/`AgentStage`). It depends on
//   Core, NOT on LiteRT — the concrete runner is injected by the app — so the
//   orchestration logic is testable on macOS against a fake runner.
let package = Package(
    name: "GemmaRunner",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "GemmaRunnerCore", targets: ["GemmaRunnerCore"]),
        .library(name: "GemmaRunnerLiteRT", targets: ["GemmaRunnerLiteRT"]),
        .library(name: "FirstAidNluBridge", targets: ["FirstAidNluBridge"]),
        .library(name: "FirstAidOpenQuestionBridge", targets: ["FirstAidOpenQuestionBridge"]),
        .library(name: "FirstAidHandoverBridge", targets: ["FirstAidHandoverBridge"]),
    ],
    dependencies: [
        .package(path: "Vendor/LiteRT-LM"),
        .package(path: "../Packages/FirstAidLive"),
    ],
    targets: [
        .target(
            name: "GemmaRunnerCore",
            path: "GemmaRunnerCore",
            resources: [.copy("Resources/knowledge")]
        ),
        .testTarget(
            name: "GemmaRunnerCoreTests",
            dependencies: ["GemmaRunnerCore"],
            path: "GemmaRunnerCoreTests"
        ),

        .target(
            name: "GemmaRunnerLiteRT",
            dependencies: [
                "GemmaRunnerCore",
                .product(
                    name: "LiteRTLM",
                    package: "LiteRT-LM",
                    condition: .when(platforms: [.iOS])
                ),
            ],
            path: "GemmaRunnerLiteRT"
        ),

        .target(
            name: "FirstAidNluBridge",
            dependencies: [
                "GemmaRunnerCore",
                .product(name: "FirstAidLive", package: "FirstAidLive"),
            ],
            path: "FirstAidNluBridge"
        ),
        .testTarget(
            name: "FirstAidNluBridgeTests",
            dependencies: [
                "FirstAidNluBridge",
                "GemmaRunnerCore",
                .product(name: "FirstAidLive", package: "FirstAidLive"),
            ],
            path: "FirstAidNluBridgeTests"
        ),
        .target(
            name: "FirstAidOpenQuestionBridge",
            dependencies: [
                "GemmaRunnerCore",
                .product(name: "FirstAidLive", package: "FirstAidLive"),
            ],
            path: "FirstAidOpenQuestionBridge"
        ),
        .testTarget(
            name: "FirstAidOpenQuestionBridgeTests",
            dependencies: [
                "FirstAidOpenQuestionBridge",
                "GemmaRunnerCore",
                .product(name: "FirstAidLive", package: "FirstAidLive"),
            ],
            path: "FirstAidOpenQuestionBridgeTests"
        ),
        .target(
            name: "FirstAidHandoverBridge",
            dependencies: [
                "GemmaRunnerCore",
                .product(name: "FirstAidLive", package: "FirstAidLive"),
            ],
            path: "FirstAidHandoverBridge"
        ),
        .testTarget(
            name: "FirstAidHandoverBridgeTests",
            dependencies: [
                "FirstAidHandoverBridge",
                "GemmaRunnerCore",
                .product(name: "FirstAidLive", package: "FirstAidLive"),
            ],
            path: "FirstAidHandoverBridgeTests"
        ),
    ]
)
