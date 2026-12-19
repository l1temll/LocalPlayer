import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    var path: Binding<NavigationPath>? = nil
    var isPresentedAsSheet: Bool = false

    @State private var sheetPath = NavigationPath()

    @State private var showCustomizationSheet: Bool = false
    @State private var showEqualizerSheet: Bool = false
    @AppStorage("lp_auto_download_liked") private var autoDownloadLiked: Bool = false

    @State private var remoteConfigURL: String = UserDefaults.standard.string(forKey: "lp_remote_config_url") ?? ""
    @State private var ytRegion: String = ProviderRegistry.shared.remoteConfig.youtubeRegion ?? "US"
    @State private var ytCookie: String = ProviderRegistry.shared.remoteConfig.youtubeCookie ?? ""
    @State private var ytPoToken: String = ProviderRegistry.shared.remoteConfig.youtubePoToken ?? ""
    @State private var spClientID: String = ProviderRegistry.shared.remoteConfig.spotifyClientID ?? ""
    @State private var spClientSecret: String = ProviderRegistry.shared.remoteConfig.spotifyClientSecret ?? ""
    @State private var spDc: String = ProviderRegistry.shared.remoteConfig.spotifySpDc ?? ""

    @State private var isUpdatingConfig: Bool = false
    @State private var isCheckingIntegrity: Bool = false
    @State private var isClearingArtwork: Bool = false
    @State private var isProcessingBackup: Bool = false
    @State private var backupFileURL: URL?
    @State private var showRestoreImporter: Bool = false
    @State private var showResetConfirm: Bool = false
    @State private var showDeleteAllOfflineConfirm: Bool = false

    private var usedMusicBytes: Int64 { container.cachedUsedMusicBytes }
    private var removableOfflineBytes: Int64 { container.cachedRemovableOfflineBytes }
    private var usedArtworkBytes: Int64 { container.cachedUsedArtworkBytes }
    private var freeDeviceBytes: Int64 { container.cachedFreeDeviceBytes }

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var bundleID: String {
        Bundle.main.bundleIdentifier ?? "com.litel.localplayer"
    }

    var body: some View {
        NavigationStack(path: path ?? $sheetPath) {
            ZStack {
                AppAmbientBackdrop(intensity: 1.0)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        // 1. Внешний вид и интерфейс
                        settingsSection(title: "Внешний вид и интерфейс") {
                            Button {
                                showCustomizationSheet = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "paintbrush.pointed.fill")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(theme.accentColor)
                                        .frame(width: 30, height: 30)
                                        .background(theme.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Конструктор интерфейса")
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(LplayPalette.primaryText)
                                        Text("Цвета, Apple Music стиль, вкладки, плеер, обложки")
                                            .font(.caption)
                                            .foregroundStyle(LplayPalette.secondaryText)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(LplayPalette.secondaryText.opacity(0.65))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.pressScale)
                        }

                        // 2. Звук и эффекты
                        settingsSection(title: "Звук и эффекты") {
                            Button {
                                showEqualizerSheet = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "slider.vertical.3")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(theme.accentColor)
                                        .frame(width: 30, height: 30)
                                        .background(theme.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Эквалайзер и эффекты")
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(LplayPalette.primaryText)
                                        EqualizerPresetLabel()
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(LplayPalette.secondaryText.opacity(0.65))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.pressScale)

                            settingsDivider

                            Toggle("Нормализация громкости", isOn: $player.soundCheckEnabled)
                                .font(.system(size: 15.5, weight: .regular))
                                .foregroundStyle(LplayPalette.primaryText)
                                .tint(theme.accentColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)

                            settingsDivider

                            Toggle("Плавные переходы (Crossfade)", isOn: $player.crossfadeEnabled)
                                .font(.system(size: 15.5, weight: .regular))
                                .foregroundStyle(LplayPalette.primaryText)
                                .tint(theme.accentColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)

                            if player.crossfadeEnabled {
                                settingsDivider

                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text("Длительность перехода")
                                            .font(.system(size: 15.5, weight: .regular))
                                            .foregroundStyle(LplayPalette.primaryText)
                                        Spacer()
                                        Text("\(Int(player.crossfadeSeconds)) сек")
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(theme.accentColor)
                                            .monospacedDigit()
                                    }
                                    Slider(value: $player.crossfadeSeconds, in: 1...10, step: 1) { editing in
                                        if editing {
                                            container.suppressTabSwipeBriefly(duration: 0.6)
                                        }
                                    }
                                    .tint(theme.accentColor)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                            }
                        }

                        // 3. Качество аудио
                        settingsSection(
                            title: "Качество аудио",
                            footer: player.audioQualitySettings.dependStreamQualityOnSettings
                                ? "Онлайн-поток использует выбранный режим независимо от качества скачивания в офлайн."
                                : "Онлайн-поток всегда играет в максимальном доступном качестве независимо от типа сети."
                        ) {
                            HStack {
                                Text("Качество скачивания")
                                    .font(.system(size: 15.5, weight: .regular))
                                    .foregroundStyle(LplayPalette.primaryText)
                                Spacer()
                                Picker("Качество скачивания", selection: $player.audioQualitySettings.downloadQuality) {
                                    ForEach(AudioQualityTier.allCases) { tier in
                                        Text(tier.rawValue).tag(tier)
                                    }
                                }
                                .labelsHidden()
                                .tint(LplayPalette.secondaryText)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)

                            settingsDivider

                            Toggle("Отдельное качество для потока (без скачивания)", isOn: $player.audioQualitySettings.dependStreamQualityOnSettings)
                                .font(.system(size: 15.5, weight: .regular))
                                .foregroundStyle(LplayPalette.primaryText)
                                .tint(theme.accentColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)

                            if player.audioQualitySettings.dependStreamQualityOnSettings {
                                settingsDivider

                                HStack {
                                    Text("Качество онлайн-потока")
                                        .font(.system(size: 15.5, weight: .regular))
                                        .foregroundStyle(LplayPalette.primaryText)
                                    Spacer()
                                    Picker("Качество онлайн-потока", selection: $player.audioQualitySettings.streamingMode) {
                                        ForEach(StreamingQualityMode.allCases) { mode in
                                            Text(mode.rawValue).tag(mode)
                                        }
                                    }
                                    .labelsHidden()
                                    .tint(LplayPalette.secondaryText)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                            }
                        }

                        // 4. Загрузки и «Моя волна»
                        settingsSection(title: "Загрузки и «Моя волна»") {
                            Toggle("Скачивать только по Wi-Fi", isOn: $downloads.wifiOnly)
                                .font(.system(size: 15.5, weight: .regular))
                                .foregroundStyle(LplayPalette.primaryText)
                                .tint(theme.accentColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)

                            settingsDivider

                            Toggle("Качать при выключенном экране", isOn: $downloads.backgroundDownloadKeepAlive)
                                .font(.system(size: 15.5, weight: .regular))
                                .foregroundStyle(LplayPalette.primaryText)
                                .tint(theme.accentColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)

                            settingsDivider

                            Stepper(value: $downloads.maxConcurrentDownloads, in: 1...4) {
                                HStack {
                                    Text("Параллельных загрузок")
                                        .font(.system(size: 15.5, weight: .regular))
                                        .foregroundStyle(LplayPalette.primaryText)
                                    Spacer()
                                    Text("\(downloads.maxConcurrentDownloads)")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(LplayPalette.secondaryText)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)

                            settingsDivider

                            Toggle("Автоматически скачивать избранное", isOn: $autoDownloadLiked)
                                .font(.system(size: 15.5, weight: .regular))
                                .foregroundStyle(LplayPalette.primaryText)
                                .tint(theme.accentColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)

                            settingsDivider

                            Toggle("Подмешивать похожие треки из сети в волну", isOn: $player.mixOnlineRecommendations)
                                .font(.system(size: 15.5, weight: .regular))
                                .foregroundStyle(LplayPalette.primaryText)
                                .tint(theme.accentColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)

                            settingsDivider

                            AutoOfflineToggleRow(accentColor: theme.accentColor)
                        }

                        // 5. Хранилище и целостность
                        settingsSection(title: "Хранилище и целостность") {
                            NavigationLink(value: AppNavRoute.manageOffline) {
                                HStack {
                                    Text("Музыка офлайн")
                                        .font(.system(size: 15.5, weight: .regular))
                                        .foregroundStyle(LplayPalette.primaryText)
                                    Spacer()
                                    Text(StorageManager.formatBytes(usedMusicBytes))
                                        .font(.system(size: 14))
                                        .foregroundStyle(LplayPalette.secondaryText)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(LplayPalette.secondaryText.opacity(0.65))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            settingsDivider

                            settingsLabeledRow("Кэш обложек", value: StorageManager.formatBytes(usedArtworkBytes))

                            settingsDivider

                            settingsLabeledRow("Свободно на iPhone", value: StorageManager.formatBytes(freeDeviceBytes))

                            settingsDivider

                            Button {
                                guard !isCheckingIntegrity else { return }
                                isCheckingIntegrity = true
                                Task {
                                    let liveIDs = await downloads.reconcileActiveBackgroundTasks()
                                    let result = await Task.detached(priority: .utility) {
                                        let fixedMissing = DatabaseManager.shared.verifyOfflineIntegrity(activeDownloadTrackIDs: liveIDs)
                                        let fixedBroken = await DatabaseManager.shared.verifyOfflineAudioDecodability()
                                        let cleaned = DatabaseManager.shared.cleanupOrphanedDiskFiles()
                                        return (fixedMissing + fixedBroken, cleaned)
                                    }.value
                                    isCheckingIntegrity = false
                                    container.reloadLibrary()
                                    if result.0 == 0 && result.1 == 0 {
                                        container.showToast("Все файлы на месте и декодируются")
                                    } else {
                                        container.showToast("Исправлено: \(result.0), удалено лишних файлов: \(result.1)")
                                    }
                                    container.refreshStorageMetrics(force: true)
                                }
                            } label: {
                                HStack {
                                    Text("Проверить целостность файлов")
                                        .font(.system(size: 15.5, weight: .medium))
                                        .foregroundStyle(theme.accentColor)
                                    Spacer()
                                    if isCheckingIntegrity {
                                        ProgressView()
                                            .tint(theme.accentColor)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isCheckingIntegrity)

                            settingsDivider

                            Button {
                                guard !isClearingArtwork else { return }
                                isClearingArtwork = true
                                Task.detached(priority: .utility) {
                                    let preserved = DatabaseManager.shared.fetchLocalOrUnrecoverableArtworkFilenames()
                                    StorageManager.shared.clearArtworkCache(preserving: preserved)
                                    DatabaseManager.shared.clearAllArtworkPaths()
                                    await MainActor.run {
                                        isClearingArtwork = false
                                        container.reloadLibrary()
                                        container.showToast("Кэш обложек очищен")
                                        container.refreshStorageMetrics(force: true)
                                    }
                                }
                            } label: {
                                HStack {
                                    Text("Очистить кэш обложек")
                                        .font(.system(size: 15.5, weight: .regular))
                                        .foregroundStyle(LplayPalette.primaryText)
                                    Spacer()
                                    if isClearingArtwork {
                                        ProgressView()
                                            .tint(theme.primaryTextColor)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isClearingArtwork)

                            if container.downloadHasRemovableOffline {
                                settingsDivider

                                Button(role: .destructive) {
                                    showDeleteAllOfflineConfirm = true
                                } label: {
                                    Text("Удалить всю загруженную музыку (\(StorageManager.formatBytes(removableOfflineBytes)))")
                                        .font(.system(size: 15.5, weight: .medium))
                                        .foregroundStyle(theme.dangerColor)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 13)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        // 6. Настройки парсеров без пересборки
                        settingsSection(
                            title: "Настройки парсеров без пересборки",
                            footer: "Регион US рекомендуется для стабильного поиска в YouTube Music. По ссылке GitHub Raw можно обновлять версии клиентов в JSON без пересборки .ipa."
                        ) {
                            HStack {
                                Text("Регион YouTube (gl)")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(theme.primaryTextColor)
                                Spacer()
                                TextField("US", text: $ytRegion)
                                    .multilineTextAlignment(.trailing)
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                                    .frame(width: 70)
                                    .foregroundStyle(theme.primaryTextColor)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)

                            settingsDivider

                            SecureField("YouTube Cookie (опционально, хранится в Keychain)", text: $ytCookie)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 15))
                                .foregroundStyle(theme.primaryTextColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                            settingsDivider

                            SecureField("YouTube PO Token (опционально, хранится в Keychain)", text: $ytPoToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 15))
                                .foregroundStyle(theme.primaryTextColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                            settingsDivider

                            Button {
                                ProviderRegistry.shared.updateLocalYouTubeOverrides(
                                    region: ytRegion,
                                    cookie: ytCookie,
                                    poToken: ytPoToken
                                )
                                container.showToast("Параметры YouTube сохранены")
                            } label: {
                                Text("Сохранить параметры YouTube")
                                    .font(.system(size: 15.5, weight: .medium))
                                    .foregroundStyle(theme.accentColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            settingsDivider

                            TextField("URL JSON-конфига (GitHub Raw)", text: $remoteConfigURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .font(.system(size: 15))
                                .foregroundStyle(theme.primaryTextColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                            settingsDivider

                            Button {
                                refreshConfig()
                            } label: {
                                HStack {
                                    Text("Обновить версии клиентов с GitHub")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(theme.primaryTextColor)
                                    Spacer()
                                    if isUpdatingConfig { ProgressView().tint(theme.primaryTextColor) }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(remoteConfigURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isUpdatingConfig)
                        }

                        // 7. Импорт Spotify 400+ треков
                        settingsSection(
                            title: "Импорт Spotify 400+ треков",
                            footer: "Опционально: публичные плейлисты до 2000 треков теперь загружаются автоматически и без ключей. Client ID + Secret (из developer.spotify.com) нужны только как резерв."
                        ) {
                            SecureField("Spotify Client ID (опционально, Keychain)", text: $spClientID)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 15))
                                .foregroundStyle(theme.primaryTextColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                            settingsDivider

                            SecureField("Spotify Client Secret (опционально, Keychain)", text: $spClientSecret)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 15))
                                .foregroundStyle(theme.primaryTextColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                            settingsDivider

                            SecureField("Spotify sp_dc Cookie (опционально, Keychain)", text: $spDc)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 15))
                                .foregroundStyle(theme.primaryTextColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                            settingsDivider

                            Button {
                                ProviderRegistry.shared.updateLocalSpotifyOverrides(
                                    clientID: spClientID,
                                    clientSecret: spClientSecret,
                                    spDc: spDc
                                )
                                container.showToast("Параметры Spotify сохранены в Keychain")
                            } label: {
                                Text("Сохранить ключи Spotify")
                                    .font(.system(size: 15.5, weight: .medium))
                                    .foregroundStyle(theme.accentColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        // 8. Рекомендации и резервная копия
                        settingsSection(
                            title: "Рекомендации и резервная копия",
                            footer: "JSON-копия сохраняет список треков, плейлисты, оценки, историю прослушиваний, подписки и профили артистов, а также список ненайденных треков, но не включает сами аудиофайлы. Стриминговые треки (SC/YT) можно будет скачать заново, а локальные файлы необходимо хранить отдельно и при необходимости повторно импортировать."
                        ) {
                            if let url = backupFileURL {
                                ShareLink(item: url) {
                                    Label("Поделиться резервной копией (JSON)", systemImage: "square.and.arrow.up")
                                        .font(.system(size: 15.5, weight: .medium))
                                        .foregroundStyle(theme.accentColor)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 13)
                                        .contentShape(Rectangle())
                                }
                                .disabled(isProcessingBackup)
                                .opacity(isProcessingBackup ? 0.5 : 1)

                                settingsDivider

                                Button {
                                    prepareBackup()
                                } label: {
                                    HStack {
                                        Text("Обновить файл резервной копии")
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(theme.primaryTextColor)
                                        Spacer()
                                        if isProcessingBackup { ProgressView().tint(theme.primaryTextColor) }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(isProcessingBackup)
                            } else {
                                Button {
                                    prepareBackup()
                                } label: {
                                    HStack {
                                        Text("Подготовить экспорт медиатеки (JSON)")
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(theme.primaryTextColor)
                                        Spacer()
                                        if isProcessingBackup { ProgressView().tint(theme.primaryTextColor) }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(isProcessingBackup)
                            }

                            settingsDivider

                            Button {
                                showRestoreImporter = true
                            } label: {
                                Text("Восстановить медиатеку из JSON")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(theme.primaryTextColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isProcessingBackup)

                            settingsDivider

                            Button(role: .destructive) {
                                showResetConfirm = true
                            } label: {
                                Text("Сбросить историю и «Мою волну»")
                                    .font(.system(size: 15.5, weight: .medium))
                                    .foregroundStyle(theme.dangerColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        // 9. Приложение и обновления
                        settingsSection(
                            title: "Приложение и обновления",
                            footer: "Устанавливайте новый .ipa поверх установленного приложения (не удаляя его), чтобы вся скачанная музыка, база и история сохранились."
                        ) {
                            settingsLabeledRow("Приложение", value: "lplay")
                            settingsDivider
                            settingsLabeledRow("Версия", value: appVersion)
                            settingsDivider
                            settingsLabeledRow("Bundle ID", value: bundleID)
                        }

                        if !isPresentedAsSheet {
                            Color.clear
                                .frame(height: bottomScrollClearance > 0 ? 12 : (player.currentTrack != nil ? 76 : 24))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 12)
                }
                .contentMargins(.bottom, isPresentedAsSheet ? 20 : (bottomScrollClearance > 0 ? bottomScrollClearance : nil), for: .scrollContent)
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .withAppNavDestinations()
            .toolbar {
                if isPresentedAsSheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Готово") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
            }
            .sheet(isPresented: $showCustomizationSheet) {
                CustomizationView()
                    .environmentObject(container)
                    .environmentObject(theme)
            }
            .sheet(isPresented: $showEqualizerSheet) {
                EqualizerSheet()
                    .environmentObject(player)
                    .environmentObject(AudioEffectsEngine.shared)
                    .environmentObject(theme)
            }
            .background {
                Color.clear
                    .fileImporter(
                        isPresented: $showRestoreImporter,
                        allowedContentTypes: [.json],
                        allowsMultipleSelection: false
                    ) { result in
                        switch result {
                        case .success(let urls):
                            if let url = urls.first {
                                restoreBackup(from: url)
                            }
                        case .failure(let error):
                            container.showToast("Ошибка выбора файла: \(error.localizedDescription)")
                        }
                    }
            }
            .onAppear {
                container.refreshStorageMetrics(force: false)
            }
            .onChange(of: container.offlineTracksCount) { _, _ in
                container.refreshStorageMetrics(force: false)
            }
            .confirmationDialog(
                "Сбросить историю прослушиваний и все оценки?",
                isPresented: $showResetConfirm,
                titleVisibility: .visible
            ) {
                Button("Сбросить", role: .destructive) {
                    Task.detached(priority: .utility) {
                        DatabaseManager.shared.resetRecommendations()
                        await MainActor.run {
                            container.reloadLibrary()
                            container.showToast("История рекомендаций сброшена")
                        }
                    }
                }
                Button("Отмена", role: .cancel) {}
            }
            .confirmationDialog(
                "Удалить всю загруженную музыку?",
                isPresented: $showDeleteAllOfflineConfirm,
                titleVisibility: .visible
            ) {
                Button("Удалить (\(StorageManager.formatBytes(removableOfflineBytes)))", role: .destructive) {
                    Task {
                        let res = await downloads.removeAllOfflineCopies()
                        container.showToast("Удалено загрузок: \(res.count) (освобождено \(StorageManager.formatBytes(res.freedBytes)))")
                        container.refreshStorageMetrics(force: true)
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Освободится \(StorageManager.formatBytes(removableOfflineBytes)). Треки останутся в плейлистах и избранном; локально импортированные файлы не будут удалены.")
            }
        }
    }

    private func settingsSection<Content: View>(
        title: String,
        footer: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased())
                .font(.system(size: 12, weight: .medium))
                .tracking(0.6)
                .foregroundStyle(LplayPalette.secondaryText)
                .padding(.horizontal, 8)

            VStack(spacing: 0) {
                content()
            }
            .lplayCalmSurface(cornerRadius: 16)

            if let footer {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(LplayPalette.secondaryText.opacity(0.85))
                    .padding(.horizontal, 8)
            }
        }
    }

    private var settingsDivider: some View {
        Rectangle()
            .fill(LplayPalette.separator)
            .frame(height: 0.5)
            .padding(.leading, 16)
    }

    private func settingsLabeledRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 15.5, weight: .regular))
                .foregroundStyle(LplayPalette.primaryText)
            Spacer()
            Text(value)
                .font(.system(size: 14))
                .foregroundStyle(LplayPalette.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private func refreshConfig() {
        let trimmed = remoteConfigURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            container.showToast("Введите корректный http(s) URL")
            return
        }
        UserDefaults.standard.set(trimmed, forKey: "lp_remote_config_url")
        isUpdatingConfig = true
        Task {
            do {
                _ = try await ProviderRegistry.shared.refreshRemoteConfig(from: trimmed)
                await MainActor.run {
                    let updated = ProviderRegistry.shared.remoteConfig
                    ytRegion = updated.youtubeRegion ?? "US"
                    ytCookie = updated.youtubeCookie ?? ""
                    ytPoToken = updated.youtubePoToken ?? ""
                    spClientID = updated.spotifyClientID ?? ""
                    spClientSecret = updated.spotifyClientSecret ?? ""
                    spDc = updated.spotifySpDc ?? ""
                    isUpdatingConfig = false
                    container.showToast("Конфиг парсеров обновлён")
                }
            } catch {
                await MainActor.run {
                    isUpdatingConfig = false
                    container.showToast("Ошибка: \(error.localizedDescription)")
                }
            }
        }
    }

    private func prepareBackup() {
        isProcessingBackup = true
        Task {
            let result: URL? = await Task.detached(priority: .userInitiated) {
                guard let data = DatabaseManager.shared.exportBackupJSON() else { return nil }
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("LocalPlayer-Backup.json")
                do {
                    try data.write(to: tempURL, options: .atomic)
                    return tempURL
                } catch {
                    return nil
                }
            }.value

            await MainActor.run {
                isProcessingBackup = false
                if let url = result {
                    backupFileURL = url
                    container.showToast("Резервная копия готова")
                } else {
                    container.showToast("Не удалось создать бэкап")
                }
            }
        }
    }

    private func restoreBackup(from url: URL) {
        isProcessingBackup = true
        Task {
            let outcome: Result<(tracks: Int, playlists: Int), Error> = await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    let data = try Data(contentsOf: url)
                    let restored = try DatabaseManager.shared.importBackupJSON(data)
                    return .success(restored)
                } catch {
                    return .failure(error)
                }
            }.value

            await MainActor.run {
                isProcessingBackup = false
                switch outcome {
                case .success(let restored):
                    container.reloadLibrary()
                    backupFileURL = nil
                    container.showToast("Восстановлено: \(restored.tracks) треков, \(restored.playlists) плейлистов")
                case .failure(let error):
                    container.showToast("Ошибка чтения бэкапа: \(error.localizedDescription)")
                }
            }
        }
    }
}

private struct EqualizerPresetLabel: View {
    @EnvironmentObject private var effects: AudioEffectsEngine

    var body: some View {
        Text(effects.config.preset.rawValue)
            .font(.caption)
            .foregroundStyle(LplayPalette.secondaryText)
    }
}

private struct AutoOfflineToggleRow: View {
    @ObservedObject private var networkQuality = NetworkQualityMonitor.shared
    let accentColor: Color

    var body: some View {
        Toggle("Авто-офлайн при EDGE и слабой сети", isOn: $networkQuality.autoOfflineOnPoorNetwork)
            .font(.system(size: 15.5, weight: .regular))
            .foregroundStyle(LplayPalette.primaryText)
            .tint(accentColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
    }
}
