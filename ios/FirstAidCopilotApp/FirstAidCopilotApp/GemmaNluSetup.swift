import Foundation
import FirstAidHandoverBridge
import FirstAidNluBridge
import FirstAidOpenQuestionBridge
import GemmaRunnerCore
import GemmaRunnerLiteRT

/// Assembles the on-device Gemma NLU stack for the shipping app.
///
/// This is the one place the three layers meet, and it is an app-target file
/// because only the app knows which of them to use: `GemmaRunnerLiteRT` supplies
/// the LiteRT-backed `InferenceRunner`, `GemmaRunnerCore` the gated engine, and
/// `FirstAidNluBridge` the orchestration the live session talks to.
///
/// ## Default off
///
/// Without `--nlu` on the command line this returns nil, `EdgeGemmaFeatureFlags`
/// stays at its all-false default, and `IntentResolver.Options.intentNluEnabled`
/// stays false — so the resolver never escalates, the augmentor is never
/// consulted, and the 2.4 GB model is never even located. A build launched
/// without the flag behaves exactly as it did before this feature existed, which
/// is what makes the regression check in `SelfTestRunner` meaningful.
@MainActor
enum GemmaNluSetup {
    enum PrewarmResult: Sendable, Equatable {
        case notLoaded
        case ready(backend: String, initMs: Int)
        case failed(String)
    }

    /// Launch argument that turns the feature on, mirroring the GemmaRunner
    /// harness's `--autorun-*` flags.
    static let launchFlag = "--nlu"
    /// Function C is independently opt-in and does not turn on NLU write-back.
    static let openQuestionLaunchFlag = "--open-question"
    /// Function D is an explicit opt-in layered on NLU. Passing this argument
    /// alone does nothing: both switches must be present before the app creates
    /// a polishing adapter or allows companion output.
    static let proactiveLaunchFlag = "--proactive"
    static let handoverLaunchFlag = "--handover-narrative"
    static let demoLaunchFlag = "--gemma-demo"

    static var isEnabled: Bool {
        launchConfiguration.shouldAssembleModel
    }

    static var isNluEnabled: Bool {
        launchConfiguration.flags.nluActive
    }

    static var isOpenQuestionEnabled: Bool {
        launchConfiguration.flags.openQuestionActive
    }

    static var isProactiveEnabled: Bool {
        launchConfiguration.flags.proactiveActive
    }

    static var isHandoverEnabled: Bool {
        launchConfiguration.flags.handoverActive
    }

    static var isGemmaDemo: Bool {
        launchConfiguration.isGemmaDemo
    }

    private static var launchConfiguration: EdgeGemmaLaunchConfiguration {
        EdgeGemmaLaunchConfiguration(
            arguments: ProcessInfo.processInfo.arguments,
            isGemmaDemoBuild: isGemmaDemoBuild
        )
    }

    /// `GemmaDemo` writes this generated Info.plist key at build time. Parsing
    /// both NSNumber and String keeps command-line builds and Xcode launches
    /// equivalent, while ordinary Debug/Release remain false by default.
    private static var isGemmaDemoBuild: Bool {
        let value = Bundle.main.object(forInfoDictionaryKey: "GemmaDemoEnabled")
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String {
            return ["1", "true", "yes"].contains(text.lowercased())
        }
        return false
    }

    /// The assembled stack. `engine` is kept alongside `augmentor` only so the
    /// host can prewarm and shut it down; the live session talks exclusively to
    /// `augmentor` through the `LiveNluAugmenting` protocol.
    struct Stack {
        let augmentor: GemmaNluAugmentor?
        let nluEngine: GemmaNLUEngine?
        let openQuestion: FirstAidOpenQuestionBridge?
        let handover: EdgeHandoverNarrativeRuntime?
        let runner: LiteRTInferenceRunner
        let scheduler: PriorityScheduler
        /// Nil unless both `--nlu` and `--proactive` are present.
        let proactive: GemmaProactiveCuePolisher?

        /// Load the model and allocate the KV cache before the first rescue turn.
        ///
        /// Worth several seconds at launch: `LiteRTInferenceRunner.run` returns
        /// `engine_not_ready` rather than lazy-loading, precisely so a 30 s model
        /// load can never land in the middle of a resuscitation.
        func prewarm() async -> PrewarmResult {
            let thermal = ThermalState(ProcessInfo.processInfo.thermalState.rawValue)
            if let reason = ModelPrewarmThermalPolicy.rejectionReason(for: thermal) {
                return .failed(reason)
            }
            await scheduler.prewarm()
            switch await runner.currentReadiness {
            case .notLoaded: return .notLoaded
            case .ready(let backend, let initMs): return .ready(backend: backend, initMs: initMs)
            case .failed(let reason): return .failed(reason)
            }
        }

        func shutdown() async {
            await scheduler.close()
        }
    }

    static func makeStack() -> Stack? {
        let configuration = launchConfiguration
        guard configuration.shouldAssembleModel else { return nil }
        let flags = configuration.flags

        // One LiteRT runner and one priority scheduler for every Gemma seam.
        // This is load-bearing: creating a second proactive stack would load a
        // second multi-GB model and allow cosmetic wording to compete outside
        // the NLU queue. `.polish` is priority 2, below NLU's priority 0.
        let runner = LiteRTInferenceRunner()
        let scheduler = PriorityScheduler(
            runner: runner, maxQueueDepth: flags.maxQueueDepth
        )
        let nluEngine = flags.nluActive
            ? GemmaNLUEngine(scheduler: scheduler, flags: flags)
            : nil
        let openQuestionEngine = flags.openQuestionActive
            ? OpenQuestionEngine(scheduler: scheduler, flags: flags)
            : nil
        let proactive = isProactiveEnabled
            ? GemmaProactiveCuePolisher(
                polisher: GemmaProactivePolisher(scheduler: scheduler, flags: flags)
            )
            : nil
        let handover = flags.handoverActive
            ? EdgeHandoverNarrativeRuntime(scheduler: scheduler)
            : nil
        return Stack(
            augmentor: nluEngine.map { GemmaNluAugmentor(resolver: $0) },
            nluEngine: nluEngine,
            openQuestion: openQuestionEngine.map { FirstAidOpenQuestionBridge(resolver: $0) },
            handover: handover,
            runner: runner,
            scheduler: scheduler,
            proactive: proactive
        )
    }
}
