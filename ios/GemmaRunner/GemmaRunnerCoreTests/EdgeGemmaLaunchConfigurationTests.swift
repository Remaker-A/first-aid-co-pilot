import Testing
@testable import GemmaRunnerCore

@Suite("Edge Gemma launch configuration")
struct EdgeGemmaLaunchConfigurationTests {
    @Test("all model features are off by default")
    func defaultOff() {
        let config = EdgeGemmaLaunchConfiguration(arguments: [])
        #expect(!config.shouldAssembleModel)
        #expect(!config.shouldPrewarm)
        #expect(config.flags == .DISABLED)
    }

    @Test("the existing --nlu behavior stays unchanged")
    func nluOnly() {
        let config = EdgeGemmaLaunchConfiguration(arguments: ["app", "--nlu"])
        #expect(config.flags.enabled)
        #expect(config.flags.nluEnabled)
        #expect(!config.flags.openQuestionEnabled)
        #expect(config.flags.nluActive)
        #expect(!config.flags.openQuestionActive)
    }

    @Test("--open-question independently enables C without NLU write-back")
    func openQuestionOnly() {
        let config = EdgeGemmaLaunchConfiguration(arguments: ["app", "--open-question"])
        #expect(config.shouldAssembleModel)
        #expect(config.shouldPrewarm)
        #expect(config.flags.enabled)
        #expect(!config.flags.nluEnabled)
        #expect(config.flags.openQuestionEnabled)
        #expect(!config.flags.nluActive)
        #expect(config.flags.openQuestionActive)
    }

    @Test("both independent features can share one runner")
    func combined() {
        let config = EdgeGemmaLaunchConfiguration(arguments: ["app", "--nlu", "--open-question"])
        #expect(config.flags.nluActive)
        #expect(config.flags.openQuestionActive)
    }

    @Test("proactive remains layered on an enabled NLU stack")
    func proactiveDependency() {
        let alone = EdgeGemmaLaunchConfiguration(arguments: ["app", "--proactive"])
        let withNlu = EdgeGemmaLaunchConfiguration(arguments: ["app", "--nlu", "--proactive"])
        #expect(!alone.flags.proactiveActive)
        #expect(withNlu.flags.proactiveActive)
    }

    @Test("--handover-narrative independently enables S9 generation")
    func handoverOnly() {
        let config = EdgeGemmaLaunchConfiguration(arguments: ["app", "--handover-narrative"])
        #expect(config.flags.handoverActive)
        #expect(!config.flags.nluActive)
    }

    @Test("--gemma-demo enables all four model capabilities")
    func demoArgumentEnablesEverything() {
        let config = EdgeGemmaLaunchConfiguration(arguments: ["app", "--gemma-demo"])
        #expect(config.isGemmaDemo)
        #expect(config.flags.nluActive)
        #expect(config.flags.openQuestionActive)
        #expect(config.flags.proactiveActive)
        #expect(config.flags.handoverActive)
    }

    @Test("GemmaDemo build default works without launch arguments")
    func demoBuildSettingEnablesEverything() {
        let config = EdgeGemmaLaunchConfiguration(arguments: ["app"], isGemmaDemoBuild: true)
        #expect(config.isGemmaDemo)
        #expect(config.flags.handoverActive)
        #expect(config.flags.proactiveActive)
    }
}
