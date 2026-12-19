import SwiftUI
import UIKit
import Combine
import os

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
    case fullCoverColor = "Весь фон под цвет обложки"
    case blurredArtwork = "Размытая обложка"
    case pulsingEqualizer = "Пульсирующий ореол"
    case accentGlow = "Свечение акцента"
    case pureOLED = "Чистый чёрный OLED"

    var id: String { rawValue }
}

enum NowPlayingGlowMode: String, CaseIterable, Identifiable, Codable {
    case artworkColors = "Цвета обложки"
    case themeAccent = "Акцентный цвет темы"
    case customColor = "Свой цвет"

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
    var nowPlayingShowGlow: Bool = true
    var nowPlayingPulseToBeat: Bool = true
    var nowPlayingPulseSensitivity: Double = 1.0
    var nowPlayingCoverBorderEqualizer: Bool = true
    var nowPlayingGlowIntensity: Double = 1.05
    var nowPlayingGlowSpread: Double = 1.05
    var nowPlayingCustomGlowHex: String = "#8B5CF6"
    var artworkPresentation: ArtworkPresentation = .appleSquare
    var nowPlayingArtworkRadius: Double = 20
    var showVolumeSlider: Bool = true
    var showFeedbackButtons: Bool = true
    var showAirPlayButton: Bool = true
    var showQualityBadge: Bool = true
    var animateArtworkScaleOnPause: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ThemeConfig.preset(.liquidGlass)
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
        nowPlayingShowGlow = try c.decodeIfPresent(Bool.self, forKey: .nowPlayingShowGlow) ?? d.nowPlayingShowGlow
        nowPlayingPulseToBeat = try c.decodeIfPresent(Bool.self, forKey: .nowPlayingPulseToBeat) ?? d.nowPlayingPulseToBeat
        nowPlayingPulseSensitivity = try c.decodeIfPresent(Double.self, forKey: .nowPlayingPulseSensitivity) ?? d.nowPlayingPulseSensitivity
        nowPlayingCoverBorderEqualizer = try c.decodeIfPresent(Bool.self, forKey: .nowPlayingCoverBorderEqualizer) ?? d.nowPlayingCoverBorderEqualizer
        nowPlayingGlowIntensity = try c.decodeIfPresent(Double.self, forKey: .nowPlayingGlowIntensity) ?? d.nowPlayingGlowIntensity
        nowPlayingGlowSpread = try c.decodeIfPresent(Double.self, forKey: .nowPlayingGlowSpread) ?? d.nowPlayingGlowSpread
        nowPlayingCustomGlowHex = try c.decodeIfPresent(String.self, forKey: .nowPlayingCustomGlowHex) ?? d.nowPlayingCustomGlowHex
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
            cfg.accentHex = "#8B5CF6"
            cfg.backgroundHex = "#05050A"
            cfg.elevatedHex = "#12111C"
            cfg.cardStyle = .ultraThinGlass
            cfg.surfaceOpacity = 0.06
            cfg.borderOpacity = 0.10
            cfg.cardCornerRadius = 16
            cfg.trackArtworkRadius = 10
            cfg.nowPlayingArtworkRadius = 20
            cfg.nowPlayingBackground = .dynamicCoverMesh
            cfg.nowPlayingGlowMode = .artworkColors
            cfg.nowPlayingShowGlow = true
            cfg.nowPlayingPulseToBeat = true
            cfg.nowPlayingPulseSensitivity = 1.0
            cfg.nowPlayingCoverBorderEqualizer = true
            cfg.nowPlayingGlowIntensity = 1.05
            cfg.nowPlayingGlowSpread = 1.05
            cfg.nowPlayingCustomGlowHex = "#8B5CF6"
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
        didSet {
            refreshCachedColors()
            persist()
        }
    }

    private(set) var accentColor: Color = Color(hex: "#8B5CF6")
    private(set) var accentDeepColor: Color = Color(red: 91.0 / 255.0, green: 33.0 / 255.0, blue: 182.0 / 255.0)
    private(set) var accentMidColor: Color = Color(red: 49.0 / 255.0, green: 46.0 / 255.0, blue: 129.0 / 255.0)
    private(set) var accentHighlightColor: Color = Color(red: 196.0 / 255.0, green: 175.0 / 255.0, blue: 1.0)
    private(set) var backgroundColor: Color = Color(hex: "#05050A")
    private(set) var elevatedColor: Color = Color(hex: "#12111C")
    private(set) var isLightBackground: Bool = false
    private(set) var onAccentColor: Color = .white

    private let storageKey = "lp_theme_config_v2"
    private let v5MigrationKey = "lp_theme_v5_liquid_glass_migrated"
    private let v5CoverGlowMigrationKey = "lp_theme_v5_cover_glow_default_v1"
    private var persistTask: Task<Void, Never>?
    private let lightImpactGenerator = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpactGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let heavyImpactGenerator = UIImpactFeedbackGenerator(style: .heavy)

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
            if !UserDefaults.standard.bool(forKey: v5CoverGlowMigrationKey) {
                UserDefaults.standard.set(true, forKey: v5CoverGlowMigrationKey)
                decoded.nowPlayingGlowMode = .artworkColors
            }
            Self.normalizeConfig(&decoded)
            self.config = decoded
        } else {
            UserDefaults.standard.set(true, forKey: v5MigrationKey)
            UserDefaults.standard.set(true, forKey: v5CoverGlowMigrationKey)
            self.config = ThemeConfig.preset(.liquidGlass)
        }
        refreshCachedColors()
    }

    private func persist() {
        persistTask?.cancel()
        let snapshot = config
        let key = storageKey
        persistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, self != nil else { return }
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    func flushPersist() {
        persistTask?.cancel()
        persistTask = nil
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    private static func normalizeConfig(_ cfg: inout ThemeConfig) {
        cfg.tabOrder = normalizeOrderedAllCases(cfg.tabOrder)
        cfg.homeSectionsOrder = normalizeOrderedAllCases(cfg.homeSectionsOrder)
        cfg.enabledTabs = deduplicatePreservingOrder(cfg.enabledTabs)
        if !cfg.enabledTabs.contains(.listen) && !cfg.enabledTabs.contains(.settings) {
            cfg.enabledTabs.append(.listen)
        }
        cfg.enabledHomeSections = deduplicatePreservingOrder(cfg.enabledHomeSections)
        cfg.enabledLibraryCategories = deduplicatePreservingOrder(cfg.enabledLibraryCategories)
    }

    private static func normalizeOrderedAllCases<T: CaseIterable & Hashable>(_ items: [T]) -> [T] {
        var result = deduplicatePreservingOrder(items)
        for item in T.allCases where !result.contains(item) {
            result.append(item)
        }
        return result
    }

    private static func deduplicatePreservingOrder<T: Hashable>(_ items: [T]) -> [T] {
        var seen = Set<T>()
        var result: [T] = []
        result.reserveCapacity(items.count)
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    private func refreshCachedColors() {
        let baseAccent = Color(hex: config.accentHex)
        let baseBg = Color(hex: config.backgroundHex)
        accentColor = baseAccent
        backgroundColor = baseBg
        elevatedColor = Color(hex: config.elevatedHex)

        let uiAccent = UIColor(baseAccent)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if uiAccent.getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
            if s < 0.08 {
                // Near-neutral accent (e.g. Pure White): derive cool metallic slate shades
                accentDeepColor = Color(red: Double(max(b * 0.44, 0.18)), green: Double(max(b * 0.44, 0.18)), blue: Double(max(b * 0.50, 0.22)))
                accentMidColor = Color(red: Double(max(b * 0.24, 0.10)), green: Double(max(b * 0.24, 0.10)), blue: Double(max(b * 0.28, 0.13)))
                accentHighlightColor = Color(white: Double(min(max(b, 0.88), 1.0)))
            } else {
                accentDeepColor = Color(hue: Double(h), saturation: Double(min(s * 1.15, 1.0)), brightness: Double(max(b * 0.58, 0.16)))
                accentMidColor = Color(hue: Double(h), saturation: Double(min(s * 1.18, 1.0)), brightness: Double(max(b * 0.34, 0.10)))
                accentHighlightColor = Color(hue: Double(h), saturation: Double(s * 0.48), brightness: Double(min(max(b * 1.05, 0.94), 1.0)))
            }
        } else {
            accentDeepColor = baseAccent.opacity(0.65)
            accentMidColor = baseAccent.opacity(0.35)
            accentHighlightColor = baseAccent.opacity(0.95)
        }

        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
        let uiBg = UIColor(baseBg)
        uiBg.getRed(&r, green: &g, blue: &bl, alpha: &a)
        isLightBackground = (0.299 * r + 0.587 * g + 0.114 * bl) > 0.58

        uiAccent.getRed(&r, green: &g, blue: &bl, alpha: &a)
        onAccentColor = (0.299 * r + 0.587 * g + 0.114 * bl) > 0.65 ? .black : .white
    }

    var offlineGreen: Color { Color(red: 0.19, green: 0.84, blue: 0.46) }
    var dangerColor: Color { Color(red: 1.0, green: 0.27, blue: 0.33) }

    var primaryTextColor: Color {
        isLightBackground ? Color.black.opacity(0.92) : LplayPalette.primaryText
    }

    var secondaryTextColor: Color {
        isLightBackground ? Color.black.opacity(0.62) : LplayPalette.secondaryText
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
        let generator: UIImpactFeedbackGenerator
        switch style {
        case .light: generator = lightImpactGenerator
        case .medium: generator = mediumImpactGenerator
        case .heavy: generator = heavyImpactGenerator
        case .soft: generator = lightImpactGenerator
        case .rigid: generator = mediumImpactGenerator
        @unknown default: generator = lightImpactGenerator
        }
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
              var decoded = try? JSONDecoder().decode(ThemeConfig.self, from: data) else {
            return false
        }
        Self.normalizeConfig(&decoded)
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
        let rimColor = theme.isLightBackground ? Color.black : Color.white

        switch theme.config.cardStyle {
        case .appleElevated:
            content
                .background(theme.elevatedColor, in: shape)
                .overlay(
                    shape.strokeBorder(rimColor.opacity(theme.config.borderOpacity * 0.5), lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
        case .ultraThinGlass:
            // Lightweight translucent surface + subtle rim for scrolling cards (no heavy per-card blur)
            let fill = theme.isLightBackground
                ? Color.white.opacity(0.72)
                : Color(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 26.0 / 255.0).opacity(max(0.54, min(0.82, 0.52 + theme.config.surfaceOpacity)))
            let topOpacity = max(0.18, theme.config.borderOpacity)
            content
                .background(fill, in: shape)
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: rimColor.opacity(topOpacity), location: 0.0),
                                .init(color: rimColor.opacity(topOpacity * 0.35), location: 0.45),
                                .init(color: rimColor.opacity(0.04), location: 1.0)
                            ],
                            startPoint: UnitPoint(x: 0.65, y: 0.0),
                            endPoint: UnitPoint(x: 0.35, y: 1.0)
                        ),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
                )
        case .bordered:
            content
                .background(rimColor.opacity(theme.config.surfaceOpacity * 0.5), in: shape)
                .overlay(
                    shape.strokeBorder(rimColor.opacity(max(0.14, theme.config.borderOpacity)), lineWidth: 1)
                        .allowsHitTesting(false)
                )
        case .flat:
            content
                .background(rimColor.opacity(theme.config.surfaceOpacity), in: shape)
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
    private static let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB)

    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch cleaned.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (
                255,
                ((int >> 8) & 0xF) * 17,
                ((int >> 4) & 0xF) * 17,
                (int & 0xF) * 17
            )
        case 6: // RRGGBB (24-bit)
            (a, r, g, b) = (255, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        case 8: // AARRGGBB (32-bit)
            (a, r, g, b) = ((int >> 24) & 0xFF, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 250, 36, 60)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: Double(a) / 255.0
        )
    }

    func toHexString() -> String {
        let ui = UIColor(self)
        guard let srgb = Self.sRGBSpace,
              let converted = ui.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
              let comps = converted.components, !comps.isEmpty else {
            return "#FA243C"
        }
        let rawR = comps[0]
        let rawG = comps.count > 2 ? comps[1] : comps[0]
        let rawB = comps.count > 2 ? comps[2] : comps[0]
        let r = Int(round(min(max(rawR, 0), 1) * 255))
        let g = Int(round(min(max(rawG, 0), 1) * 255))
        let b = Int(round(min(max(rawB, 0), 1) * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

// MARK: - Dominant Artwork Color Extractor (non-isolated, actor-safe, cached by trackID)

enum ArtworkColorExtractor {
    private struct CacheState {
        var entries: [String: [Color]] = [:]
        var order: [String] = []
    }

    private static let maxCacheEntries = 80
    private static let cacheLock = OSAllocatedUnfairLock<CacheState>(initialState: CacheState())

    static func cachedColors(for trackID: String) -> [Color]? {
        cacheLock.withLock { $0.entries[trackID] }
    }

    static func extractColors(from image: UIImage?, trackID: String? = nil, fallbackAccent: Color) -> [Color] {
        if let trackID, let cached = cacheLock.withLock({ $0.entries[trackID] }) {
            return cached
        }

        // Noble bright lavender-silvery-indigo halo for bright/white/grayscale covers
        let neutralSlate = [
            Color(red: 0.68, green: 0.60, blue: 0.98),
            Color(red: 0.48, green: 0.38, blue: 0.92),
            Color(red: 0.32, green: 0.24, blue: 0.72)
        ]

        guard let cgImage = image?.cgImage else {
            return [fallbackAccent, fallbackAccent.opacity(0.78), fallbackAccent.opacity(0.48)]
        }

        let width = 12
        let height = 12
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
            return neutralSlate
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var colorfulSamples: [(r: Double, g: Double, b: Double, sat: Double, lum: Double)] = []
        var totalLum: Double = 0
        var pixelCount = 0

        for idx in stride(from: 0, to: rawData.count, by: 4) {
            let r = Double(rawData[idx]) / 255.0
            let g = Double(rawData[idx + 1]) / 255.0
            let b = Double(rawData[idx + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            totalLum += lum
            pixelCount += 1

            if maxC > 0.04 && minC < 0.94 && sat >= 0.10 {
                colorfulSamples.append((r, g, b, sat, lum))
            }
        }

        let result: [Color]
        if colorfulSamples.count >= 3 {
            let sorted = colorfulSamples.sorted { ($0.sat * (0.35 + 0.65 * $0.lum)) > ($1.sat * (0.35 + 0.65 * $0.lum)) }
            let primary = normalizeGlowRGB(sorted[0], minSaturation: 0.75, maxSaturation: 0.95, minBrightness: 0.85, maxBrightness: 1.0)
            let secondaryRaw = sorted[min(sorted.count / 3, sorted.count - 1)]
            let secondary = normalizeGlowRGB(secondaryRaw, minSaturation: 0.72, maxSaturation: 0.92, minBrightness: 0.85, maxBrightness: 0.96)
            let tertiaryRaw = sorted[min((sorted.count * 2) / 3, sorted.count - 1)]
            let tertiary = normalizeGlowRGB(tertiaryRaw, minSaturation: 0.68, maxSaturation: 0.88, minBrightness: 0.76, maxBrightness: 0.90)
            result = [primary, secondary, tertiary]
        } else {
            // Bright/white/grayscale cover art -> luminous cool lavender-silvery / deep indigo halo
            let avgLum = pixelCount > 0 ? totalLum / Double(pixelCount) : 0.5
            if avgLum > 0.50 {
                result = neutralSlate
            } else {
                result = [
                    Color(red: 0.64, green: 0.54, blue: 0.96),
                    Color(red: 0.46, green: 0.36, blue: 0.88),
                    Color(red: 0.30, green: 0.22, blue: 0.68)
                ]
            }
        }

        if let trackID {
            cacheLock.withLock { state in
                if state.entries[trackID] != nil {
                    state.order.removeAll { $0 == trackID }
                } else if state.entries.count >= maxCacheEntries, !state.order.isEmpty {
                    let oldest = state.order.removeFirst()
                    state.entries.removeValue(forKey: oldest)
                }
                state.entries[trackID] = result
                state.order.append(trackID)
            }
        }
        return result
    }

    private static func normalizeGlowRGB(
        _ sample: (r: Double, g: Double, b: Double, sat: Double, lum: Double),
        minSaturation: Double,
        maxSaturation: Double,
        minBrightness: Double,
        maxBrightness: Double
    ) -> Color {
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        let uiColor = UIColor(red: sample.r, green: sample.g, blue: sample.b, alpha: 1.0)
        if uiColor.getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
            let boostedSat = min(max(Double(s), minSaturation), maxSaturation)
            let boostedBright = min(max(Double(b), minBrightness), maxBrightness)
            return Color(UIColor(hue: h, saturation: boostedSat, brightness: boostedBright, alpha: 1.0))
        }
        return Color(red: sample.r, green: sample.g, blue: sample.b)
    }
}
