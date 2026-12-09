import Foundation

/// Pure interpretation of app launch arguments, kept out of the app target so
/// default-off and independent feature switches are regression-tested.
public struct EdgeGemmaLaunchConfiguration: Sendable, Equatable {
    public static let nluFlag = "--nlu"
    public static let openQuestionFlag = "--open-question"
    public static let proactiveFlag = "--proactive"
    public static let handoverFlag = "--handover-narrative"
    public static let demoFlag = "--gemma-demo"

    public let flags: EdgeGemmaFeatureFlags
    public let isGemmaDemo: Bool

    public init(arguments: [String], isGemmaDemoBuild: Bool = false) {
        let values = Set(arguments)
        let demo = isGemmaDemoBuild || values.contains(Self.demoFlag)
        let nlu = demo || values.contains(Self.nluFlag)
        let openQuestion = demo || values.contains(Self.openQuestionFlag)
        let proactive = demo || (nlu && values.contains(Self.proactiveFlag))
        let handover = demo || values.contains(Self.handoverFlag)
        let enabled = nlu || openQuestion || proactive || handover
        isGemmaDemo = demo
        flags = enabled
            ? EdgeGemmaFeatureFlags(
                enabled: true,
                nluEnabled: nlu,
                openQuestionEnabled: openQuestion,
                proactiveEnabled: proactive,
                handoverEnabled: handover
            )
            : .DISABLED
    }

    public var shouldAssembleModel: Bool { flags.enabled }
    public var shouldPrewarm: Bool { flags.enabled }
}
