import SwiftUI
import UIKit

struct CustomizationView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    @State private var showImportSheet = false
    @State private var importJSONText = ""

    private static let accentSwatches: [(name: String, hex: String)] = [
        ("Apple Crimson", "#FA243C"),
        ("Apple Rose", "#FF375F"),
        ("Electric Violet", "#9B5CFF"),
        ("Spotify Green", "#1DB954"),
        ("Ocean Blue", "#0A84FF"),
        ("Sunset Orange", "#FF6B2C"),
        ("Gold Amber", "#FFB300"),
        ("Mint Cyan", "#00D4AA"),
        ("Pure White", "#FFFFFF"),
        ("Hot Magenta", "#FF2D95")
    ]

    private static let backgroundSwatches: [(name: String, hex: String)] = [
        ("OLED Чёрный", "#000000"),
        ("Графит", "#111114"),
        ("Ночной Синий", "#090D16"),
        ("Глубокий Бордо", "#14090E")
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                Form {
                    // Live Preview Banner
                    Section {
                        livePreviewCard
                            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                            .listRowBackground(Color.clear)
                    } header: {
                        Text("Живое превью")
                    }

                    // 1. One-tap Presets
                    Section("Готовые темы в 1 тап") {
                        ForEach(ThemePreset.allCases) { preset in
                            Button {
                                theme.applyPreset(preset)
                                container.showToast("Применена тема «\(preset.rawValue)»")
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.rawValue)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(theme.primaryTextColor)
                                    Text(preset.description)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }

                    // 2. Colors
                    Section("Цвета и палитра") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Быстрый выбор акцента")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(Self.accentSwatches, id: \.hex) { item in
                                        let selected = theme.config.accentHex.uppercased() == item.hex.uppercased()
                                        let isLightSwatch = item.hex.uppercased() == "#FFFFFF"
                                        Button {
                                            theme.triggerHaptic(.light)
                                            theme.config.accentHex = item.hex
                                        } label: {
                                            Circle()
                                                .fill(Color(hex: item.hex))
                                                .frame(width: 28, height: 28)
                                                .overlay(
                                                    Circle()
                                                        .stroke(isLightSwatch ? Color.black.opacity(0.28) : Color.clear, lineWidth: 1)
                                                )
                                                .padding(3)
                                                .overlay(
                                                    Circle()
                                                        .stroke(
                                                            selected
                                                                ? (isLightSwatch ? (theme.isLightBackground ? Color.black : Color.white) : theme.primaryTextColor)
                                                                : Color.clear,
                                                            lineWidth: 2
                                                        )
                                                )
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(item.name)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }

                        DeferredThemeColorPicker(title: "Свой акцентный цвет", committedHex: theme.config.accentHex) { hex in
                            theme.config.accentHex = hex
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Фон приложения")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                ForEach(Self.backgroundSwatches, id: \.hex) { bg in
                                    Button {
                                        theme.config.backgroundHex = bg.hex
                                    } label: {
                                        Text(bg.name)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Color(hex: bg.hex), in: Capsule())
                                            .overlay(
                                                Capsule().stroke(
                                                    theme.config.backgroundHex.uppercased() == bg.hex.uppercased()
                                                        ? theme.accentColor
                                                        : (theme.isLightBackground ? Color.black.opacity(0.18) : Color.white.opacity(0.2)),
                                                    lineWidth: 1.2
                                                )
                                            )
                                            .foregroundStyle(Color.white)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        DeferredThemeColorPicker(title: "Свой цвет фона", committedHex: theme.config.backgroundHex) { hex in
                            theme.config.backgroundHex = hex
                        }

                        DeferredThemeColorPicker(title: "Цвет карточек и кнопок", committedHex: theme.config.elevatedHex) { hex in
                            theme.config.elevatedHex = hex
                        }
                    }

                    // 3. Surfaces, Geometry, Font & Haptics
                    Section("Поверхности, шрифты и тактильность") {
                        Picker("Стиль карточек", selection: $theme.config.cardStyle) {
                            ForEach(CardSurfaceStyle.allCases) { style in
                                Text(style.rawValue).tag(style)
                            }
                        }

                        sliderRow(
                            title: "Скругление карточек",
                            value: theme.config.cardCornerRadius,
                            range: 4...28,
                            unit: "pt"
                        ) { theme.config.cardCornerRadius = $0 }

                        sliderRow(
                            title: "Яркость обводки",
                            value: theme.config.borderOpacity,
                            range: 0...0.35,
                            multiplier: 100,
                            unit: "%"
                        ) { theme.config.borderOpacity = $0 }

                        Picker("Шрифт интерфейса", selection: $theme.config.fontDesign) {
                            ForEach(AppFontDesign.allCases) { font in
                                Text(font.rawValue).tag(font)
                            }
                        }

                        Toggle("Вибрация (Haptics) при нажатиях", isOn: $theme.config.hapticsEnabled)

                        sliderRow(
                            title: "Скорость пружинных анимаций",
                            value: theme.config.springResponse,
                            range: 0.20...0.60,
                            multiplier: 100,
                            unit: "%"
                        ) { theme.config.springResponse = $0 }
                    }

                    // 4. Tab Bar Constructor
                    Section {
                        Picker("Стиль нижней панели", selection: $theme.config.tabBarStyle) {
                            ForEach(TabBarStyle.allCases) { style in
                                Text(style.rawValue).tag(style)
                            }
                        }

                        Toggle("Свайп между вкладками", isOn: $theme.config.tabSwipeEnabled)

                        ForEach(Array(theme.config.tabOrder.enumerated()), id: \.element.id) { idx, tab in
                            HStack(spacing: 12) {
                                Image(systemName: tab.systemImage)
                                    .foregroundStyle(theme.accentColor)
                                    .frame(width: 22)

                                Text(tab.rawValue)
                                    .foregroundStyle(theme.primaryTextColor)

                                Spacer()

                                Button {
                                    moveTab(from: idx, delta: -1)
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.caption.bold())
                                }
                                .buttonStyle(.plain)
                                .disabled(idx == 0)

                                Button {
                                    moveTab(from: idx, delta: 1)
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.caption.bold())
                                }
                                .buttonStyle(.plain)
                                .disabled(idx == theme.config.tabOrder.count - 1)

                                Toggle("", isOn: Binding(
                                    get: { theme.config.enabledTabs.contains(tab) },
                                    set: { enabled in
                                        toggleTab(tab, enabled: enabled)
                                    }
                                ))
                                .labelsHidden()
                            }
                        }
                    } header: {
                        Text("Конструктор нижней панели (Tab Bar)")
                    } footer: {
                        Text("Меняйте порядок вкладок стрелками или скрывайте лишние. В «Настройки» всегда можно попасть через иконку шестерёнки в шапке «Слушать».")
                    }

                    // 5. Home Screen ("Слушать") Constructor
                    Section("Конструктор экрана «Слушать»") {
                        ForEach(Array(theme.config.homeSectionsOrder.enumerated()), id: \.element.id) { idx, sec in
                            HStack(spacing: 10) {
                                Text(sec.rawValue)
                                    .font(.subheadline)
                                    .lineLimit(1)

                                Spacer()

                                Button {
                                    moveHomeSection(from: idx, delta: -1)
                                } label: {
                                    Image(systemName: "chevron.up").font(.caption.bold())
                                }
                                .buttonStyle(.plain)
                                .disabled(idx == 0)

                                Button {
                                    moveHomeSection(from: idx, delta: 1)
                                } label: {
                                    Image(systemName: "chevron.down").font(.caption.bold())
                                }
                                .buttonStyle(.plain)
                                .disabled(idx == theme.config.homeSectionsOrder.count - 1)

                                Toggle("", isOn: Binding(
                                    get: { theme.config.enabledHomeSections.contains(sec) },
                                    set: { enabled in
                                        if enabled {
                                            if !theme.config.enabledHomeSections.contains(sec) {
                                                theme.config.enabledHomeSections.append(sec)
                                            }
                                        } else {
                                            theme.config.enabledHomeSections.removeAll { $0 == sec }
                                        }
                                    }
                                ))
                                .labelsHidden()
                            }
                        }
                    }

                    // 6. Library ("Медиатека") Constructor
                    Section("Разделы «Медиатеки»") {
                        Toggle("Сетка «Недавно добавленные» (2 колонки)", isOn: $theme.config.showRecentlyAddedGrid)

                        ForEach(LibraryCategoryID.allCases) { cat in
                            Toggle(isOn: Binding(
                                get: { theme.config.enabledLibraryCategories.contains(cat) },
                                set: { enabled in
                                    if enabled {
                                        if !theme.config.enabledLibraryCategories.contains(cat) {
                                            theme.config.enabledLibraryCategories.append(cat)
                                        }
                                    } else if theme.config.enabledLibraryCategories.count > 1 {
                                        theme.config.enabledLibraryCategories.removeAll { $0 == cat }
                                    } else {
                                        container.showToast("Должна оставаться хотя бы одна категория медиатеки")
                                    }
                                }
                            )) {
                                Label(cat.rawValue, systemImage: cat.systemImage)
                            }
                        }
                    }

                    // 7. Track List Density & Elements
                    Section("Списки треков") {
                        Picker("Плотность строк", selection: $theme.config.rowDensity) {
                            ForEach(RowDensity.allCases) { d in
                                Text(d.rawValue).tag(d)
                            }
                        }

                        sliderRow(
                            title: "Скругление обложек в списке",
                            value: theme.config.trackArtworkRadius,
                            range: 0...25,
                            unit: "pt"
                        ) { theme.config.trackArtworkRadius = $0 }

                        Toggle("Показывать обложки", isOn: $theme.config.showRowArtwork)
                        Toggle("Бейдж источника (SC / YT)", isOn: $theme.config.showRowSourceBadge)
                        Toggle("Иконка офлайн-загрузки", isOn: $theme.config.showRowOfflineBadge)
                        Toggle("Длительность трека", isOn: $theme.config.showRowDuration)
                        Toggle("Кнопка меню «•••» на строке", isOn: $theme.config.showRowMenuButton)
                    }

                    // 8. Mini Player
                    Section("Мини-плеер") {
                        Picker("Внешний вид мини-плеера", selection: $theme.config.miniPlayerStyle) {
                            ForEach(MiniPlayerStyle.allCases) { style in
                                Text(style.rawValue).tag(style)
                            }
                        }
                        Toggle("Полоска прогресса снизу", isOn: $theme.config.miniPlayerShowProgress)
                        Toggle("Кнопка «Следующий трек»", isOn: $theme.config.miniPlayerShowNextButton)
                    }

                    // 9. Now Playing Studio
                    Section("Экран «Сейчас играет» и свечение") {
                        Toggle("Свечение за обложкой", isOn: $theme.config.nowPlayingShowGlow)

                        if theme.config.nowPlayingShowGlow {
                            Toggle("Пульсация под бит", isOn: $theme.config.nowPlayingPulseToBeat)

                            Picker("Источник цвета свечения", selection: $theme.config.nowPlayingGlowMode) {
                                ForEach(NowPlayingGlowMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }

                            if theme.config.nowPlayingGlowMode == .themeAccent {
                                DeferredThemeColorPicker(title: "Цвет свечения и акцента", committedHex: theme.config.accentHex) { hex in
                                    theme.config.accentHex = hex
                                }
                            } else if theme.config.nowPlayingGlowMode == .customColor {
                                DeferredThemeColorPicker(title: "Свой цвет свечения", committedHex: theme.config.nowPlayingCustomGlowHex) { hex in
                                    theme.config.nowPlayingCustomGlowHex = hex
                                }
                            }

                            sliderRow(
                                title: "Яркость свечения",
                                value: theme.config.nowPlayingGlowIntensity,
                                range: 0.2...1.8,
                                multiplier: 100,
                                unit: "%"
                            ) { theme.config.nowPlayingGlowIntensity = $0 }

                            sliderRow(
                                title: "Размах ореола",
                                value: theme.config.nowPlayingGlowSpread,
                                range: 0.5...1.6,
                                multiplier: 100,
                                unit: "%"
                            ) { theme.config.nowPlayingGlowSpread = $0 }
                        }

                        if (theme.config.nowPlayingShowGlow && theme.config.nowPlayingPulseToBeat) || theme.config.nowPlayingCoverBorderEqualizer {
                            sliderRow(
                                title: "Чувствительность пульсации",
                                value: theme.config.nowPlayingPulseSensitivity,
                                range: 0.3...2.0,
                                multiplier: 100,
                                unit: "%"
                            ) { theme.config.nowPlayingPulseSensitivity = $0 }
                        }

                        Toggle("Эквалайзер в обводке обложки", isOn: $theme.config.nowPlayingCoverBorderEqualizer)

                        Picker("Фон плеера", selection: $theme.config.nowPlayingBackground) {
                            ForEach(NowPlayingBackdropStyle.allCases) { bg in
                                Text(bg.rawValue).tag(bg)
                            }
                        }

                        Picker("Вид обложки", selection: $theme.config.artworkPresentation) {
                            ForEach(ArtworkPresentation.allCases) { art in
                                Text(art.rawValue).tag(art)
                            }
                        }

                        sliderRow(
                            title: "Скругление большой обложки",
                            value: min(max(theme.config.nowPlayingArtworkRadius, 14), 26),
                            range: 14...26,
                            unit: "pt"
                        ) { theme.config.nowPlayingArtworkRadius = $0 }

                        Toggle("Сжимать обложку на паузе (Apple Music)", isOn: $theme.config.animateArtworkScaleOnPause)
                        Toggle("Ползунок громкости", isOn: $theme.config.showVolumeSlider)
                        Toggle("Кнопки «Нравится / Не нравится»", isOn: $theme.config.showFeedbackButtons)
                        Toggle("Кнопка AirPlay", isOn: $theme.config.showAirPlayButton)
                        Toggle("Бейдж качества (Офлайн / M4A / HLS)", isOn: $theme.config.showQualityBadge)
                    }

                    // 10. Export / Import / Reset
                    Section("Сохранение и перенос темы") {
                        Button {
                            UIPasteboard.general.string = theme.exportJSON()
                            container.showToast("JSON темы скопирован в буфер")
                        } label: {
                            Label("Скопировать конфиг темы (JSON)", systemImage: "doc.on.doc")
                        }

                        Button {
                            importJSONText = ""
                            showImportSheet = true
                        } label: {
                            Label("Вставить конфиг темы (JSON)", systemImage: "square.and.arrow.down")
                        }

                        Button(role: .destructive) {
                            theme.applyPreset(.liquidGlass)
                            container.showToast("Сброшено к стандарту Liquid Glass")
                        } label: {
                            Label("Сбросить к стандарту Liquid Glass", systemImage: "arrow.counterclockwise")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Кастомизация UI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showImportSheet) {
                ThemeJSONImportSheet(
                    text: $importJSONText,
                    accentColor: theme.accentColor,
                    backgroundColor: theme.backgroundColor,
                    primaryTextColor: theme.primaryTextColor,
                    secondaryTextColor: theme.secondaryTextColor,
                    onApply: { raw in
                        if theme.importJSON(raw) {
                            container.showToast("Тема успешно применена")
                            return true
                        } else {
                            container.showToast("Некорректный JSON темы")
                            return false
                        }
                    }
                )
            }
        }
    }

    // MARK: - Live Preview Mini Card

    private var livePreviewCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: CGFloat(theme.config.trackArtworkRadius), style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [theme.accentColor, theme.accentColor.opacity(0.4)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 48, height: 48)
                    .overlay(Image(systemName: "music.note").foregroundStyle(theme.onAccentColor))

                VStack(alignment: .leading, spacing: 3) {
                    Text("Пример трека • Apple Music")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                    Text("Исполнитель • Офлайн M4A")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(theme.accentColor)
            }

            HStack(spacing: 8) {
                Label("Слушать", systemImage: "play.fill")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(theme.accentColor)
                    .foregroundStyle(theme.onAccentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                Label("Перемешать", systemImage: "shuffle")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(theme.isLightBackground ? Color.black.opacity(0.08) : Color.white.opacity(0.08))
                    .foregroundStyle(theme.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(14)
        .lplayCalmSurface(
            cornerRadius: CGFloat(theme.config.cardCornerRadius),
            fill: theme.isLightBackground ? theme.elevatedColor : LplayPalette.calmSurface,
            borderOpacity: theme.config.borderOpacity
        )
    }

    private func sliderRow(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        multiplier: Double = 1,
        unit: String,
        onCommit: @escaping (Double) -> Void
    ) -> some View {
        DeferredThemeSliderRow(
            title: title,
            value: value,
            range: range,
            multiplier: multiplier,
            unit: unit,
            accentColor: theme.accentColor,
            onCommit: onCommit
        )
    }

    private func moveTab(from index: Int, delta: Int) {
        let target = index + delta
        guard theme.config.tabOrder.indices.contains(index),
              theme.config.tabOrder.indices.contains(target) else { return }
        theme.triggerHaptic(.light)
        withAnimation(theme.springAnimation) {
            theme.config.tabOrder.swapAt(index, target)
        }
    }

    private func toggleTab(_ tab: AppTabID, enabled: Bool) {
        if enabled {
            if !theme.config.enabledTabs.contains(tab) {
                theme.config.enabledTabs.append(tab)
            }
        } else {
            guard theme.config.enabledTabs.count > 1 else {
                container.showToast("Должна оставаться хотя бы одна вкладка")
                return
            }
            var next = theme.config.enabledTabs
            next.removeAll { $0 == tab }
            if !next.contains(.listen) && !next.contains(.settings) {
                container.showToast("Оставьте «Слушать» или «Настройки» для доступа к настройкам")
                return
            }
            theme.config.enabledTabs = next
        }
    }

    private func moveHomeSection(from index: Int, delta: Int) {
        let target = index + delta
        guard theme.config.homeSectionsOrder.indices.contains(index),
              theme.config.homeSectionsOrder.indices.contains(target) else { return }
        theme.triggerHaptic(.light)
        withAnimation(theme.springAnimation) {
            theme.config.homeSectionsOrder.swapAt(index, target)
        }
    }
}

private struct DeferredThemeSliderRow: View {
    let title: String
    let range: ClosedRange<Double>
    let multiplier: Double
    let unit: String
    let accentColor: Color
    let committedValue: Double
    let onCommit: (Double) -> Void

    @State private var draftValue: Double

    init(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        multiplier: Double = 1,
        unit: String,
        accentColor: Color,
        onCommit: @escaping (Double) -> Void
    ) {
        self.title = title
        self.range = range
        self.multiplier = multiplier
        self.unit = unit
        self.accentColor = accentColor
        self.committedValue = value
        self.onCommit = onCommit
        self._draftValue = State(initialValue: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text("\(Int(round(draftValue * multiplier)))\(unit)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $draftValue, in: range) { editing in
                if !editing {
                    onCommit(draftValue)
                }
            }
            .tint(accentColor)
        }
        .onChange(of: committedValue) { _, newValue in
            draftValue = newValue
        }
    }
}

private struct DeferredThemeColorPicker: View {
    let title: String
    let committedHex: String
    let onCommit: (String) -> Void

    @State private var draftColor: Color
    @State private var commitTask: Task<Void, Never>?
    @State private var pendingHex: String?

    init(title: String, committedHex: String, onCommit: @escaping (String) -> Void) {
        self.title = title
        self.committedHex = committedHex
        self.onCommit = onCommit
        self._draftColor = State(initialValue: Color(hex: committedHex))
    }

    var body: some View {
        ColorPicker(title, selection: $draftColor, supportsOpacity: false)
            .onChange(of: draftColor) { _, newColor in
                let hex = newColor.toHexString()
                guard hex.uppercased() != committedHex.uppercased() else {
                    pendingHex = nil
                    commitTask?.cancel()
                    return
                }
                pendingHex = hex
                commitTask?.cancel()
                commitTask = Task {
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    guard !Task.isCancelled else { return }
                    pendingHex = nil
                    onCommit(hex)
                }
            }
            .onChange(of: committedHex) { _, newHex in
                if draftColor.toHexString().uppercased() != newHex.uppercased() {
                    draftColor = Color(hex: newHex)
                    pendingHex = nil
                }
            }
            .onDisappear {
                commitTask?.cancel()
                if let hex = pendingHex, hex.uppercased() != committedHex.uppercased() {
                    pendingHex = nil
                    onCommit(hex)
                }
            }
    }
}

private struct ThemeJSONImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var text: String
    let accentColor: Color
    let backgroundColor: Color
    let primaryTextColor: Color
    let secondaryTextColor: Color
    let onApply: (String) -> Bool

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundColor.ignoresSafeArea()

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Вставьте JSON конфигурации темы")
                            .font(.subheadline)
                            .foregroundStyle(secondaryTextColor)
                        Spacer()
                        Button {
                            if let pasted = UIPasteboard.general.string {
                                text = pasted
                            }
                        } label: {
                            Label("Вставить из буфера", systemImage: "doc.on.clipboard")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(accentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    TextEditor(text: $text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(primaryTextColor)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
                        )
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .padding(16)
            }
            .navigationTitle("Импорт темы из JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Применить") {
                        if onApply(text) {
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
