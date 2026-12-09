#if os(iOS)
import AVFoundation
import SwiftUI
import UIKit

/// Small live preview of the pose camera.
///
/// Its job is aiming, not observation: the rescuer needs to know the patient's
/// torso is actually in frame, and nothing more. It stays deliberately small so it
/// cannot compete with the instruction text -- someone doing compressions should
/// be looking at the patient, and glancing at words, not at a video of themselves.
public struct CameraPreviewView: UIViewRepresentable {
    private let session: AVCaptureSession

    public init(session: AVCaptureSession) {
        self.session = session
    }

    public func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        // `.resizeAspectFill` rather than `.resizeAspect`: a letterboxed inset
        // wastes the little space this gets, and the crop never hides anything
        // that matters -- the pose detection reads the full frame regardless of
        // what the preview shows.
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    public func updateUIView(_ uiView: PreviewView, context: Context) {}

    /// A UIView backed directly by `AVCaptureVideoPreviewLayer`.
    ///
    /// Overriding `layerClass` rather than adding a sublayer means the layer is
    /// resized by the layout system for free. A manually added sublayer needs its
    /// frame updated on every bounds change, and forgetting that shows up as a
    /// preview stuck at its initial size after a rotation.
    public final class PreviewView: UIView {
        public override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer {
            // Safe by construction: `layerClass` guarantees the type.
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}
#endif
