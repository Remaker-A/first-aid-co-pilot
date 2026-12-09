#if os(iOS)
import FirstAidLiveCore
import SwiftUI

/// One correction at a time, sized by how much it matters.
///
/// The decision itself lives in `CprCorrectionAdvice` -- clinical priority is not
/// a layout concern, and keeping it in `FirstAidLiveCore` means it is covered by
/// tests rather than by squinting at a phone. This view only renders.
///
/// **Renders nothing without a real measurement.** See
/// `CprCorrectionAdvice.advice(for:engineArrow:)`.
struct CprCorrectionHint: View {
    let metrics: CprLiveMetrics?
    /// `visual_overlay.correction_arrow` from the rule engine.
    var engineArrow: String?

    private var advice: CprCorrectionAdvice? {
        guard let metrics else { return nil }
        return CprCorrectionAdvice.advice(for: metrics, engineArrow: engineArrow)
    }

    var body: some View {
        if let advice {
            let calm = advice.severity == .calm
            HStack(spacing: FASpace.item) {
                HintGlyph(tint: tint(advice.severity), arrow: advice.arrow)
                    .frame(
                        width: calm ? FASize.minTouch : FASize.primaryControl,
                        height: calm ? FASize.minTouch : FASize.primaryControl
                    )

                Group {
                    if calm {
                        Text(advice.message).faTitle()
                    } else {
                        Text(advice.message).faHeadline()
                    }
                }
                .foregroundStyle(tint(advice.severity))
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(FASpace.section)
            // The fill stays constant; the *stroke* carries the escalation.
            // Android swaps `ScrimSoft` for `Scrim` to signal an alarm, but those
            // measure 1.05:1 and 1.00:1 against the background -- a change that is
            // real in code and invisible on glass.
            .faCard(
                fill: FAColor.scrimSoft,
                stroke: tint(advice.severity),
                lineWidth: calm ? 1 : 2
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(calm ? advice.message : "按压纠正：\(advice.message)")
            .accessibilityAddTraits(.updatesFrequently)
        }
    }

    private func tint(_ severity: CprCorrectionAdvice.Severity) -> Color {
        switch severity {
        case .alert: return FAColor.critical
        case .adjust: return FAColor.warning
        case .calm: return FAColor.progress
        }
    }
}

/// A crosshair, with an arrow when something needs moving.
///
/// Filled versus hollow centre is a second channel carrying the same judgement
/// as the colour: a rescuer with red-green colour blindness reads the shape.
struct HintGlyph: View {
    let tint: Color
    let arrow: CprCorrectionAdvice.Arrow?

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = size.width * 0.34
            let stroke = size.width * 0.06

            let ring = Path(
                ellipseIn: CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
            )
            context.stroke(ring, with: .color(tint.opacity(0.85)), lineWidth: stroke)

            var cross = Path()
            cross.move(to: CGPoint(x: center.x - radius, y: center.y))
            cross.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            cross.move(to: CGPoint(x: center.x, y: center.y - radius))
            cross.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            context.stroke(
                cross,
                with: .color(tint.opacity(0.85)),
                style: StrokeStyle(lineWidth: stroke, lineCap: .round)
            )

            if let arrow {
                context.stroke(
                    arrowPath(center: center, length: radius * 1.55, arrow: arrow),
                    with: .color(tint),
                    style: StrokeStyle(lineWidth: stroke * 1.4, lineCap: .round, lineJoin: .round)
                )
            } else {
                let dot = CGRect(
                    x: center.x - stroke,
                    y: center.y - stroke,
                    width: stroke * 2,
                    height: stroke * 2
                )
                context.fill(Path(ellipseIn: dot), with: .color(tint))
            }
        }
        .accessibilityHidden(true)
    }

    /// Built in screen space rather than rotated, so there is no transform to get
    /// the winding order wrong.
    private func arrowPath(center: CGPoint, length: CGFloat, arrow: CprCorrectionAdvice.Arrow)
        -> Path
    {
        let half = length / 2
        let head = length * 0.28

        let (start, end): (CGPoint, CGPoint)
        switch arrow {
        case .left:
            start = CGPoint(x: center.x + half, y: center.y)
            end = CGPoint(x: center.x - half, y: center.y)
        case .right:
            start = CGPoint(x: center.x - half, y: center.y)
            end = CGPoint(x: center.x + half, y: center.y)
        case .up:
            start = CGPoint(x: center.x, y: center.y + half)
            end = CGPoint(x: center.x, y: center.y - half)
        case .down:
            start = CGPoint(x: center.x, y: center.y - half)
            end = CGPoint(x: center.x, y: center.y + half)
        }

        var path = Path()
        path.move(to: start)
        path.addLine(to: end)

        // Two barbs, swept back from the tip along the shaft.
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length2 = max(0.0001, (dx * dx + dy * dy).squareRoot())
        let ux = dx / length2
        let uy = dy / length2
        // Perpendicular.
        let px = -uy
        let py = ux

        let barbBase = CGPoint(x: end.x - ux * head, y: end.y - uy * head)
        path.move(to: CGPoint(x: barbBase.x + px * head * 0.7, y: barbBase.y + py * head * 0.7))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: barbBase.x - px * head * 0.7, y: barbBase.y - py * head * 0.7))

        return path
    }
}
#endif
