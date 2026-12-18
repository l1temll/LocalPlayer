import SwiftUI

// MARK: - Lplay Design System (Obsidian #05050A + Soft Upper Violet-Indigo Glow + Restrained Liquid Glass)

enum LplayPalette {
    static let background = Color(red: 5.0 / 255.0, green: 5.0 / 255.0, blue: 10.0 / 255.0)         // #05050A
    static let obsidianTop = background
    static let obsidianBottom = Color(red: 3.0 / 255.0, green: 3.0 / 255.0, blue: 7.0 / 255.0)      // #030307
    static let primaryPurple = Color(red: 139.0 / 255.0, green: 92.0 / 255.0, blue: 246.0 / 255.0) // #8B5CF6
    static let deepPurple = Color(red: 91.0 / 255.0, green: 33.0 / 255.0, blue: 182.0 / 255.0)      // #5B21B6
    static let indigo = Color(red: 49.0 / 255.0, green: 46.0 / 255.0, blue: 129.0 / 255.0)          // #312E81

    static let ambientVioletBright = primaryPurple
    static let ambientVioletCore = deepPurple
    static let ambientVioletMid = indigo
    static let accentGlowPurple = primaryPurple

    static let primaryText = Color(red: 245.0 / 255.0, green: 244.0 / 255.0, blue: 250.0 / 255.0)  // #F5F4FA
    static let secondaryText = Color(red: 150.0 / 255.0, green: 147.0 / 255.0, blue: 165.0 / 255.0)// #9693A5
    static let separator = Color.white.opacity(0.085)

    static let calmSurface = Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 22.0 / 255.0).opacity(0.68)
    static let calmBorder = Color.white.opacity(0.08)

    static let glassFill = Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 22.0 / 255.0).opacity(0.58)
    static let glassRimTop = Color.white.opacity(0.18)
    static let glassRimBottom = Color.white.opacity(0.04)
    static let iconGlassFill = Color(red: 26.0 / 255.0, green: 26.0 / 255.0, blue: 31.0 / 255.0).opacity(0.65)
}

// MARK: - AppAmbientBackdrop (Single-Pass GPU Radial Lighting + Lightweight Breathing Pulse During Playback)

struct AppAmbientBackdrop: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager
    var intensity: Double = 1.0
    var isActive: Bool = true

    init(intensity: Double = 1.0, isActive: Bool = true) {
        self.intensity = intensity
        self.isActive = isActive
    }

    init(topGlowOpacity: Double, isActive: Bool = true) {
        self.intensity = min(max(topGlowOpacity / 0.18, 0.70), 1.15)
        self.isActive = isActive
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [theme.backgroundColor, theme.isLightBackground ? theme.backgroundColor : LplayPalette.obsidianBottom],
                startPoint: .top,
                endPoint: .bottom
            )

            AmbientTopRightPulseLayer(
                accentColor: theme.accentColor,
                accentDeepColor: theme.accentDeepColor,
                accentMidColor: theme.accentMidColor,
                intensity: intensity,
                isActive: isActive && !container.isShowingNowPlaying && scenePhase == .active
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

private struct AmbientTopRightPulseLayer: View {
    @ObservedObject private var player = AudioPlayerManager.shared

    let accentColor: Color
    let accentDeepColor: Color
    let accentMidColor: Color
    let intensity: Double
    let isActive: Bool

    @State private var isExpanded = false

    private var shouldPulse: Bool {
        player.isPlaying && isActive
    }

    var body: some View {
        ZStack {
            // Focused upper-right accent glow behind header buttons and hero wave
            RadialGradient(
                stops: [
                    .init(color: accentColor.opacity(0.45 * intensity), location: 0.0),
                    .init(color: accentDeepColor.opacity(0.30 * intensity), location: 0.28),
                    .init(color: accentMidColor.opacity(0.14 * intensity), location: 0.54),
                    .init(color: accentMidColor.opacity(0.03 * intensity), location: 0.78),
                    .init(color: .clear, location: 1.0)
                ],
                center: UnitPoint(x: 0.88, y: 0.14),
                startRadius: 0,
                endRadius: 270
            )

            // Soft diagonal accent sweep extending down behind hero (left remains deep black)
            RadialGradient(
                stops: [
                    .init(color: accentDeepColor.opacity(0.22 * intensity), location: 0.0),
                    .init(color: accentMidColor.opacity(0.09 * intensity), location: 0.45),
                    .init(color: .clear, location: 1.0)
                ],
                center: UnitPoint(x: 0.80, y: 0.36),
                startRadius: 0,
                endRadius: 210
            )
        }
        .scaleEffect(isExpanded ? 1.15 : 0.96, anchor: UnitPoint(x: 0.88, y: 0.14))
        .opacity(shouldPulse ? (isExpanded ? 1.0 : 0.68) : 0.94)
        .onAppear {
            syncPulseAnimation(shouldPulse)
        }
        .onChange(of: shouldPulse) { _, active in
            syncPulseAnimation(active)
        }
    }

    private func syncPulseAnimation(_ active: Bool) {
        if active {
            isExpanded = false
            withAnimation(.easeInOut(duration: 1.75).repeatForever(autoreverses: true)) {
                isExpanded = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.45)) {
                isExpanded = false
            }
        }
    }
}

typealias AmbientTopGlowBackground = AppAmbientBackdrop

// MARK: - LplayGlassSurface (Restrained Liquid Glass for Navigation, Mini-Player & Compact Floating Controls)

struct LplayGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var tintColor: Color? = LplayPalette.glassFill
    var useNativeIOS26Glass: Bool = false
    var interactive: Bool = false
    var rimTopOpacity: Double = 0.14
    var rimBottomOpacity: Double = 0.03
    var glowColor: Color? = nil
    var glowRadius: CGFloat = 10

    @ViewBuilder
    func body(content: Content) -> some View {
        if let glowColor {
            baseSurface(content: content)
                .shadow(color: glowColor, radius: glowRadius, y: 2)
        } else {
            baseSurface(content: content)
        }
    }

    @ViewBuilder
    private func baseSurface(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if useNativeIOS26Glass {
                if let tintColor {
                    content.glassEffect(
                        interactive ? .regular.tint(tintColor).interactive() : .regular.tint(tintColor),
                        in: shape
                    )
                } else {
                    content.glassEffect(
                        interactive ? .regular.interactive() : .regular,
                        in: shape
                    )
                }
            } else {
                fallbackGlass(content: content)
            }
        } else {
            fallbackGlass(content: content)
        }
    }

    private func fallbackGlass(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(tintColor ?? LplayPalette.glassFill)
                }
            }
            .clipShape(shape)
            .overlay(rimOverlay)
    }

    private var rimOverlay: some View {
        shape.strokeBorder(
            LinearGradient(
                stops: [
                    .init(color: Color.white.opacity(rimTopOpacity), location: 0.0),
                    .init(color: Color.white.opacity(rimTopOpacity * 0.35), location: 0.45),
                    .init(color: Color.white.opacity(rimBottomOpacity), location: 1.0)
                ],
                startPoint: UnitPoint(x: 0.65, y: 0.0),
                endPoint: UnitPoint(x: 0.35, y: 1.0)
            ),
            lineWidth: 0.5
        )
        .allowsHitTesting(false)
    }
}

// MARK: - Design System View Extensions

extension View {
    func appAmbientBackdrop(intensity: Double = 1.0, isActive: Bool = true) -> some View {
        background {
            AppAmbientBackdrop(intensity: intensity, isActive: isActive)
        }
    }

    /// Calm, high-legibility dark surface without heavy material blur or glowing rims (for grouped content & tiles).
    func lplayCalmSurface(
        cornerRadius: CGFloat = 16,
        fill: Color = LplayPalette.calmSurface,
        borderOpacity: Double = 0.08
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(fill, in: shape)
            .overlay(
                shape.strokeBorder(Color.white.opacity(borderOpacity), lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
    }

    func lplayGlassSurface(
        cornerRadius: CGFloat = 18,
        tint: Color = LplayPalette.glassFill,
        useNativeIOS26Glass: Bool = false,
        interactive: Bool = false,
        glowColor: Color? = nil,
        glowRadius: CGFloat = 10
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
        tint: Color? = LplayPalette.iconGlassFill,
        useNativeIOS26Glass: Bool = true,
        interactive: Bool = false,
        glowColor: Color? = nil,
        glowRadius: CGFloat = 10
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
        tint: Color? = LplayPalette.iconGlassFill,
        useNativeIOS26Glass: Bool = true,
        interactive: Bool = false,
        glowColor: Color? = nil,
        glowRadius: CGFloat = 8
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

    /// Compact dark tinted icon tile without heavy shadow
    func lplayIconGlassTile(
        cornerRadius: CGFloat = 9,
        size: CGFloat = 34,
        glowTint: Color? = nil
    ) -> some View {
        modifier(LplayIconGlassTileModifier(cornerRadius: cornerRadius, size: size, glowTint: glowTint))
    }

    func lplayToggleGlow(isOn: Bool, color: Color = LplayPalette.primaryPurple) -> some View {
        self
    }

    // MARK: Compatibility Wrappers for Existing Secondary Screens

    func liquidGlass(
        cornerRadius: CGFloat = 16,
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

private struct LplayIconGlassTileModifier: ViewModifier {
    @EnvironmentObject private var theme: ThemeManager
    let cornerRadius: CGFloat
    let size: CGFloat
    let glowTint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fillTint = (glowTint ?? theme.accentColor).opacity(0.14)
        content
            .frame(width: size, height: size)
            .background(fillTint, in: shape)
            .overlay(
                shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
    }
}
