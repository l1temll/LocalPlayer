import SwiftUI

// MARK: - Lplay Design System (Obsidian Depth + Top-Right Ambient Violet + Crisp 0.75pt Glass)

enum LplayPalette {
    static let obsidianTop = Color(red: 6.0 / 255.0, green: 6.0 / 255.0, blue: 10.0 / 255.0) // #06060A
    static let obsidianBottom = Color.black                                                   // #000000
    static let ambientVioletCore = Color(red: 90.0 / 255.0, green: 45.0 / 255.0, blue: 255.0 / 255.0) // #5A2DFF
    static let ambientVioletMid = Color(red: 46.0 / 255.0, green: 20.0 / 255.0, blue: 107.0 / 255.0)  // #2E146B
    static let glassFill = Color(red: 0.11, green: 0.11, blue: 0.15).opacity(0.62)
    static let glassRimTop = Color.white.opacity(0.24)
    static let glassRimBottom = Color.white.opacity(0.05)
    static let iconGlassFill = Color.white.opacity(0.08)
}

// MARK: - AppAmbientBackdrop (Strictly RadialGradient in .background, Zero Blur, Zero Layout Impact)

struct AppAmbientBackdrop: View {
    var intensity: Double = 1.0

    init(intensity: Double = 1.0) {
        self.intensity = intensity
    }

    init(topGlowOpacity: Double) {
        // Maps legacy 0.16..0.30 opacity hint to natural intensity multiplier
        self.intensity = min(max(topGlowOpacity / 0.30, 0.45), 1.15)
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [LplayPalette.obsidianTop, LplayPalette.obsidianBottom],
                startPoint: .top,
                endPoint: .bottom
            )

            RadialGradient(
                stops: [
                    .init(color: LplayPalette.ambientVioletCore.opacity(0.42 * intensity), location: 0.0),
                    .init(color: LplayPalette.ambientVioletMid.opacity(0.24 * intensity), location: 0.38),
                    .init(color: .clear, location: 0.88)
                ],
                center: UnitPoint(x: 0.88, y: 0.06),
                startRadius: 8,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

typealias AmbientTopGlowBackground = AppAmbientBackdrop

// MARK: - LplayGlassSurface (Dark Translucent Glass + 0.75pt Top-Leading Rim)

struct LplayGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var tintColor: Color = LplayPalette.glassFill
    var useNativeIOS26Glass: Bool = false
    var interactive: Bool = false
    var rimTopOpacity: Double = 0.24
    var rimBottomOpacity: Double = 0.05

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), useNativeIOS26Glass {
            content
                .glassEffect(
                    interactive
                        ? .regular.tint(tintColor).interactive()
                        : .regular.tint(tintColor),
                    in: shape
                )
                .overlay(rimOverlay)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(tintColor)
                    }
                }
                .clipShape(shape)
                .overlay(rimOverlay)
        }
    }

    private var rimOverlay: some View {
        shape.strokeBorder(
            LinearGradient(
                colors: [
                    Color.white.opacity(rimTopOpacity),
                    Color.white.opacity(rimBottomOpacity)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            lineWidth: 0.75
        )
        .allowsHitTesting(false)
    }
}

// MARK: - Design System View Extensions

extension View {
    func appAmbientBackdrop(intensity: Double = 1.0) -> some View {
        background {
            AppAmbientBackdrop(intensity: intensity)
        }
    }

    func lplayGlassSurface(
        cornerRadius: CGFloat = 18,
        tint: Color = LplayPalette.glassFill,
        useNativeIOS26Glass: Bool = false,
        interactive: Bool = false
    ) -> some View {
        modifier(
            LplayGlassSurface(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                tintColor: tint,
                useNativeIOS26Glass: useNativeIOS26Glass,
                interactive: interactive
            )
        )
    }

    func lplayGlassCapsule(
        tint: Color = LplayPalette.glassFill,
        useNativeIOS26Glass: Bool = true,
        interactive: Bool = false
    ) -> some View {
        modifier(
            LplayGlassSurface(
                shape: Capsule(),
                tintColor: tint,
                useNativeIOS26Glass: useNativeIOS26Glass,
                interactive: interactive
            )
        )
    }

    func lplayGlassCircle(
        tint: Color = LplayPalette.glassFill,
        useNativeIOS26Glass: Bool = true,
        interactive: Bool = false
    ) -> some View {
        modifier(
            LplayGlassSurface(
                shape: Circle(),
                tintColor: tint,
                useNativeIOS26Glass: useNativeIOS26Glass,
                interactive: interactive
            )
        )
    }

    /// Dark translucent glass icon container (no flat solid purple fill)
    func lplayIconGlassTile(cornerRadius: CGFloat = 10, size: CGFloat = 36) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return frame(width: size, height: size)
            .background(LplayPalette.iconGlassFill, in: shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.20), Color.white.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            )
    }

    // MARK: Compatibility Wrappers for Existing Secondary Screens

    func liquidGlass(
        cornerRadius: CGFloat = 18,
        tint: Color = LplayPalette.glassFill,
        interactive: Bool = false
    ) -> some View {
        lplayGlassSurface(
            cornerRadius: cornerRadius,
            tint: tint,
            useNativeIOS26Glass: false,
            interactive: interactive
        )
    }

    func liquidGlassCapsule(
        tint: Color = LplayPalette.glassFill,
        interactive: Bool = false
    ) -> some View {
        lplayGlassCapsule(
            tint: tint,
            useNativeIOS26Glass: true,
            interactive: interactive
        )
    }

    func liquidGlassCircle(
        tint: Color = LplayPalette.glassFill,
        interactive: Bool = false
    ) -> some View {
        lplayGlassCircle(
            tint: tint,
            useNativeIOS26Glass: true,
            interactive: interactive
        )
    }
}
