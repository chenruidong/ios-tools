import SwiftUI

private enum Palette {
    static let cream = Color(red: 248 / 255, green: 241 / 255, blue: 231 / 255)
    static let paper = Color(red: 255 / 255, green: 253 / 255, blue: 249 / 255)
    static let ink = Color(red: 48 / 255, green: 39 / 255, blue: 37 / 255)
    static let muted = Color(red: 143 / 255, green: 120 / 255, blue: 112 / 255)
    static let red = Color(red: 156 / 255, green: 61 / 255, blue: 53 / 255)
    static let redDark = Color(red: 125 / 255, green: 45 / 255, blue: 40 / 255)
    static let line = Color(red: 234 / 255, green: 222 / 255, blue: 209 / 255)
    static let buttonText = Color(red: 255 / 255, green: 250 / 255, blue: 245 / 255)
    static let cardShadow = Color(red: 96 / 255, green: 56 / 255, blue: 44 / 255).opacity(0.12)
    static let buttonShadow = Color(red: 156 / 255, green: 61 / 255, blue: 53 / 255).opacity(0.23)
}

private struct CreamDottedBackground: View {
    var body: some View {
        ZStack {
            Palette.cream
            Canvas { context, size in
                drawDots(
                    in: &context,
                    size: size,
                    step: 30,
                    offsetX: 6,
                    offsetY: 3.6,
                    radius: 1.15,
                    color: Palette.red.opacity(0.08)
                )
                drawDots(
                    in: &context,
                    size: size,
                    step: 42,
                    offsetX: 35.7,
                    offsetY: 32.76,
                    radius: 1.15,
                    color: Palette.red.opacity(0.06)
                )
            }
        }
        .ignoresSafeArea()
    }

    private func drawDots(
        in context: inout GraphicsContext,
        size: CGSize,
        step: CGFloat,
        offsetX: CGFloat,
        offsetY: CGFloat,
        radius: CGFloat,
        color: Color
    ) {
        var y = offsetY
        while y < size.height + step {
            var x = offsetX
            while x < size.width + step {
                let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: rect), with: .color(color))
                x += step
            }
            y += step
        }
    }
}

private struct TossButtonStyle: ButtonStyle {
    let isDisabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 18, weight: .bold))
            .tracking(2.5)
            .foregroundStyle(Palette.buttonText)
            .padding(.horizontal, 30)
            .padding(.vertical, 14)
            .frame(minWidth: 170, minHeight: 56)
            .background(
                Capsule()
                    .fill(configuration.isPressed && !isDisabled ? Palette.redDark : Palette.red)
            )
            .shadow(color: Palette.buttonShadow, radius: 8, x: 0, y: 8)
            .opacity(isDisabled ? 0.72 : 1.0)
            .offset(y: configuration.isPressed && !isDisabled ? 1 : 0)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

struct ContentView: View {
    @ObservedObject var engine: JiaobeiEngine
    @Environment(\.scenePhase) private var scenePhase

    private func clamp(_ minValue: CGFloat, _ preferred: CGFloat, _ maxValue: CGFloat) -> CGFloat {
        min(max(preferred, minValue), maxValue)
    }

    var body: some View {
        GeometryReader { proxy in
            let vw = max(proxy.size.width, 280)
            let isCompact = vw <= 380
            let cardRadius: CGFloat = isCompact ? 22 : 28
            let padTop = clamp(28, vw * 0.07, 54)
            let padHorizontal = clamp(22, vw * 0.07, 64)
            let padBottom = clamp(34, vw * 0.07, 44)
            let titleSize = clamp(34, vw * 0.10, 48)
            let resultSize = clamp(31, vw * 0.08, 42)
            let sceneTopPadding: CGFloat = isCompact ? 108 : 120
            let mazuHeight: CGFloat = isCompact ? 260 : 290
            let cupFrameWidth = min(vw * 0.36, 142)
            let cupFrameHeight = min(vw * 0.40, 164)
            let cupImageHeight = min(vw * 0.40, 154)
            let cupGap = clamp(4, vw * 0.03, 18)
            let versusBottomPadding: CGFloat = isCompact ? 56 : 68

            ZStack {
                CreamDottedBackground()

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        cardView(
                            cardRadius: cardRadius,
                            padTop: padTop,
                            padHorizontal: padHorizontal,
                            padBottom: padBottom,
                            titleSize: titleSize,
                            resultSize: resultSize,
                            sceneTopPadding: sceneTopPadding,
                            mazuHeight: mazuHeight,
                            cupFrameWidth: cupFrameWidth,
                            cupFrameHeight: cupFrameHeight,
                            cupImageHeight: cupImageHeight,
                            cupGap: cupGap,
                            versusBottomPadding: versusBottomPadding
                        )
                    }
                    .frame(maxWidth: .infinity, minHeight: max(proxy.size.height - 48, 0))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 24)
                }
            }
        }
        .preferredColorScheme(.light)
        .onAppear {
            if scenePhase == .active {
                engine.handleSceneActive()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                engine.handleSceneActive()
            } else {
                engine.handleSceneInactive()
            }
        }
    }

    private func cardView(
        cardRadius: CGFloat,
        padTop: CGFloat,
        padHorizontal: CGFloat,
        padBottom: CGFloat,
        titleSize: CGFloat,
        resultSize: CGFloat,
        sceneTopPadding: CGFloat,
        mazuHeight: CGFloat,
        cupFrameWidth: CGFloat,
        cupFrameHeight: CGFloat,
        cupImageHeight: CGFloat,
        cupGap: CGFloat,
        versusBottomPadding: CGFloat
    ) -> some View {
        VStack(spacing: 0) {
            Text("擲筊")
                .font(.system(size: titleSize, weight: .bold))
                .tracking(titleSize * 0.08)
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            divinationScene(
                sceneTopPadding: sceneTopPadding,
                mazuHeight: mazuHeight,
                cupFrameWidth: cupFrameWidth,
                cupFrameHeight: cupFrameHeight,
                cupImageHeight: cupImageHeight,
                cupGap: cupGap,
                versusBottomPadding: versusBottomPadding
            )
            .padding(.top, 20)
            .padding(.bottom, 14)
            .padding(.horizontal, -12)

            VStack(spacing: 0) {
                Rectangle()
                    .fill(Palette.line)
                    .frame(height: 1)

                Text(engine.resultText)
                    .font(.system(size: resultSize, weight: .heavy))
                    .tracking(resultSize * 0.15)
                    .foregroundStyle(Palette.red)
                    .frame(minHeight: resultSize * 1.25)
                    .padding(.top, 22)
                    .padding(.bottom, 2)

                Text(engine.resultNote)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.muted)
                    .frame(minHeight: 20)
            }
            .accessibilityElement(children: .combine)

            Button {
                engine.manualToss()
            } label: {
                Text("擲筊 ↗")
            }
            .buttonStyle(TossButtonStyle(isDisabled: engine.isTossButtonDisabled))
            .disabled(engine.isTossButtonDisabled)
            .padding(.top, 25)
            .accessibilityLabel("擲筊")
        }
        .frame(maxWidth: 520)
        .padding(.top, padTop)
        .padding(.horizontal, padHorizontal)
        .padding(.bottom, padBottom)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(Palette.paper)
                .overlay(
                    RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                        .strokeBorder(Palette.line.opacity(0.95), lineWidth: 1)
                )
                .shadow(color: Palette.cardShadow, radius: 26, x: 0, y: 14)
        )
    }

    private func divinationScene(
        sceneTopPadding: CGFloat,
        mazuHeight: CGFloat,
        cupFrameWidth: CGFloat,
        cupFrameHeight: CGFloat,
        cupImageHeight: CGFloat,
        cupGap: CGFloat,
        versusBottomPadding: CGFloat
    ) -> some View {
        ZStack(alignment: .top) {
            Image("mazu-background")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 280)
                .frame(height: mazuHeight, alignment: .top)
                .opacity(0.70)
                .accessibilityHidden(true)

            HStack(alignment: .bottom, spacing: cupGap) {
                cupView(
                    assetName: engine.currentPair.leftAssetName,
                    accessibilityLabel: engine.leftAccessibilityLabel,
                    reverseSpin: false,
                    frameWidth: cupFrameWidth,
                    frameHeight: cupFrameHeight,
                    imageHeight: cupImageHeight
                )

                Text("＋")
                    .font(.system(size: 20))
                    .foregroundStyle(Palette.line)
                    .padding(.bottom, versusBottomPadding)
                    .accessibilityHidden(true)

                cupView(
                    assetName: engine.currentPair.rightAssetName,
                    accessibilityLabel: engine.rightAccessibilityLabel,
                    reverseSpin: true,
                    frameWidth: cupFrameWidth,
                    frameHeight: cupFrameHeight,
                    imageHeight: cupImageHeight
                )
            }
            .padding(.top, sceneTopPadding)
            .blendMode(.multiply)
        }
        .background(Palette.paper)
        .compositingGroup()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("筊杯結果")
    }

    private func cupView(
        assetName: String,
        accessibilityLabel: String,
        reverseSpin: Bool,
        frameWidth: CGFloat,
        frameHeight: CGFloat,
        imageHeight: CGFloat
    ) -> some View {
        ZStack {
            if engine.isFlipping {
                SpinningBlockView(reverse: reverseSpin)
                    .frame(width: frameWidth, height: frameHeight)
            } else {
                Image(assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: frameWidth, maxHeight: imageHeight)
            }
        }
        .frame(width: frameWidth, height: frameHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }
}
