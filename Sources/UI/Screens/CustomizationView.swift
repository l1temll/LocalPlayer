import SwiftUI
import UIKit

struct CustomizationView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    @State private var showImportAlert = false
    @State private var importJSONText = ""

    private let accentSwatches: [(name: String, hex: String)] = [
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

    private let backgroundSwatches: [(name: String, hex: String)] = [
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
                                    ForEach(accentSwatches, id: \.hex) { item in
                                        let selected = theme.config.accentHex.uppercased() == item.hex.uppercased()
                                        Button {
                                            theme.triggerHaptic(.light)
                                            theme.config.accentHex = item.hex
                                        } label: {
                                            Circle()
                                                .fill(Color(hex: item.hex))
                                                .frame(width: 30, height: 30)
                                                .overlay(
                                                    Circle()
                                                        .stroke(Color.white, lineWidth: selected ? 2.5 : 0)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }

                        ColorPicker("Свой акцентный цвет", selection: Binding(
                            get: { theme.accentColor },
                            set: { theme.config.accentHex = $0.toHexString() }
                        ), supportsOpacity: false)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Фон приложения")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                ForEach(backgroundSwatches, id: \.hex) { bg in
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
                                                    theme.config.backgroundHex.uppercased() == bg.hex.uppercased() ? theme.accentColor : Color.white.opacity(0.2),
                                                    lineWidth: 1.2
                                                )
                                            )
                                            .foregroundStyle(.white)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        ColorPicker("Свой цвет фона", selection: Binding(
                            get: { theme.backgroundColor },
                            set: { theme.config.backgroundHex = $0.toHexString() }
                        ), supportsOpacity: false)

                        ColorPicker("Цвет карточек и кнопок", selection: Binding(
                            get: { theme.elevatedColor },
                            set: { theme.config.elevatedHex = $0.toHexString() }
                        ), supportsOpacity: false)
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
                            value: $theme.config.cardCornerRadius,
                            range: 4...28,
                            unit: "pt"
                        )

                        sliderRow(
                            title: "Яркость обводки",
                            value: $theme.config.borderOpacity,
                            range: 0...0.35,
                            multiplier: 100,
                            unit: "%"
                        )

                        Picker("Шрифт интерфейса", selection: $theme.config.fontDesign) {
                            ForEach(AppFontDesign.allCases) { font in
                                Text(font.rawValue).tag(font)
                            }
                        }

                        Toggle("Вибрация (Haptics) при нажатиях", isOn: $theme.config.hapticsEnabled)

                        sliderRow(
                            title: "Скорость пружинных анимаций",
                            value: $theme.config.springResponse,
                            range: 0.20...0.60,
                            multiplier: 100,
                            unit: "%"
                        )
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
                        Text("Меняйте порядок вкладок стрелками или скрывайте лишние. В «Настройки» всегда можно попасть через иконку профиля в шапке «Слушать».")
                    }

                    // 5. Home Screen ("Слушать") Constructor
                    Section("Конструктор экрана «Слушать»") {
                        sliderRow(
                            title: "Размер квадратных обложек",
                            value: $theme.config.carouselCardSize,
                            range: 115...180,
                            unit: "pt"
                        )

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
                            value: $theme.config.trackArtworkRadius,
                            range: 0...25,
                            unit: "pt"
                        )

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
                                ColorPicker("Цвет свечения и акцента", selection: Binding(
                                    get: { theme.accentColor },
                                    set: { theme.config.accentHex = $0.toHexString() }
                                ), supportsOpacity: false)
                            } else if theme.config.nowPlayingGlowMode == .customColor {
                                ColorPicker("Свой цвет свечения", selection: Binding(
                                    get: { Color(hex: theme.config.nowPlayingCustomGlowHex) },
                                    set: { theme.config.nowPlayingCustomGlowHex = $0.toHexString() }
                                ), supportsOpacity: false)
                            }

                            sliderRow(
                                title: "Яркость свечения",
                                value: $theme.config.nowPlayingGlowIntensity,
                                range: 0.2...1.8,
                                multiplier: 100,
                                unit: "%"
                            )

                            sliderRow(
                                title: "Размах ореола",
                                value: $theme.config.nowPlayingGlowSpread,
                                range: 0.5...1.6,
                                multiplier: 100,
                                unit: "%"
                            )
                        }

                        if (theme.config.nowPlayingShowGlow && theme.config.nowPlayingPulseToBeat) || theme.config.nowPlayingCoverBorderEqualizer {
                            sliderRow(
                                title: "Чувствительность пульсации",
                                value: $theme.config.nowPlayingPulseSensitivity,
                                range: 0.3...2.0,
                                multiplier: 100,
                                unit: "%"
                            )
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
                            value: $theme.config.nowPlayingArtworkRadius,
                            range: 0...36,
                            unit: "pt"
                        )

                        Toggle("Сжимать обложку на паузе (Apple Music)", isOn: $theme.config.animateArtworkScaleOnPause)
                        Toggle("Ползунок громкости", isOn: $theme.config.showVolumeSlider)
                        Toggle("Кнопки «Избранное» и «Меньше такого»", isOn: $theme.config.showFeedbackButtons)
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
                            showImportAlert = true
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
            .alert("Импорт темы из JSON", isPresented: $showImportAlert) {
                TextField("Вставьте JSON...", text: $importJSONText)
                Button("Применить") {
                    if theme.importJSON(importJSONText) {
                        container.showToast("Тема успешно применена")
                    } else {
                        container.showToast("Некорректный JSON темы")
                    }
                }
                Button("Отмена", role: .cancel) {}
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
                    .background(Color.white.opacity(0.08))
                    .foregroundStyle(theme.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(14)
        .adaptiveCard()
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, multiplier: Double = 1, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text("\(Int(round(value.wrappedValue * multiplier)))\(unit)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .tint(theme.accentColor)
        }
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
        } else if theme.config.enabledTabs.count > 1 {
            theme.config.enabledTabs.removeAll { $0 == tab }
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
