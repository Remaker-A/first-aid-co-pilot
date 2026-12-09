import FirstAidDispatch
import FirstAidDomain
import FirstAidLiveCore
import FirstAidLiveUI
import FirstAidRouting
import GemmaRunnerCore
import SwiftUI
import UIKit

/// Hosts the live coach, and owns the one thing the package cannot: the sinks.
///
/// `LiveTtsSink` and `LiveHapticSink` are app-target types (they reach for
/// `AVSpeechSynthesizer` and `CHHapticEngine`), so the dispatcher is assembled
/// here and injected. `UiSink` and `ToolSink` are used unwrapped -- the view
/// model reads their payloads straight off `DispatchResult.deliveries`, so the
/// `LiveUiSink`/`LiveToolSink` callback wrappers are no longer needed on this
/// path. They remain for the preset demo below.
struct ContentView: View {
    @MainActor private static let emergencyLocation = EmergencyLocationService()

    /// Assembled once, read from several places: the view model drives the UI, the
    /// NLU stack needs prewarming, and `SelfTestRunner` drives the same instance
    /// rather than building its own. `@MainActor` because `makeViewModel` is, and a
    /// static initialiser has no isolation of its own to inherit.
    ///
    /// Not `private` on purpose. `SelfTestRunner` used to call `makeViewModel()`
    /// again, which under `--nlu` assembled a **second** `LiteRTInferenceRunner`
    /// and a second `GemmaNLUEngine` -- the exact duplication `GemmaNluSetup`'s
    /// comment warns about, and worse than wasteful: only the ContentView stack is
    /// prewarmed, so `LiteRTInferenceRunner.run` on the self-test's copy returns
    /// `engine_not_ready` (it does not lazy-load, by design). Every model call in a
    /// `--nlu --self-test` run therefore declined for a reason unrelated to what
    /// was being tested.
    @MainActor static let assembled = ContentView.makeViewModel()
    @StateObject private var viewModel = ContentView.assembled.viewModel

    /// Memoised so the model is loaded exactly once no matter how many callers ask.
    ///
    /// Load-bearing under `--self-test`, where both this view's `.task` and
    /// `SelfTestRunner` want a warm engine. `LiteRTInferenceRunner` is an `actor`
    /// whose `prewarm` guards on `engine == nil` and then *awaits* the model
    /// lookup, so two concurrent calls can both pass the guard and each initialise
    /// a ~2.4 GB engine. Main-actor isolation on this memo makes that unreachable:
    /// the second caller awaits the first one's Task instead of starting its own.
    @MainActor private static var prewarmTask: Task<GemmaNluSetup.PrewarmResult?, Never>?

    @MainActor static func prewarmGemma() async -> GemmaNluSetup.PrewarmResult? {
        if prewarmTask == nil {
            prewarmTask = Task { await assembled.nlu?.prewarm() }
        }
        return await prewarmTask?.value
    }

    /// True only while an opted-in Gemma feature is loading its shared model.
    /// Without `--nlu` or `--open-question`, the overlay never mounts and launch
    /// is unchanged.
    @State private var prewarming = GemmaNluSetup.isEnabled
    @Environment(\.scenePhase) private var scenePhase

    /// No `NavigationStack`, and no navigation title.
    ///
    /// `CoachRootView` is full-bleed and pins its own chrome with
    /// `safeAreaInset`; a system navigation bar on top of that would both eat the
    /// space the status rail needs and paint a light chrome over a deliberately
    /// dark screen. The sink self-test, which used to be a toolbar item, now
    /// lives behind the `--sink-demo` launch argument -- it is a developer tool,
    /// and a rescuer has no reason to reach it.
    var body: some View {
        Group {
            if Self.showsSinkDemo {
                NavigationStack { SinkDemoView() }
            } else {
                CoachRootView(viewModel: viewModel)
                    .task {
                        // Startup is the only place allowed to prompt. The S5
                        // one-shot path only reads an already-authorized service.
                        Self.emergencyLocation.requestInitialAuthorizationIfNeeded()
                        // A candidate is only read and displayed here. It does
                        // not restore a session or open any device resource.
                        viewModel.loadRecoveryCandidate()
                        // Load the model off the first rescue turn. No-op without
                        // `--nlu` or `--open-question`; with either flag, the one
                        // shared model stack is warmed exactly once.
                        if let result = await Self.prewarmGemma() {
                            switch result {
                            case .ready(let backend, let initMs):
                                viewModel.markGemmaReady(backend: backend, prewarmMs: initMs)
                            case .failed(let reason):
                                viewModel.markGemmaRuleMode(reason: reason)
                            case .notLoaded:
                                viewModel.markGemmaRuleMode(reason: "model_not_loaded")
                            }
                        }
                        prewarming = false
                    }
                    // Blocks input rather than dimming: taps during the load do
                    // nothing anyway, and a screen that accepts them looks broken.
                    .overlay { if prewarming { PrewarmOverlay() } }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                viewModel.appDidBecomeActive()
            case .inactive, .background:
                viewModel.appDidEnterBackground()
            @unknown default:
                break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            viewModel.flushRecoveryCheckpoint()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            // Best effort only: iOS normally does not grant termination time, so
            // every reducer turn and background transition already checkpoints.
            viewModel.flushRecoveryCheckpoint()
        }
    }

    private static var showsSinkDemo: Bool {
        ProcessInfo.processInfo.arguments.contains("--sink-demo")
    }

    /// Sink order is the delivery order, and `channels` is order-sensitive on the
    /// wire -- it matches `GuidanceDispatcher.defaultSinks()` for that reason.
    ///
    /// The one non-obvious wiring is the synthesizer: `LiveTtsSink` speaks through
    /// the instance owned by `SpeechPlaybackMonitor`, not one of its own. That is
    /// what lets the monitor know when the coach is talking, which is what closes
    /// the microphone while it does. Handing `LiveTtsSink` a default synthesizer
    /// here would leave the app listening to itself, with no error to show for it.
    /// Returns the haptic sink alongside the view model so `SelfTestRunner` can
    /// read its beat counters. Nothing else needs it -- but "the metronome is
    /// silent" is unfalsifiable without them.
    @MainActor
    static func makeViewModel() -> (
        viewModel: LiveSessionViewModel, haptic: LiveHapticSink, nlu: GemmaNluSetup.Stack?
    ) {
        let playbackMonitor = SpeechPlaybackMonitor()

        // The audible metronome rides the haptic sink's timer instead of owning
        // one. `click` stays alive through this closure, which the sink holds,
        // which the dispatcher holds -- see `LiveHapticSink.onTick`.
        let hapticSink = LiveHapticSink()
        let click = MetronomeClick()
        // Retain the normal TTS sink so Function D can use the exact same
        // synthesizer/monitor rather than creating competing audio output.
        let ttsSink = LiveTtsSink(playbackMonitor: playbackMonitor)

        let dispatcher = GuidanceDispatcher(
            sinks: [
                UiSink(),
                ttsSink,
                hapticSink,
                ToolSink(),
            ]
        )
        // Both NLU switches are set from one condition, and they have to be:
        // `intentNluEnabled` is what makes `ResolvedIntent.escalated` ever true,
        // and `escalated` is the only thing that consults the augmentor. Setting
        // one without the other yields either a dead augmentor or an escalation
        // with nowhere to go.
        let nlu = GemmaNluSetup.makeStack()
        let proactiveOutput: LiveProactiveCueOutput?
        if nlu?.proactive != nil {
            proactiveOutput = LiveProactiveCueOutput(tts: ttsSink, playbackMonitor: playbackMonitor)
        } else {
            proactiveOutput = nil
        }
        let viewModel = LiveSessionViewModel(
            dispatcher: dispatcher,
            speech: SpeechRecognizerService(),
            playbackMonitor: playbackMonitor,
            camera: CprPoseCamera(),
            resolverOptions: IntentResolver.Options(
                intentNluEnabled: nlu?.augmentor != nil,
                // The app is where the paraphrase-recovery stack gets switched on.
                // It defaults to off inside `IntentResolver` so the 73
                // `intent_routing` conformance cases -- generated from a JS oracle
                // that has none of these layers -- stay green; the shipped build is
                // the only place the wider behaviour is wanted. See
                // docs/iOS_Voice_Robustness_Plan.md.
                paraphraseRecovery: GemmaNluSetup.isGemmaDemo ? .gemmaDemo : .enabled
            ),
            nlu: nlu?.augmentor,
            openQuestionAnswerer: nlu?.openQuestion,
            handoverNarrativeRuntime: nlu?.handover,
            // L4. How long a turn that produced *nothing* may wait for the model
            // before falling through to L3. Phase 0.5 measured the four Gemma
            // seams at p95 344/468/339/576 ms against a 1500 ms budget, so 700 ms
            // sits above p95 and inside budget: the common case answers, the tail
            // is abandoned rather than allowed to stall the coach. The view model
            // nils this out when `nlu` is nil, so a build without `--nlu` cannot
            // spend the wait to learn nothing.
            syncNluDeadlineMs: LiveNluTurnPolicy.synchronousDeadlineMs(
                isGemmaDemo: GemmaNluSetup.isGemmaDemo
            ),
            // L3. Speaks a stage-specific question when a turn produces no fact, and
            // points at the on-screen button after two consecutive misses. Without
            // it a miss is silent, which is what trains a rescuer to repeat the
            // phrasing that just failed.
            clarifier: ClarifyPrompter(),
            proactivePolisher: nlu?.proactive,
            proactiveDeliverer: proactiveOutput,
            persistence: makeEmergencySessionStore(),
            emergencyLocation: Self.emergencyLocation,
            gemmaRuntimeEnabled: nlu != nil
        )

        // Surface each background pass in the live log. Without this an
        // on-device correction is invisible until the same phrase recurs, which
        // makes "is Gemma running at all" unanswerable on device.
        nlu?.augmentor?.onResolution = { [weak viewModel] transcript, outcome in
            switch outcome {
            case .resolved(let label):
                viewModel?.appendDiagnostic("Gemma NLU: \"\(transcript)\" -> \(label)")
            case .declined:
                viewModel?.appendDiagnostic("Gemma NLU: \"\(transcript)\" -> 无标签")
            case .throttled:
                break  // Cache hit or budget guard; not worth a log line per turn.
            }
        }

        nlu?.augmentor?.onEngineResult = { [weak viewModel] _, stage, result in
            let status: GemmaActivityStatus
            switch result.outcome {
            case .accepted: status = .accepted
            case .queueDropped: status = .queueDropped
            case .guardRejected, .noMatch: status = .rejected
            case .disabled, .invalidRequest, .stageDisabled, .promptTooLong, .modelFailed:
                status = .fallback
            }
            viewModel?.recordGemmaActivity(
                kind: .stageIntent, stage: stage, status: status,
                latencyMs: result.latencyMs,
                label: result.resolution?.intent,
                disposition: nil, reason: result.reason ?? result.outcome.rawValue
            )
        }

        nlu?.openQuestion?.onDiagnostic = { [weak viewModel] diagnostic in
            viewModel?.appendDiagnostic(
                "开放问答诊断: 类别=\(diagnostic.category ?? "safe_fallback")"
                    + " | 规则首答=\(diagnostic.ruleAnswerUsed ? "已使用" : "未使用")"
                    + " | 模型=\(diagnostic.modelStatus.rawValue)"
                    + (diagnostic.guardRejection.map { " | guard=\($0)" } ?? "")
            )
            let status: GemmaActivityStatus
            switch diagnostic.modelStatus {
            case .started: status = .started
            case .accepted: status = .accepted
            case .guardRejected, .declined: status = .fallback
            case .invalidated: status = .rejected
            case .throttled: status = .queueDropped
            }
            viewModel?.recordGemmaActivity(
                kind: .openQuestion, stage: viewModel?.ui.stage,
                status: status, latencyMs: nil,
                label: diagnostic.category, disposition: nil,
                reason: diagnostic.guardRejection ?? diagnostic.modelStatus.rawValue
            )
        }

        // Wired after the view model exists, because all three effects hang off
        // this one callback: the click, the vibration (inside the sink), and the
        // on-screen pulse. One timer, three outputs, no phase drift between them.
        //
        // `weak` matters: the sink is owned by the dispatcher, which is owned by
        // the view model, so a strong capture here would close the cycle.
        // `assumeIsolated` is sound because the sink's `Timer` is scheduled on the
        // main run loop.
        hapticSink.onTick = { [weak viewModel] in
            click.tick()
            MainActor.assumeIsolated { viewModel?.metronome.tick() }
        }
        return (viewModel, hapticSink, nlu)
    }

    /// The Core store is path-agnostic for testability. The app layer supplies
    /// its Application Support directory and the iOS data-protection policy.
    /// Core owns neither the sandbox path nor the platform attribute.
    @MainActor
    private static func makeEmergencySessionStore() -> EmergencySessionPersisting? {
        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        let directory = applicationSupport
            .appendingPathComponent("FirstAidCopilot", isDirectory: true)
            .appendingPathComponent("EmergencySession", isDirectory: true)
        let fileManager = FileManager.default
        return FileEmergencySessionStore(
            directory: directory,
            fileProtectionApplier: { url in
                // This permits crash recovery after the first device unlock but
                // prevents the snapshot from being readable before initial
                // authentication. Treat an unverified attribute as a failed save.
                try fileManager.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: url.path
                )
                let attributes = try fileManager.attributesOfItem(atPath: url.path)
                guard let protection = attributes[.protectionKey] as? FileProtectionType,
                      protection == .completeUntilFirstUserAuthentication
                else {
                    throw EmergencySessionStoreError.fileProtectionNotApplied
                }
            }
        )
    }
}

/// The original canned-preset screen, kept because it is the only thing that
/// exercises a sink in isolation from the state machine -- useful when the
/// question is "did the haptic engine start" rather than "did the rules fire".
struct SinkDemoView: View {
    @StateObject private var viewModel = DispatchViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 8) {
                    ForEach(DemoActionCatalog.all) { preset in
                        Button(preset.label) { viewModel.dispatch(preset) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                if let payload = viewModel.uiPayload {
                    Text(payload["main_text"]?.stringValue ?? "").font(.title3.bold())
                    Text(payload["secondary_text"]?.stringValue ?? "")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(viewModel.log, id: \.self) { line in
                    Text(line).font(.caption2.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .navigationTitle("Sink 自检")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    ContentView()
}
