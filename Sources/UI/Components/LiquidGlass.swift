import SwiftUI

// MARK: - Restraint OLED Liquid Glass Modifier

struct LiquidGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var tintColor: Color = Color(white: 0.09).opacity(0.55)
    var borderTopOpacity: Double = 0.24
    var borderBottomOpacity: Double = 0.04
    var interactive: Bool = false

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    interactive
                        ? .regular.tint(tintColor).interactive()
                        : .regular.tint(tintColor),
                    in: shape
                )
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(tintColor)
                    }
                }
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(borderTopOpacity),
                                Color.white.opacity(borderBottomOpacity)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.6
                    )
                )
        }
    }
}

extension View {
    func liquidGlass(
        cornerRadius: CGFloat = 18,
        tint: Color = Color(white: 0.09).opacity(0.55),
        interactive: Bool = false
    ) -> some View {
        modifier(
            LiquidGlassModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                tintColor: tint,
                interactive: interactive
            )
        )
    }

    func liquidGlassCapsule(
        tint: Color = Color(white: 0.09).opacity(0.58),
        interactive: Bool = false
    ) -> some View {
        modifier(
            LiquidGlassModifier(
                shape: Capsule(),
                tintColor: tint,
                interactive: interactive
            )
        )
    }

    func liquidGlassCircle(
        tint: Color = Color(white: 0.09).opacity(0.58),
        interactive: Bool = false
    ) -> some View {
        modifier(
            LiquidGlassModifier(
                shape: Circle(),
                tintColor: tint,
                interactive: interactive
            )
        )
    }
}

// MARK: - Calm Static OLED Top Ambient Background (60 FPS Safe)

struct AmbientTopGlowBackground: View {
    @EnvironmentObject private var theme: ThemeManager
    var topGlowOpacity: Double = 0.22

    var body: some View {
        ZStack(alignment: .topTrailing) {
            theme.backgroundColor

            RadialGradient(
                colors: [
                    theme.accentColor.opacity(topGlowOpacity),
                    theme.accentColor.opacity(topGlowOpacity * 0.35),
                    .clear
                ],
                center: UnitPoint(x: 0.82, y: 0.06),
                startRadius: 8,
                endRadius: 340
            )
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }
}
