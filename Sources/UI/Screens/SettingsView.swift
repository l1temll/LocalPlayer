import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var effects: AudioEffectsEngine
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
    @State private var isProcessingBackup: Bool = false
    @State private var backupFileURL: URL?
    @State private var showRestoreImporter: Bool = false
    @State private var showResetConfirm: Bool = false
    @State private var showDeleteAllOfflineConfirm: Bool = false

    @State private var usedMusicBytes: Int64 = 0
    @State private var removableOfflineBytes: Int64 = 0
    @State private var usedArtworkBytes: Int64 = 0
    @State private var freeDeviceBytes: Int64 = 0

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var bundleID: String {
        Bundle.main.bundleIdentifier ?? "dev.localplayer.ios"
    }

    var body: some View {
        NavigationStack(path: path ?? $sheetPath) {
            Form {
                // Prominent Customization Entry
                Section("Внешний вид и интерфейс") {
                    Button {
                        showCustomizationSheet = true
                    } label: {
                        HStack(spacing: 14) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.accentColor)
                                .frame(width: 38, height: 38)
                                .overlay(Image(systemName: "paintbrush.pointed.fill").foregroundStyle(theme.onAccentColor))

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Конструктор интерфейса")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                Text("Цвета, Apple Music стиль, вкладки, плеер, обложки")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    Button {
                        showEqualizerSheet = true
                    } label: {
                        HStack(spacing: 14) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.accentColor.opacity(0.18))
                                .frame(width: 38, height: 38)
                                .overlay(Image(systemName: "slider.vertical.3").foregroundStyle(theme.accentColor))

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Эквалайзер и эффекты")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                Text(effects.config.preset.rawValue)
                                    .font(.caption)
                                    .foregroundStyle(theme.secondaryTextColor)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }

                    Toggle("Плавные переходы (Crossfade)", isOn: $player.crossfadeEnabled)

                    if player.crossfadeEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Длительность перехода")
                                Spacer()
                                Text("\(Int(player.crossfadeSeconds)) сек")
                                    .foregroundStyle(theme.accentColor)
                                    .monospacedDigit()
                            }
                            Slider(value: $player.crossfadeSeconds, in: 1...10, step: 1)
                                .tint(theme.accentColor)
                        }
                    }
                } header: {
                    Text("Звук и эффекты")
                }

                Section {
                    Picker("Качество скачивания", selection: $player.audioQualitySettings.downloadQuality) {
                        ForEach(AudioQualityTier.allCases) { tier in
                            Text(tier.rawValue).tag(tier)
                        }
                    }

                    Toggle("Отдельное качество для потока (без скачивания)", isOn: $player.audioQualitySettings.dependStreamQualityOnSettings)

                    if player.audioQualitySettings.dependStreamQualityOnSettings {
                        Picker("Качество онлайн-потока", selection: $player.audioQualitySettings.streamingMode) {
                            ForEach(StreamingQualityMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                    }
                } header: {
                    Text("Качество аудио")
                } footer: {
                    Text(player.audioQualitySettings.dependStreamQualityOnSettings
                         ? "Онлайн-поток использует выбранный режим независимо от качества скачивания в офлайн."
                         : "Онлайн-поток всегда играет в максимальном доступном качестве независимо от типа сети.")
                }

                Section("Загрузки и «Моя волна»") {
                    Toggle("Скачивать только по Wi-Fi", isOn: $downloads.wifiOnly)

                    Toggle("Качать при выключенном экране", isOn: $downloads.backgroundDownloadKeepAlive)

                    Stepper(value: $downloads.maxConcurrentDownloads, in: 1...4) {
                        HStack {
                            Text("Параллельных загрузок")
                            Spacer()
                            Text("\(downloads.maxConcurrentDownloads)")
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle("Автоматически скачивать избранное", isOn: $autoDownloadLiked)

                    Toggle("Подмешивать похожие треки из сети в волну", isOn: $player.mixOnlineRecommendations)
                }

                Section("Хранилище и целостность") {
                    NavigationLink(value: AppNavRoute.manageOffline) {
                        LabeledContent("Музыка офлайн", value: StorageManager.formatBytes(usedMusicBytes))
                    }
                    LabeledContent("Кэш обложек", value: StorageManager.formatBytes(usedArtworkBytes))
                    LabeledContent("Свободно на iPhone", value: StorageManager.formatBytes(freeDeviceBytes))

                    Button("Проверить целостность файлов") {
                        Task {
                            let liveIDs = await downloads.reconcileActiveBackgroundTasks()
                            let result = await Task.detached(priority: .utility) {
                                let fixedMissing = DatabaseManager.shared.verifyOfflineIntegrity(activeDownloadTrackIDs: liveIDs)
                                let fixedBroken = await DatabaseManager.shared.verifyOfflineAudioDecodability()
                                let cleaned = DatabaseManager.shared.cleanupOrphanedDiskFiles()
                                return (fixedMissing + fixedBroken, cleaned)
                            }.value
                            container.reloadLibrary()
                            if result.0 == 0 && result.1 == 0 {
                                container.showToast("Все файлы на месте и декодируются")
                            } else {
                                container.showToast("Исправлено: \(result.0), удалено лишних файлов: \(result.1)")
                            }
                            await refreshStorageMetrics()
                        }
                    }

                    Button("Очистить кэш обложек") {
                        StorageManager.shared.clearArtworkCache()
                        DatabaseManager.shared.clearAllArtworkPaths()
                        container.reloadLibrary()
                        container.showToast("Кэш обложек очищен")
                        Task { await refreshStorageMetrics() }
                    }

                    if container.tracks.contains(where: { $0.isAvailableOffline && $0.sourceID != "local" }) {
                        Button("Удалить всю загруженную музыку (\(StorageManager.formatBytes(removableOfflineBytes)))", role: .destructive) {
                            showDeleteAllOfflineConfirm = true
                        }
                    }
                }

                Section {
                    HStack {
                        Text("Регион YouTube (gl)")
                        Spacer()
                        TextField("US", text: $ytRegion)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .frame(width: 70)
                    }

                    SecureField("YouTube Cookie (опционально, хранится в Keychain)", text: $ytCookie)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField("YouTube PO Token (опционально, хранится в Keychain)", text: $ytPoToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button("Сохранить параметры YouTube") {
                        ProviderRegistry.shared.updateLocalYouTubeOverrides(
                            region: ytRegion,
                            cookie: ytCookie,
                            poToken: ytPoToken
                        )
                        container.showToast("Параметры YouTube сохранены")
                    }
                    .foregroundStyle(theme.accentColor)

                    TextField("URL JSON-конфига (GitHub Raw)", text: $remoteConfigURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    Button {
                        refreshConfig()
                    } label: {
                        HStack {
                            Text("Обновить версии клиентов с GitHub")
                            Spacer()
                            if isUpdatingConfig { ProgressView() }
                        }
                    }
                    .disabled(remoteConfigURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isUpdatingConfig)
                } header: {
                    Text("Настройки парсеров без пересборки")
                } footer: {
                    Text("Регион US рекомендуется для стабильного поиска в YouTube Music. По ссылке GitHub Raw можно обновлять версии клиентов в JSON без пересборки .ipa.")
                }

                Section {
                    SecureField("Spotify Client ID (опционально, Keychain)", text: $spClientID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField("Spotify Client Secret (опционально, Keychain)", text: $spClientSecret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField("Spotify sp_dc Cookie (опционально, Keychain)", text: $spDc)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button("Сохранить ключи Spotify") {
                        ProviderRegistry.shared.updateLocalSpotifyOverrides(
                            clientID: spClientID,
                            clientSecret: spClientSecret,
                            spDc: spDc
                        )
                        container.showToast("Параметры Spotify сохранены в Keychain")
                    }
                    .foregroundStyle(theme.accentColor)
                } header: {
                    Text("Импорт Spotify 400+ треков")
                } footer: {
                    Text("Опционально: публичные плейлисты до 2000 треков теперь загружаются автоматически и без ключей. Client ID + Secret (из developer.spotify.com) нужны только как резерв.")
                }

                Section {
                    if let url = backupFileURL {
                        ShareLink(item: url) {
                            Label("Поделиться резервной копией (JSON)", systemImage: "square.and.arrow.up")
                        }
                        Button("Обновить файл резервной копии") {
                            prepareBackup()
                        }
                        .disabled(isProcessingBackup)
                    } else {
                        Button {
                            prepareBackup()
                        } label: {
                            HStack {
                                Text("Подготовить экспорт медиатеки (JSON)")
                                Spacer()
                                if isProcessingBackup { ProgressView() }
                            }
                        }
                        .disabled(isProcessingBackup)
                    }

                    Button("Восстановить медиатеку из JSON") {
                        showRestoreImporter = true
                    }
                    .disabled(isProcessingBackup)

                    Button("Сбросить историю и «Мою волну»", role: .destructive) {
                        showResetConfirm = true
                    }
                } header: {
                    Text("Рекомендации и резервная копия")
                } footer: {
                    Text("JSON-копия сохраняет список треков, плейлисты и оценки, но не включает сами аудиофайлы и историю прослушиваний. Стриминговые треки (SC/YT) можно будет скачать заново, а локальные файлы необходимо хранить отдельно и при необходимости повторно импортировать.")
                }

                Section {
                    LabeledContent("Приложение", value: "lplay")
                    LabeledContent("Версия", value: appVersion)
                    LabeledContent("Bundle ID", value: bundleID)
                } header: {
                    Text("Приложение и обновления")
                } footer: {
                    Text("Устанавливайте новый .ipa поверх установленного приложения (не удаляя его), чтобы вся скачанная музыка, база и история сохранились.")
                }
            }
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, isPresentedAsSheet ? 20 : bottomScrollClearance, for: .scrollContent)
            .background(theme.backgroundColor)
            .navigationTitle("Настройки")
            .toolbar(theme.config.tabBarStyle == .floatingPill && !isPresentedAsSheet ? .hidden : .visible, for: .tabBar)
            .navigationDestination(for: AppNavRoute.self) { route in
                if case .manageOffline = route {
                    ManageOfflineView()
                }
            }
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
                        if case .success(let urls) = result, let url = urls.first {
                            restoreBackup(from: url)
                        }
                    }
            }
            .task {
                await refreshStorageMetrics()
            }
            .confirmationDialog(
                "Сбросить историю прослушиваний и все оценки?",
                isPresented: $showResetConfirm,
                titleVisibility: .visible
            ) {
                Button("Сбросить", role: .destructive) {
                    DatabaseManager.shared.resetRecommendations()
                    container.reloadLibrary()
                    container.showToast("История рекомендаций сброшена")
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
                        await refreshStorageMetrics()
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Освободится \(StorageManager.formatBytes(removableOfflineBytes)). Треки останутся в плейлистах и избранном; локально импортированные файлы не будут удалены.")
            }
        }
    }

    @MainActor
    private func refreshStorageMetrics() async {
        let metrics = await Task.detached(priority: .utility) { () -> (Int64, Int64, Int64, Int64) in
            let dirMusic = StorageManager.shared.totalMusicBytes()
            let hlsMusic = DatabaseManager.shared.totalHLSBytes()
            let art = StorageManager.shared.totalArtworkBytes()
            let free = StorageManager.shared.availableDeviceBytes()
            let streamBytes = DatabaseManager.shared.fetchAllTracks()
                .filter { $0.isAvailableOffline && $0.sourceID != "local" }
                .reduce(Int64(0)) { $0 + DownloadManager.diskBytesForTrack($1) }
            return (dirMusic + hlsMusic, art, free, streamBytes)
        }.value
        usedMusicBytes = metrics.0
        usedArtworkBytes = metrics.1
        freeDeviceBytes = metrics.2
        removableOfflineBytes = metrics.3
    }

    private func refreshConfig() {
        let trimmed = remoteConfigURL.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed, forKey: "lp_remote_config_url")
        isUpdatingConfig = true
        Task {
            do {
                _ = try await ProviderRegistry.shared.refreshRemoteConfig(from: trimmed)
                await MainActor.run {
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
