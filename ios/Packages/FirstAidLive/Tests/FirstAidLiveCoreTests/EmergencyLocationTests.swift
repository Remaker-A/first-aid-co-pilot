import Testing

@testable import FirstAidLiveCore

@Suite("Emergency location contract")
struct EmergencyLocationTests {

    /// This fails if a denied, restricted, or unavailable location service ever
    /// prompts the rescuer at launch instead of only the undecided state.
    @Test("only undetermined launch status requests authorization")
    func authorizationPolicy() {
        #expect(EmergencyLocationAuthorization.notDetermined.shouldRequestAtLaunch)
        #expect(!EmergencyLocationAuthorization.authorized.shouldRequestAtLaunch)
        #expect(!EmergencyLocationAuthorization.denied.shouldRequestAtLaunch)
        #expect(!EmergencyLocationAuthorization.restricted.shouldRequestAtLaunch)
        #expect(!EmergencyLocationAuthorization.servicesDisabled.shouldRequestAtLaunch)

        #expect(!EmergencyLocationAuthorization.notDetermined.canReadLocation)
        #expect(EmergencyLocationAuthorization.authorized.canReadLocation)
        #expect(!EmergencyLocationAuthorization.denied.canReadLocation)
        #expect(!EmergencyLocationAuthorization.restricted.canReadLocation)
        #expect(!EmergencyLocationAuthorization.servicesDisabled.canReadLocation)
    }
}
