import SwiftUI
import UIKit
import Combine

// MARK: - Customization Enums

enum ThemePreset: String, CaseIterable, Identifiable, Codable {
    case appleMusic = "Apple Music"
    case appleMidnight = "Apple Music Графит"
    case liquidGlass = "Liquid Glass Фиолет"
    case emeraldDark = "Тёмный Изумруд"
    case pureOLED = "Ультра Чёрный"

    var id: String { rawValue }

    var description: String {
        switch self {
        case .appleMusic: return "Фирменный красный акцент, динамический фон обложки, кнопки Apple Music"
        case .appleMidnight: return "Мягкий графитовый фон, размытые обложки и объёмные карточки"
        case .liquidGlass: return "Полупрозрачное стекло, фиолетовый акцент и плавающий док"
        case .emeraldDark: return "Компактные списки, изумрудный акцент и приклеенный мини-плеер"
        case .pureOLED: return "Абсолютный чёрный OLED для экономии батареи iPhone 13"
        }
    }
}

enum AppTabID: String, CaseIterable, Identifiable, Codable {
    case listen = "Слушать"
    case library = "Медиатека"
    case search = "Поиск"
    case downloads = "Загрузки"
    case settings = "Настройки"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .listen: return "play.circle.fill"
        case .library: return "music.note.list"
        case .search: return "magnifyingglass"
        case .downloads: return "arrow.down.circle.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

enum HomeSectionID: String, CaseIterable, Identifiable, Codable {
    case statusPill = "Статус сети и офлайна"
    case topPicks = "Моя волна (Hero)"
    case recentlyPlayed = "Недавно прослушано"
    case favoriteArtists = "Любимые артисты"
    case smartPlaylists = "Умные плейлисты"
    case quickImport = "Кнопки импорта"
    case playlists = "Ваши плейлисты"
    case waveModes = "Станции по настроению"

    var id: String { rawValue }
}

enum LibraryCategoryID: String, CaseIterable, Identifiable, Codable {
    case playlists = "Плейлисты"
    case artists = "Артисты"
    case albums = "Альбомы"
    case songs = "Песни"
    case downloaded = "Загруженная музыка"
    case liked = "Избранное"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .playlists: return "music.note.list"
        case .artists: return "music.mic"
        case .albums: return "square.stack"
        case .songs: return "music.note"
        case .downloaded: return "arrow.down.circle"
        case .liked: return "star"
        }
    }
}

enum CardSurfaceStyle: String, CaseIterable, Identifiable, Codable {
    case appleElevated = "Apple Music Карточки"
    case ultraThinGlass = "Матовое стекло"
    case bordered = "Прозрачные с рамкой"
    case flat = "Плоский минимализм"

    var id: String { rawValue }
}

enum RowDensity: String, CaseIterable, Identifiable, Codable {
    case compact = "Компактный"
    case appleStandard = "Стандарт Apple Music"
    case spacious = "Крупный"

    var id: String { rawValue }

    var artworkSize: CGFloat {
        switch self {
        case .compact: return 40
        case .appleStandard: return 50
        case .spacious: return 62
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .compact: return 2
        case .appleStandard: return 5
        case .spacious: return 8
        }
    }
}

enum MiniPlayerStyle: String, CaseIterable, Identifiable, Codable {
    case appleFloating = "Плавающий (Apple Music)"
    case dockedFullWidth = "Во всю ширину над TabBar"
    case compactPill = "Компактная капсула"

    var id: String { rawValue }
}

enum TabBarStyle: String, CaseIterable, Identifiable, Codable {
    case standard = "Стандартный iOS"
    case floatingPill = "Плавающая капсула"

    var id: String { rawValue }
}

enum NowPlayingBackdropStyle: String, CaseIterable, Identifiable, Codable {
    case dynamicCoverMesh = "Цвета обложки (Apple Music)"
    case blurredArtwork = "Размытая обложка"
    case pulsingEqualizer = "Пульсирующий ореол"
    case accentGlow = "Свечение акцента"
    case pureOLED = "Чистый чёрный OLED"

    var id: String { rawValue }
}

enum NowPlayingGlowMode: String, CaseIterable, Identifiable, Codable {
    case artworkColors = "Цвета обложки"
    case themeAccent = "Акцентный цвет темы"

    var id: String { rawValue }
}

enum ArtworkPresentation: String, CaseIterable, Identifiable, Codable {
    case appleSquare = "Квадрат Apple Music"
    case vinylDisc = "Виниловая пластинка"
    case neonFrame = "Светящаяся рамка"

    var id: String { rawValue }
}

enum AppFontDesign: String, CaseIterable, Identifiable, Codable {
    case sfPro = "SF Pro (Apple Music)"
    case rounded = "SF Rounded (Мягкий)"
    case monospaced = "SF Mono (Техно)"

    var id: String { rawValue }

    var swiftUIDesign: Font.Design {
        switch self {
        case .sfPro: return .default
        case .rounded: return .rounded
        case .monospaced: return .monospaced
        }
    }
}

// MARK: - Serializable Theme Configuration

struct ThemeConfig: Codable, Equatable {
    var accentHex: String = "#FA243C"
    var backgroundHex: String = "#000000"
    var elevatedHex: String = "#1C1C1E"

    var cardStyle: CardSurfaceStyle = .appleElevated
    var surfaceOpacity: Double = 0.08
    var borderOpacity: Double = 0.10
    var cardCornerRadius: Double = 16

    var fontDesign: AppFontDesign = .sfPro
    var hapticsEnabled: Bool = true
    var springResponse: Double = 0.36

    var tabOrder: [AppTabID] = AppTabID.allCases
    var enabledTabs: [AppTabID] = AppTabID.allCases
    var tabBarStyle: TabBarStyle = .standard
    var tabSwipeEnabled: Bool = true

    var homeSectionsOrder: [HomeSectionID] = HomeSectionID.allCases
    var enabledHomeSections: [HomeSectionID] = HomeSectionID.allCases
    var carouselCardSize: Double = 152

    var enabledLibraryCategories: [LibraryCategoryID] = LibraryCategoryID.allCases
    var showRecentlyAddedGrid: Bool = true

    var rowDensity: RowDensity = .appleStandard
    var trackArtworkRadius: Double = 8
    var showRowArtwork: Bool = true
    var showRowSourceBadge: Bool = true
    var showRowOfflineBadge: Bool = true
    var showRowDuration: Bool = true
    var showRowMenuButton: Bool = true

    var miniPlayerStyle: MiniPlayerStyle = .appleFloating
    var miniPlayerShowProgress: Bool = true
    var miniPlayerShowNextButton: Bool = true

    var nowPlayingBackground: NowPlayingBackdropStyle = .dynamicCoverMesh
    var nowPlayingGlowMode: NowPlayingGlowMode = .artworkColors
    var artworkPresentation: ArtworkPresentation = .appleSquare
    var nowPlayingArtworkRadius: Double = 14
    var showVolumeSlider: Bool = true
    var showFeedbackButtons: Bool = true
    var showAirPlayButton: Bool = true
    var showQualityBadge: Bool = true
    var animateArtworkScaleOnPause: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ThemeConfig()
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? d.accentHex
        backgroundHex = try c.decodeIfPresent(String.self, forKey: .backgroundHex) ?? d.backgroundHex
        elevatedHex = try c.decodeIfPresent(String.self, forKey: .elevatedHex) ?? d.elevatedHex
        cardStyle = try c.decodeIfPresent(CardSurfaceStyle.self, forKey: .cardStyle) ?? d.cardStyle
        surfaceOpacity = try c.decodeIfPresent(Double.self, forKey: .surfaceOpacity) ?? d.surfaceOpacity
        borderOpacity = try c.decodeIfPresent(Double.self, forKey: .borderOpacity) ?? d.borderOpacity
        cardCornerRadius = try c.decodeIfPresent(Double.self, forKey: .cardCornerRadius) ?? d.cardCornerRadius
        fontDesign = try c.decodeIfPresent(AppFontDesign.self, forKey: .fontDesign) ?? d.fontDesign
        hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? d.hapticsEnabled
        springResponse = try c.decodeIfPresent(Double.self, forKey: .springResponse) ?? d.springResponse
        tabOrder = try c.decodeIfPresent([AppTabID].self, forKey: .tabOrder) ?? d.tabOrder
        enabledTabs = try c.decodeIfPresent([AppTabID].self, forKey: .enabledTabs) ?? d.enabledTabs
        tabBarStyle = try c.decodeIfPresent(TabBarStyle.self, forKey: .tabBarStyle) ?? d.tabBarStyle
        tabSwipeEnabled = try c.decodeIfPresent(Bool.self, forKey: .tabSwipeEnabled) ?? d.tabSwipeEnabled
        homeSectionsOrder = try c.decodeIfPresent([HomeSectionID].self, forKey: .homeSectionsOrder) ?? d.homeSectionsOrder
        enabledHomeSections = try c.decodeIfPresent([HomeSectionID].self, forKey: .enabledHomeSections) ?? d.enabledHomeSections
        carouselCardSize = try c.decodeIfPresent(Double.self, forKey: .carouselCardSize) ?? d.carouselCardSize
        enabledLibraryCategories = try c.decodeIfPresent([LibraryCategoryID].self, forKey: .enabledLibraryCategories) ?? d.enabledLibraryCategories
        showRecentlyAddedGrid = try c.decodeIfPresent(Bool.self, forKey: .showRecentlyAddedGrid) ?? d.showRecentlyAddedGrid
        rowDensity = try c.decodeIfPresent(RowDensity.self, forKey: .rowDensity) ?? d.rowDensity
        trackArtworkRadius = try c.decodeIfPresent(Double.self, forKey: .trackArtworkRadius) ?? d.trackArtworkRadius
        showRowArtwork = try c.decodeIfPresent(Bool.self, forKey: .showRowArtwork) ?? d.showRowArtwork
        showRowSourceBadge = try c.decodeIfPresent(Bool.self, forKey: .showRowSourceBadge) ?? d.showRowSourceBadge
        showRowOfflineBadge = try c.decodeIfPresent(Bool.self, forKey: .showRowOfflineBadge) ?? d.showRowOfflineBadge
        showRowDuration = try c.decodeIfPresent(Bool.self, forKey: .showRowDuration) ?? d.showRowDuration
        showRowMenuButton = try c.decodeIfPresent(Bool.self, forKey: .showRowMenuButton) ?? d.showRowMenuButton
        miniPlayerStyle = try c.decodeIfPresent(MiniPlayerStyle.self, forKey: .miniPlayerStyle) ?? d.miniPlayerStyle
        miniPlayerShowProgress = try c.decodeIfPresent(Bool.self, forKey: .miniPlayerShowProgress) ?? d.miniPlayerShowProgress
        miniPlayerShowNextButton = try c.decodeIfPresent(Bool.self, forKey: .miniPlayerShowNextButton) ?? d.miniPlayerShowNextButton
        nowPlayingBackground = try c.decodeIfPresent(NowPlayingBackdropStyle.self, forKey: .nowPlayingBackground) ?? d.nowPlayingBackground
        nowPlayingGlowMode = try c.decodeIfPresent(NowPlayingGlowMode.self, forKey: .nowPlayingGlowMode) ?? d.nowPlayingGlowMode
        artworkPresentation = try c.decodeIfPresent(ArtworkPresentation.self, forKey: .artworkPresentation) ?? d.artworkPresentation
        nowPlayingArtworkRadius = try c.decodeIfPresent(Double.self, forKey: .nowPlayingArtworkRadius) ?? d.nowPlayingArtworkRadius
        showVolumeSlider = try c.decodeIfPresent(Bool.self, forKey: .showVolumeSlider) ?? d.showVolumeSlider
        showFeedbackButtons = try c.decodeIfPresent(Bool.self, forKey: .showFeedbackButtons) ?? d.showFeedbackButtons
        showAirPlayButton = try c.decodeIfPresent(Bool.self, forKey: .showAirPlayButton) ?? d.showAirPlayButton
        showQualityBadge = try c.decodeIfPresent(Bool.self, forKey: .showQualityBadge) ?? d.showQualityBadge
        animateArtworkScaleOnPause = try c.decodeIfPresent(Bool.self, forKey: .animateArtworkScaleOnPause) ?? d.animateArtworkScaleOnPause
    }

    static func preset(_ preset: ThemePreset) -> ThemeConfig {
        var cfg = ThemeConfig()
        switch preset {
        case .appleMusic:
            cfg.accentHex = "#FA243C"
            cfg.backgroundHex = "#000000"
            cfg.elevatedHex = "#1C1C1E"
            cfg.cardStyle = .appleElevated
            cfg.cardCornerRadius = 14
            cfg.trackArtworkRadius = 8
            cfg.nowPlayingArtworkRadius = 14
            cfg.nowPlayingBackground = .dynamicCoverMesh
            cfg.miniPlayerStyle = .appleFloating
            cfg.tabBarStyle = .standard
            cfg.fontDesign = .sfPro

        case .appleMidnight:
            cfg.accentHex = "#FF375F"
            cfg.backgroundHex = "#0F1014"
            cfg.elevatedHex = "#1E2028"
            cfg.cardStyle = .appleElevated
            cfg.cardCornerRadius = 18
            cfg.nowPlayingBackground = .blurredArtwork
            cfg.miniPlayerStyle = .appleFloating

        case .liquidGlass:
            cfg.accentHex = "#9B5CFF"
            cfg.backgroundHex = "#050508"
            cfg.elevatedHex = "#161420"
            cfg.cardStyle = .ultraThinGlass
            cfg.surfaceOpacity = 0.08
            cfg.borderOpacity = 0.24
            cfg.cardCornerRadius = 20
            cfg.trackArtworkRadius = 10
            cfg.nowPlayingArtworkRadius = 20
            cfg.nowPlayingBackground = .dynamicCoverMesh
            cfg.nowPlayingGlowMode = .themeAccent
            cfg.miniPlayerStyle = .appleFloating
            cfg.tabBarStyle = .floatingPill
            cfg.fontDesign = .sfPro

        case .emeraldDark:
            cfg.accentHex = "#1DB954"
            cfg.backgroundHex = "#121212"
            cfg.elevatedHex = "#242424"
            cfg.cardStyle = .appleElevated
            cfg.rowDensity = .compact
            cfg.cardCornerRadius = 12
            cfg.trackArtworkRadius = 6
            cfg.miniPlayerStyle = .dockedFullWidth
            cfg.nowPlayingBackground = .dynamicCoverMesh

        case .pureOLED:
            cfg.accentHex = "#FA243C"
            cfg.backgroundHex = "#000000"
            cfg.elevatedHex = "#141416"
            cfg.cardStyle = .bordered
            cfg.borderOpacity = 0.14
            cfg.nowPlayingBackground = .pureOLED
            cfg.miniPlayerStyle = .compactPill
        }
        return cfg
    }
}

// MARK: - Reactive ThemeManager Singleton

@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    @Published var config: ThemeConfig {
        didSet { persist() }
    }

    private let storageKey = "lp_theme_config_v2"
    private let v5MigrationKey = "lp_theme_v5_liquid_glass_migrated"

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           var decoded = try? JSONDecoder().decode(ThemeConfig.self, from: data) {
            for sec in HomeSectionID.allCases where !decoded.homeSectionsOrder.contains(sec) {
                decoded.homeSectionsOrder.append(sec)
                decoded.enabledHomeSections.append(sec)
            }
            if !UserDefaults.standard.bool(forKey: v5MigrationKey) {
                UserDefaults.standard.set(true, forKey: v5MigrationKey)
                // Migrate untouched Part 4 default config to the approved Part 5 OLED Liquid Glass look
                if decoded == ThemeConfig.preset(.appleMusic) {
                    decoded = ThemeConfig.preset(.liquidGlass)
                }
            }
            self.config = decoded
        } else {
            UserDefaults.standard.set(true, forKey: v5MigrationKey)
            self.config = ThemeConfig.preset(.liquidGlass)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    var accentColor: Color { Color(hex: config.accentHex) }
    var backgroundColor: Color { Color(hex: config.backgroundHex) }
    var elevatedColor: Color { Color(hex: config.elevatedHex) }
    var offlineGreen: Color { Color(red: 0.19, green: 0.84, blue: 0.46) }
    var dangerColor: Color { Color(red: 1.0, green: 0.27, blue: 0.33) }

    var isLightBackground: Bool {
        let ui = UIColor(backgroundColor)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance > 0.58
    }

    var primaryTextColor: Color {
        isLightBackground ? Color.black.opacity(0.92) : Color.white
    }

    var secondaryTextColor: Color {
        isLightBackground ? Color.black.opacity(0.62) : Color.white.opacity(0.66)
    }

    // Ensures readable foreground text even when user chooses Pure White (#FFFFFF) accent
    var onAccentColor: Color {
        let ui = UIColor(accentColor)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance > 0.65 ? .black : .white
    }

    var springAnimation: Animation {
        .spring(response: config.springResponse, dampingFraction: 0.82)
    }

    var visibleTabs: [AppTabID] {
        let filtered = config.tabOrder.filter { config.enabledTabs.contains($0) }
        return filtered.isEmpty ? [.listen, .library] : filtered
    }

    var visibleHomeSections: [HomeSectionID] {
        config.homeSectionsOrder.filter { config.enabledHomeSections.contains($0) }
    }

    func applyPreset(_ preset: ThemePreset) {
        triggerHaptic(.medium)
        withAnimation(springAnimation) {
            config = ThemeConfig.preset(preset)
        }
    }

    func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard config.hapticsEnabled else { return }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }

    func exportJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    func importJSON(_ raw: String) -> Bool {
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ThemeConfig.self, from: data) else {
            return false
        }
        withAnimation(springAnimation) {
            config = decoded
        }
        return true
    }
}

// MARK: - View Modifiers & Color Hex Helpers

struct AdaptiveCardModifier: ViewModifier {
    @EnvironmentObject private var theme: ThemeManager
    var customRadius: CGFloat? = nil

    func body(content: Content) -> some View {
        let r = customRadius ?? CGFloat(theme.config.cardCornerRadius)
        let shape = RoundedRectangle(cornerRadius: r, style: .continuous)

        switch theme.config.cardStyle {
        case .appleElevated:
            content
                .background(theme.elevatedColor, in: shape)
                .overlay(shape.stroke(Color.white.opacity(theme.config.borderOpacity * 0.5), lineWidth: 0.5))
        case .ultraThinGlass:
            content
                .modifier(
                    LiquidGlassModifier(
                        shape: shape,
                        tintColor: Color(white: 0.09).opacity(0.55),
                        borderTopOpacity: max(0.20, theme.config.borderOpacity),
                        borderBottomOpacity: 0.04
                    )
                )
        case .bordered:
            content
                .background(Color.white.opacity(theme.config.surfaceOpacity * 0.5), in: shape)
                .overlay(shape.stroke(Color.white.opacity(max(0.14, theme.config.borderOpacity)), lineWidth: 1))
        case .flat:
            content
                .background(Color.white.opacity(theme.config.surfaceOpacity), in: shape)
        }
    }
}

struct PressScaleButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .opacity(configuration.isPressed ? 0.9 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressScaleButtonStyle {
    static var pressScale: PressScaleButtonStyle { PressScaleButtonStyle() }
}

extension View {
    func adaptiveCard(radius: CGFloat? = nil) -> some View {
        modifier(AdaptiveCardModifier(customRadius: radius))
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (250, 36, 60)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: 1.0
        )
    }

    func toHexString() -> String {
        let ui = UIColor(self)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        if let converted = ui.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
           let comps = converted.components, !comps.isEmpty {
            let rawR = comps[0]
            let rawG = comps.count > 2 ? comps[1] : comps[0]
            let rawB = comps.count > 2 ? comps[2] : comps[0]
            let r = Int(round(min(max(rawR, 0), 1) * 255))
            let g = Int(round(min(max(rawG, 0), 1) * 255))
            let b = Int(round(min(max(rawB, 0), 1) * 255))
            return String(format: "#%02X%02X%02X", r, g, b)
        }
        return "#FA243C"
    }
}

// MARK: - Dominant Artwork Color Extractor (non-isolated, actor-safe)

enum ArtworkColorExtractor {
    static func extractColors(from image: UIImage?, fallbackAccent: Color) -> [Color] {
        guard let cgImage = image?.cgImage else {
            return [fallbackAccent.opacity(0.55), Color(red: 0.14, green: 0.06, blue: 0.12)]
        }
        let width = 8
        let height = 8
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        var rawData = [UInt8](repeating: 0, count: height * bytesPerRow)

        guard let context = CGContext(
            data: &rawData,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return [fallbackAccent.opacity(0.5), Color(white: 0.12)]
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var samples: [(r: Double, g: Double, b: Double, sat: Double)] = []
        for idx in stride(from: 0, to: rawData.count, by: 4) {
            let r = Double(rawData[idx]) / 255.0
            let g = Double(rawData[idx + 1]) / 255.0
            let b = Double(rawData[idx + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            if maxC > 0.14 && minC < 0.88 {
                samples.append((r, g, b, sat))
            }
        }

        guard !samples.isEmpty else {
            return [fallbackAccent.opacity(0.45), Color(white: 0.12)]
        }

        let sorted = samples.sorted { $0.sat > $1.sat }
        let c1 = sorted[0]
        let c2 = sorted[min(sorted.count / 2, sorted.count - 1)]
        return [
            Color(red: c1.r * 0.85, green: c1.g * 0.85, blue: c1.b * 0.85),
            Color(red: c2.r * 0.65, green: c2.g * 0.65, blue: c2.b * 0.65)
        ]
    }
}
