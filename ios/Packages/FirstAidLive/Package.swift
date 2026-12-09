// swift-tools-version: 5.9
import PackageDescription

// FirstAidLive -- the app layer that sits between FirstAidCore (the platform-free
// rule engine) and the iPhone.
//
// Why this is a separate package rather than more targets inside FirstAidCore:
//
// 1. FirstAidCore's manifest declares "ZERO dependencies and none of its targets
//    may import AVFoundation, UIKit, CoreML, or any other Apple framework", and
//    that boundary is compiler-enforced on purpose. Speech, Vision and
//    AVFoundation live here precisely so they can never leak into the rules.
// 2. FirstAidCore's manifest also says all of its targets are declared up front
//    "so that parallel work never has to edit this manifest and collide". A new
//    package adds nothing to it.
//
// Why the app target links this instead of holding the sources itself: the
// committed .xcodeproj registers every Swift file individually, so a file added
// to the app target means either xcodegen (not guaranteed installed) or hand
// surgery on project.pbxproj. A package directory is globbed -- adding a file
// costs nothing.
let package = Package(
    name: "FirstAidLive",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "FirstAidLive", targets: ["FirstAidLiveCore", "FirstAidLiveUI"]),
    ],
    dependencies: [
        .package(path: "../FirstAidCore"),
    ],
    targets: [
        // Session orchestration and the pure half of perception: building
        // PerceptionEvents from the five input paths, the ASR final gate, the
        // Vision-to-BlazePose coordinate mapping. Imports Foundation and
        // FirstAidCore only, so `swift test` runs it on macOS in seconds with no
        // simulator and no code signing -- the same property that makes
        // FirstAidCore's suite cheap to run.
        .target(
            name: "FirstAidLiveCore",
            dependencies: [.product(name: "FirstAidCore", package: "FirstAidCore")]
        ),

        // Platform inputs and the coach UI: SFSpeechRecognizer, AVCaptureSession +
        // Vision, SwiftUI screens. Everything here is wrapped in `#if os(iOS)` so
        // the macOS test build compiles it away rather than failing on UIKit.
        .target(
            name: "FirstAidLiveUI",
            dependencies: [
                "FirstAidLiveCore",
                .product(name: "FirstAidCore", package: "FirstAidCore"),
            ]
        ),

        .testTarget(
            name: "FirstAidLiveCoreTests",
            dependencies: [
                "FirstAidLiveCore",
                .product(name: "FirstAidCore", package: "FirstAidCore"),
            ]
        ),
        .testTarget(
            name: "FirstAidLiveUITests",
            dependencies: [
                "FirstAidLiveUI",
                "FirstAidLiveCore",
                .product(name: "FirstAidCore", package: "FirstAidCore"),
            ]
        ),
    ]
)
