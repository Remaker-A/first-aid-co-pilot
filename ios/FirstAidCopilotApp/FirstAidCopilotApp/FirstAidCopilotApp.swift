import SwiftUI

@main
struct FirstAidCopilotApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    // Launched with --self-test (see
                    // scripts/ios/Run-FirstAidCopilotAppOnDevice.sh): replays a
                    // scripted rescue through the real
                    // LiveSession/AgentTurnRunner/GuidanceDispatcher pipeline,
                    // prints stage and action per turn plus the handover report,
                    // then exits. This environment has no UI-automation tooling,
                    // so it is the only way to observe real on-device behaviour.
                    if ProcessInfo.processInfo.arguments.contains("--self-test") {
                        await SelfTestRunner.run()
                    }
                }
        }
    }
}
