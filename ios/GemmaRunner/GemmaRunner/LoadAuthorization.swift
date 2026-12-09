import Foundation
import AVFoundation
import GemmaRunnerCore

// MARK: - LoadAuthorization

/// Pre-authorizes camera/microphone access before the load harness starts.
///
/// Why this exists: `AVCaptureSession` and `AVAudioEngine` input trigger a modal
/// TCC prompt on first use. In an unattended CLI-driven run there is nobody to
/// tap "Allow", so without pre-authorization the load would either block on a
/// dialog or — worse — silently fail to start while the harness happily reports
/// running "under load". That would understate contention and produce optimistic
/// latency figures, which is exactly the kind of quiet wrongness this measurement
/// cannot tolerate.
///
/// The result is reported so the run can state honestly which loads were actually
/// applied rather than which were requested.
enum LoadAuthorization {

    struct Granted {
        let camera: Bool
        let microphone: Bool

        func satisfies(_ kind: LoadKind) -> Bool {
            (!kind.needsCameraAuthorization || camera)
                && (!kind.needsMicrophoneAuthorization || microphone)
        }
    }

    static func ensure(for kind: LoadKind) async -> Granted {
        // Sequential rather than concurrent: two simultaneous TCC prompts race for
        // the same modal presentation slot and one can be dropped, which would
        // leave a load silently unauthorized while we believe we asked for it.
        let camera = kind.needsCameraAuthorization ? await request(.video) : true
        let microphone = kind.needsMicrophoneAuthorization ? await request(.audio) : true
        return Granted(camera: camera, microphone: microphone)
    }

    private static func request(_ mediaType: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: mediaType)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}
