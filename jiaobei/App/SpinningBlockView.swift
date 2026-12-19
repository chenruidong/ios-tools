import SwiftUI

/// Native vector recreation of `block-spinning.svg` (viewBox 0 0 160 160),
/// rotating smoothly when motion is enabled and staying stationary under Reduce Motion.
struct SpinningBlockView: View {
    let reverse: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let arrowColor = Color(red: 167 / 255, green: 109 / 255, blue: 56 / 255)
    private static let blockDark = Color(red: 156 / 255, green: 37 / 255, blue: 48 / 255)
    private static let blockLight = Color(red: 198 / 255, green: 68 / 255, blue: 75 / 255)

    var body: some View {
        if reduceMotion {
            glyph
        } else {
            TimelineView(.animation) { context in
                let elapsed = context.date.timeIntervalSinceReferenceDate
                let turns = (elapsed / 0.8).truncatingRemainder(dividingBy: 1.0)
                let degrees = turns * 360.0 * (reverse ? -1.0 : 1.0)
                glyph
                    .rotationEffect(.degrees(degrees))
            }
        }
    }

    private var glyph: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let scale = side / 160.0
            let dx = (size.width - side) / 2.0
            let dy = (size.height - side) / 2.0

            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: dx + x * scale, y: dy + y * scale)
            }

            let center = pt(80, 80)
            let radius = 59.0 * scale
            let strokeStyle = StrokeStyle(lineWidth: 5.0 * scale, lineCap: .round)

            var topArc = Path()
            topArc.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(-147.38),
                endAngle: .degrees(-33.42),
                clockwise: false
            )
            context.stroke(topArc, with: .color(Self.arrowColor), style: strokeStyle)

            var bottomArc = Path()
            bottomArc.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(32.62),
                endAngle: .degrees(146.58),
                clockwise: false
            )
            context.stroke(bottomArc, with: .color(Self.arrowColor), style: strokeStyle)

            var topArrow = Path()
            topArrow.move(to: pt(136, 32))
            topArrow.addLine(to: pt(138, 57))
            topArrow.addLine(to: pt(113, 53))
            topArrow.closeSubpath()
            context.fill(topArrow, with: .color(Self.arrowColor))

            var bottomArrow = Path()
            bottomArrow.move(to: pt(24, 128))
            bottomArrow.addLine(to: pt(22, 103))
            bottomArrow.addLine(to: pt(47, 107))
            bottomArrow.closeSubpath()
            context.fill(bottomArrow, with: .color(Self.arrowColor))

            var darkBlock = Path()
            darkBlock.move(to: pt(61, 30))
            darkBlock.addCurve(to: pt(67, 131), control1: pt(124, 42), control2: pt(133, 107))
            darkBlock.addCurve(to: pt(61, 30), control1: pt(84, 98), control2: pt(82, 60))
            darkBlock.closeSubpath()
            context.fill(darkBlock, with: .color(Self.blockDark))

            var lightBlock = Path()
            lightBlock.move(to: pt(61, 30))
            lightBlock.addCurve(to: pt(67, 131), control1: pt(86, 57), control2: pt(88, 102))
            lightBlock.addCurve(to: pt(61, 30), control1: pt(98, 96), control2: pt(96, 57))
            lightBlock.closeSubpath()
            context.fill(lightBlock, with: .color(Self.blockLight))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
