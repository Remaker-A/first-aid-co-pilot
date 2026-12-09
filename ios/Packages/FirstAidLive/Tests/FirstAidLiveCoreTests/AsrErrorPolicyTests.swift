import Foundation
import Testing

@testable import FirstAidLiveCore

@Suite("ASR error policy")
struct AsrErrorPolicyTests {

    private let assistant = AsrErrorPolicy.assistantDomain
    private let local = AsrErrorPolicy.localSpeechDomain

    // MARK: - The two errors that are not failures

    /// The regression this type exists for. Silence is the normal state of a
    /// resuscitation, and it used to spend the failure budget: three quiet
    /// stretches and the microphone stopped for good, mid-CPR.
    @Test("no speech detected rotates without spending the budget")
    func noSpeechIsQuiet() {
        #expect(
            AsrErrorPolicy.action(domain: assistant, code: 1110, isOnDevice: true)
                == .rotateQuietly
        )
        #expect(
            AsrErrorPolicy.action(domain: assistant, code: 1110, isOnDevice: false)
                == .rotateQuietly
        )
    }

    /// We cancel the in-flight task on every rotation. Counting our own
    /// cancellations as recogniser failures made rotation self-limiting.
    @Test("cancellation codes rotate without spending the budget", arguments: [216, 301, 1700])
    func cancellationIsQuiet(code: Int) {
        #expect(
            AsrErrorPolicy.action(domain: assistant, code: code, isOnDevice: true)
                == .rotateQuietly
        )
        #expect(
            AsrErrorPolicy.action(domain: local, code: code, isOnDevice: true) == .rotateQuietly
        )
    }

    // MARK: - The recoverable one

    @Test("missing on-device assets fall back to the server", arguments: [1101, 1107])
    func onDeviceAssetFailure(code: Int) {
        #expect(
            AsrErrorPolicy.action(domain: assistant, code: code, isOnDevice: true)
                == .fallBackToServer
        )
    }

    /// The same code from a server task means the speech process itself is
    /// unhealthy. There is nowhere left to fall back to, so it has to count --
    /// otherwise the service retries a broken path forever and never reports it.
    @Test("the same codes count as failures once already on the server", arguments: [1101, 1107])
    func onDeviceAssetFailureOffDevice(code: Int) {
        #expect(
            AsrErrorPolicy.action(domain: assistant, code: code, isOnDevice: false)
                == .countAsFailure
        )
    }

    // MARK: - Everything else

    @Test("an unrecognised code in a speech domain counts as a failure")
    func unknownSpeechCode() {
        #expect(
            AsrErrorPolicy.action(domain: assistant, code: 203, isOnDevice: true)
                == .countAsFailure
        )
    }

    /// Not swallowed by code number alone: 1110 in some other domain is not
    /// "no speech detected", and treating it as benign would hide a real fault.
    @Test("codes are only interpreted inside the speech domains")
    func foreignDomain() {
        #expect(
            AsrErrorPolicy.action(domain: NSURLErrorDomain, code: 1110, isOnDevice: true)
                == .countAsFailure
        )
        #expect(
            AsrErrorPolicy.action(domain: "com.example.other", code: 1101, isOnDevice: true)
                == .countAsFailure
        )
    }

    @Test("NSError overload agrees with the raw overload")
    func nsErrorOverload() {
        let error = NSError(domain: assistant, code: 1110)
        #expect(AsrErrorPolicy.action(for: error, isOnDevice: true) == .rotateQuietly)
    }

    @Test("the log line carries domain, code and message")
    func description() {
        let line = AsrErrorPolicy.describe(domain: assistant, code: 1101, message: "boom")
        #expect(line.contains(assistant))
        #expect(line.contains("1101"))
        #expect(line.contains("boom"))
    }
}
