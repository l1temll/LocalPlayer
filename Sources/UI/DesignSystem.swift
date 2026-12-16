import SwiftUI

// MARK: - Lplay Design System (Deep Obsidian #06060B + Top-Right Violet-Indigo Glow + Luminous Glass)

enum LplayPalette {
    static let obsidianTop = Color(red: 6.0 / 255.0, green: 6.0 / 255.0, blue: 11.0 / 255.0)       // #06060B
    static let obsidianBottom = Color(red: 2.0 / 255.0, green: 2.0 / 255.0, blue: 5.0 / 255.0)    // #020205
    static let ambientVioletBright = Color(red: 124.0 / 255.0, green: 58.0 / 255.0, blue: 237.0 / 255.0) // #7C3AED
    static let ambientVioletCore = Color(red: 91.0 / 255.0, green: 33.0 / 255.0, blue: 182.0 / 255.0)    // #5B21B6
    static let ambientVioletMid = Color(red: 49.0 / 255.0, green: 46.0 / 255.0, blue: 129.0 / 255.0)     // #312E81
    static let accentGlowPurple = Color(red: 139.0 / 255.0, green: 92.0 / 255.0, blue: 246.0 / 255.0)   // #8B5CF6
    static let glassFill = Color(red: 18.0 / 255.0, green: 16.0 / 255.0, blue: 30.0 / 255.0).opacity(0.60)
    static let glassRimTop = Color(red: 236.0 / 255.0, green: 226.0 / 255.0, blue: 255.0 / 255.0).opacity(0.32)
    static let glassRimBottom = Color.white.opacity(0.04)
    static let iconGlassFill = Color(red: 28.0 / 255.0, green: 24.0 / 255.0, blue: 46.0 / 255.0).opacity(0.65)
}

// MARK: - AppAmbientBackdrop (Rich Multi-Layer Diffused Violet-Indigo Top-Right Glow)

struct AppAmbientBackdrop: View {
    var intensity: Double = 1.0

    init(intensity: Double = 1.0) {
        self.intensity = intensity
    }

    init(topGlowOpacity: Double) {
        // Maps legacy opacity hints cleanly without dimming secondary screens
        self.intensity = min(max(topGlowOpacity / 0.18, 0.85), 1.20)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack {
                LinearGradient(
                    colors: [LplayPalette.obsidianTop, LplayPalette.obsidianBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Wide diffused indigo-violet atmosphere radiating from top-right
                RadialGradient(
                    stops: [
                        .init(color: LplayPalette.ambientVioletBright.opacity(0.56 * intensity), location: 0.0),
                        .init(color: LplayPalette.ambientVioletCore.opacity(0.38 * intensity), location: 0.34),
                        .init(color: LplayPalette.ambientVioletMid.opacity(0.22 * intensity), location: 0.64),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: .center,
                    startRadius: 10,
                    endRadius: max(w * 0.92, 340)
                )
                .frame(width: max(w * 1.55, 520), height: max(w * 1.35, 480))
                .position(x: w * 0.88, y: h * 0.08)
                .blur(radius: 44)

                // Crisp upper-right violet highlight bloom that illuminates glass rims & header
                RadialGradient(
                    stops: [
                        .init(color: LplayPalette.ambientVioletBright.opacity(0.46 * intensity), location: 0.0),
                        .init(color: LplayPalette.ambientVioletCore.opacity(0.24 * intensity), location: 0.42),
                        .init(color: .clear, location: 0.92)
                    ],
                    center: UnitPoint(x: 0.90, y: 0.04),
                    startRadius: 4,
                    endRadius: max(w * 0.88, 330)
                )

                // Subtle diagonal mid-screen indigo haze so the lower canvas retains depth
                RadialGradient(
                    stops: [
                        .init(color: LplayPalette.ambientVioletMid.opacity(0.20 * intensity), location: 0.0),
                        .init(color: LplayPalette.ambientVioletCore.opacity(0.10 * intensity), location: 0.46),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: .center,
                    startRadius: 12,
                    endRadius: max(w * 0.78, 280)
                )
                .frame(width: max(w * 1.2, 420), height: max(w * 1.1, 380))
                .position(x: w * 0.78, y: h * 0.56)
                .blur(radius: 54)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

typealias AmbientTopGlowBackground = AppAmbientBackdrop

// MARK: - LplayGlassSurface (Translucent Dark Liquid Glass + 0.9pt Luminous Rim + Optional Glow)

struct LplayGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var tintColor: Color = LplayPalette.glassFill
    var useNativeIOS26Glass: Bool = false
    var interactive: Bool = false
    var rimTopOpacity: Double = 0.32
    var rimBottomOpacity: Double = 0.04
    var glowColor: Color? = nil
    var glowRadius: CGFloat = 12

    @ViewBuilder
    func body(content: Content) -> some View {
        let base: AnyView = {
            if #available(iOS 26.0, *), useNativeIOS26Glass {
                return AnyView(
                    content
                        .glassEffect(
                            interactive
                                ? .regular.tint(tintColor).interactive()
                                : .regular.tint(tintColor),
                            in: shape
                        )
                        .overlay(rimOverlay)
                )
            } else {
                return AnyView(
                    content
                        .background {
                            ZStack {
                                shape.fill(.ultraThinMaterial)
                                shape.fill(tintColor)
                                shape.fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.06),
                                            Color.clear,
                                            Color.black.opacity(0.14)
                                        ],
                                        startPoint: .topTrailing,
                                        endPoint: .bottomLeading
                                    )
                                )
                            }
                        }
                        .clipShape(shape)
                        .overlay(rimOverlay)
                )
            }
        }()

        if let glowColor {
            base.shadow(color: glowColor, radius: glowRadius, y: 3)
        } else {
            base
        }
    }

    private var rimOverlay: some View {
        shape.strokeBorder(
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.93, green: 0.89, blue: 1.0).opacity(rimTopOpacity), location: 0.0),
                    .init(color: Color.white.opacity(rimTopOpacity * 0.44), location: 0.35),
                    .init(color: Color.white.opacity(rimBottomOpacity), location: 1.0)
                ],
                startPoint: UnitPoint(x: 0.65, y: 0.0),
                endPoint: UnitPoint(x: 0.35, y: 1.0)
            ),
            lineWidth: 0.9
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
        interactive: Bool = false,
        glowColor: Color? = nil,
        glowRadius: CGFloat = 12
    ) -> some View {
        modifier(
            LplayGlassSurface(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                tintColor: tint,
                useNativeIOS26Glass: useNativeIOS26Glass,
                interactive: interactive,
                glowColor: glowColor,
                glowRadius: glowRadius
            )
        )
    }

    func lplayGlassCapsule(
        tint: Color = LplayPalette.glassFill,
        useNativeIOS26Glass: Bool = true,
        interactive: Bool = false,
        glowColor: Color? = nil,
        glowRadius: CGFloat = 12
    ) -> some View {
        modifier(
            LplayGlassSurface(
                shape: Capsule(),
                tintColor: tint,
                useNativeIOS26Glass: useNativeIOS26Glass,
                interactive: interactive,
                glowColor: glowColor,
                glowRadius: glowRadius
            )
        )
    }

    func lplayGlassCircle(
        tint: Color = LplayPalette.glassFill,
        useNativeIOS26Glass: Bool = true,
        interactive: Bool = false,
        glowColor: Color? = LplayPalette.ambientVioletBright.opacity(0.24),
        glowRadius: CGFloat = 10
    ) -> some View {
        modifier(
            LplayGlassSurface(
                shape: Circle(),
                tintColor: tint,
                useNativeIOS26Glass: useNativeIOS26Glass,
                interactive: interactive,
                glowColor: glowColor,
                glowRadius: glowRadius
            )
        )
    }

    /// Dark translucent glass icon container with luminous rim & optional soft corner glow
    func lplayIconGlassTile(
        cornerRadius: CGFloat = 10,
        size: CGFloat = 36,
        glowTint: Color? = nil
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return frame(width: size, height: size)
            .background {
                ZStack {
                    shape.fill(LplayPalette.iconGlassFill)
                    if let glowTint {
                        shape.fill(
                            RadialGradient(
                                colors: [glowTint.opacity(0.36), glowTint.opacity(0.08), .clear],
                                center: .center,
                                startRadius: 1,
                                endRadius: size * 0.72
                            )
                        )
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            (glowTint ?? Color.white).opacity(0.38),
                            Color.white.opacity(0.18),
                            Color.white.opacity(0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(color: (glowTint ?? LplayPalette.ambientVioletBright).opacity(0.28), radius: 7, y: 2)
    }

    /// Adds a subtle glowing violet halo behind an active trailing UISwitch
    func lplayToggleGlow(isOn: Bool, color: Color = LplayPalette.accentGlowPurple) -> some View {
        background(alignment: .trailing) {
            if isOn {
                Capsule()
                    .fill(color.opacity(0.42))
                    .frame(width: 52, height: 30)
                    .blur(radius: 10)
                    .padding(.trailing, 2)
                    .allowsHitTesting(false)
            }
        }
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
