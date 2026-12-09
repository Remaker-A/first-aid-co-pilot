#if os(iOS)
import AVFoundation
import FirstAidLiveCore
import FirstAidVisionMath
import SwiftUI

/// The camera as the screen's ground, not an inset.
///
/// Replaces the draggable picture-in-picture window Android uses. The PiP can be
/// dragged off-screen with no way to bring it back, and the whole class of bug
/// disappears by not having a movable window at all. Full-bleed also gives the
/// rescuer a far better read on whether the patient's torso is actually in frame,
/// which is the only reason the preview exists.
///
/// Note this is the **back** camera (`CprPoseCamera` pins `position: .back`), so
/// it shows the patient. It is not a self-view.
struct CameraStageLayer: View {
    let session: AVCaptureSession
    @ObservedObject var poseOverlay: CprPoseOverlaySource
    let configuration: CprCameraConfiguration
    let onOpenSettings: () -> Void

    var body: some View {
        CameraPreviewView(session: session)
            .overlay {
                // Text sits on top of live video, which has no contrast guarantee
                // whatsoever. These two gradients buy back the top and bottom
                // bands where the chrome and the instruction live.
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [FAColor.background.opacity(0.92), .clear],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 220)
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [.clear, FAColor.background.opacity(0.92)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 260)
                }
                .allowsHitTesting(false)
            }
            .overlay {
                RescuerPoseOverlay(snapshot: poseOverlay.snapshot)
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    Button(action: onOpenSettings) {
                        HStack(spacing: 6) {
                            Image(systemName: configuration.isSpatialRequested ? "view.3d" : "video.fill")
                            Text(configuration.modeLabel)
                                .font(.caption.weight(.bold))
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(FAColor.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 38)
                        .background(FAColor.scrim)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(FAColor.cardStroke, lineWidth: 1))
                    }
                    .accessibilityLabel("摄像头模式：\(configuration.modeLabel)，点按更改")

                    if configuration.isSpatialRequested, let spatial = poseOverlay.spatial {
                        Label(
                            SpatialGuidancePresentation.label(for: spatial.status),
                            systemImage: spatial.status == .active
                                ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(spatial.status == .active ? FAColor.progress : FAColor.warning)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(FAColor.scrim)
                        .clipShape(Capsule())
                        .accessibilityLabel(SpatialGuidancePresentation.label(for: spatial.status))
                    }
                }
                .padding(.top, 54)
                .padding(.leading, FASpace.screen)
            }
    }
}

private struct RescuerPoseOverlay: View {
    let snapshot: CprPoseOverlaySnapshot?

    private static let bones: [(Int, Int)] = [
        (BlazePoseLandmarkIndex.leftShoulder, BlazePoseLandmarkIndex.rightShoulder),
        (BlazePoseLandmarkIndex.leftShoulder, BlazePoseLandmarkIndex.leftElbow),
        (BlazePoseLandmarkIndex.leftElbow, BlazePoseLandmarkIndex.leftWrist),
        (BlazePoseLandmarkIndex.rightShoulder, BlazePoseLandmarkIndex.rightElbow),
        (BlazePoseLandmarkIndex.rightElbow, BlazePoseLandmarkIndex.rightWrist),
        (BlazePoseLandmarkIndex.leftShoulder, BlazePoseLandmarkIndex.leftHip),
        (BlazePoseLandmarkIndex.rightShoulder, BlazePoseLandmarkIndex.rightHip),
        (BlazePoseLandmarkIndex.leftHip, BlazePoseLandmarkIndex.rightHip),
    ]

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                guard let frame = snapshot?.frame,
                      frame.width > 0, frame.height > 0,
                      size.width > 0, size.height > 0
                else { return }

                let sourceWidth = CGFloat(frame.width)
                let sourceHeight = CGFloat(frame.height)
                let scale = max(size.width / sourceWidth, size.height / sourceHeight)
                let renderedWidth = sourceWidth * scale
                let renderedHeight = sourceHeight * scale
                let originX = (size.width - renderedWidth) / 2
                let originY = (size.height - renderedHeight) / 2

                func point(_ index: Int) -> CGPoint? {
                    guard let landmark = frame.landmarks[index],
                          landmark.x.isFinite, landmark.y.isFinite,
                          landmark.visibility.isFinite, landmark.visibility > 0
                    else { return nil }
                    return CGPoint(
                        x: originX + CGFloat(landmark.x) * renderedWidth,
                        y: originY + CGFloat(landmark.y) * renderedHeight
                    )
                }

                var skeleton = Path()
                for (start, end) in Self.bones {
                    guard let startPoint = point(start), let endPoint = point(end) else { continue }
                    skeleton.move(to: startPoint)
                    skeleton.addLine(to: endPoint)
                }
                context.stroke(
                    skeleton,
                    with: .color(FAColor.info.opacity(0.92)),
                    style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
                )

                for index in BlazePoseLandmarkIndex.required {
                    guard let joint = point(index) else { continue }
                    let marker = CGRect(x: joint.x - 4, y: joint.y - 4, width: 8, height: 8)
                    context.fill(Path(ellipseIn: marker), with: .color(FAColor.progress))
                    context.stroke(
                        Path(ellipseIn: marker),
                        with: .color(FAColor.background.opacity(0.9)),
                        lineWidth: 1
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
