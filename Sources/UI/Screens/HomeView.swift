import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var network: NetworkMonitor
    @EnvironmentObject private var theme: ThemeManager

    @State private var showAudioImporter = false
    @State private var showFolderImporter = false
    @State private var showSettingsSheet = false

    private var audioOnlyTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff, .mpeg4Movie]
        for ext in ["flac", "alac", "caf", "aac", "aif"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 26) {
                        ForEach(theme.visibleHomeSections) { section in
                            sectionView(for: section)
                        }

                        if container.tracks.isEmpty {
                            emptyOnboardingCard
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                    .padding(.bottom, 20)
                }
            }
            .navigationTitle("Слушать")
            .navigationBarTitleDisplayMode(.large)
            .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            container.isShowingCustomization = true
                        } label: {
                            Image(systemName: "paintbrush.pointed.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(theme.accentColor)
                                .frame(width: 32, height: 32)
                                .background(theme.elevatedColor, in: Circle())
                        }

                        Button {
                            if theme.visibleTabs.contains(.settings) {
                                container.selectedTab = .settings
                            } else {
                                showSettingsSheet = true
                            }
                        } label: {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(theme.accentColor)
                        }
                    }
                }
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(isPresentedAsSheet: true)
                    .environmentObject(container)
                    .environmentObject(player)
                    .environmentObject(container.downloads)
                    .environmentObject(theme)
            }
            .background {
                Color.clear
                    .fileImporter(
                        isPresented: $showAudioImporter,
                        allowedContentTypes: audioOnlyTypes,
                        allowsMultipleSelection: true
                    ) { result in
                        if case .success(let urls) = result {
                            Task { await container.importLocalFiles(urls) }
                        }
                    }
                Color.clear
                    .fileImporter(
                        isPresented: $showFolderImporter,
                        allowedContentTypes: [.folder],
                        allowsMultipleSelection: true
                    ) { result in
                        if case .success(let urls) = result {
                            Task { await container.importLocalFiles(urls) }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func sectionView(for section: HomeSectionID) -> some View {
        switch section {
        case .statusPill:
            if !network.isConnected || container.pendingDownloadsCount > 0 {
                statusPill
            }
        case .topPicks:
            topPicksSection
        case .quickImport:
            quickActionsRow
        case .recentlyPlayed:
            if !container.recentlyPlayed.isEmpty {
                recentlyPlayedSection
            }
        case .waveModes:
            waveModesSection
        case .playlists:
            if !container.playlists.isEmpty {
                playlistsPreviewSection
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(network.isConnected ? theme.accentColor : .orange)
                .frame(width: 7, height: 7)

            Text(network.isConnected
                 ? "Загружается треков: \(container.pendingDownloadsCount)"
                 : "Офлайн • доступно \(container.offlineTracksCount)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))

            Spacer()

            if container.pendingDownloadsCount > 0 {
                Button {
                    withAnimation(theme.springAnimation) {
                        container.selectedTab = .downloads
                    }
                } label: {
                    Text("Открыть")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(theme.accentColor)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .adaptiveCard(radius: 12)
    }

    private var topPicksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Топ-подборки для вас")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.white)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    Button {
                        container.startWave(mode: .myWave)
                    } label: {
                        editorialCard(
                            eyebrow: "ПЕРСОНАЛЬНАЯ СТАНЦИЯ",
                            title: "Моя волна",
                            subtitle: container.tracks.isEmpty
                                ? "Добавьте треки для запуска"
                                : "Бесконечный поток под ваш вкус",
                            colors: [theme.accentColor, Color(red: 0.36, green: 0.06, blue: 0.16), Color(red: 0.08, green: 0.07, blue: 0.10)],
                            icon: (player.activeWaveMode == .myWave && player.isPlaying) ? "waveform" : "infinity"
                        )
                    }
                    .buttonStyle(.pressScale)

                    Button {
                        if container.likedTracks.isEmpty {
                            container.startWave(mode: .myWave)
                        } else {
                            player.playQueue(container.likedTracks.shuffled(), startIndex: 0)
                        }
                    } label: {
                        editorialCard(
                            eyebrow: "ИЗБРАННОЕ",
                            title: "Любимый микс",
                            subtitle: container.likedTracks.isEmpty
                                ? "Отмечайте любимые треки звёздочкой"
                                : "\(container.likedTracks.count) любимых треков",
                            colors: [Color(red: 0.88, green: 0.22, blue: 0.38), Color(red: 0.28, green: 0.08, blue: 0.22), Color(red: 0.08, green: 0.07, blue: 0.11)],
                            icon: "star.fill"
                        )
                    }
                    .buttonStyle(.pressScale)

                    Button {
                        container.startWave(mode: .forgotten)
                    } label: {
                        editorialCard(
                            eyebrow: "НОСТАЛЬГИЯ",
                            title: "Забытое",
                            subtitle: "Давно не звучавшие любимые треки",
                            colors: [Color(red: 0.22, green: 0.42, blue: 0.86), Color(red: 0.09, green: 0.14, blue: 0.36), Color(red: 0.07, green: 0.08, blue: 0.12)],
                            icon: "clock.arrow.circlepath"
                        )
                    }
                    .buttonStyle(.pressScale)
                }
            }
        }
    }

    private func editorialCard(eyebrow: String, title: String, subtitle: String, colors: [Color], icon: String) -> some View {
        let r = CGFloat(theme.config.cardCornerRadius)
        return VStack(alignment: .leading, spacing: 0) {
            Text(eyebrow)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)

            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("LPLAY")
                            .font(.system(size: 10, weight: .heavy))
                            .tracking(1.4)
                            .foregroundStyle(.white.opacity(0.68))
                        Spacer()
                        Image(systemName: icon)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    Spacer(minLength: 16)
                    Text(title)
                        .font(.system(size: 23, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
            }
            .background(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .frame(width: 232, height: 256)
            .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 0.7)
            )
        }
    }

    private var quickActionsRow: some View {
        HStack(spacing: 12) {
            Button {
                container.isShowingImportSheet = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "link.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                    Text("Плейлист по ссылке")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .adaptiveCard(radius: 12)
            }
            .buttonStyle(.pressScale)

            Menu {
                Button {
                    showAudioImporter = true
                } label: {
                    Label("Выбрать аудиофайлы", systemImage: "music.note")
                }

                Button {
                    showFolderImporter = true
                } label: {
                    Label("Выбрать папку целиком", systemImage: "folder")
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                    Text("Импорт файлов")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .adaptiveCard(radius: 12)
            }
        }
    }

    private var recentlyPlayedSection: some View {
        let cardSize = CGFloat(theme.config.carouselCardSize)
        return VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                RecentTracksListView()
            } label: {
                HStack(spacing: 6) {
                    Text("Недавно прослушано")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.white)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(Array(container.recentlyPlayed.enumerated()), id: \.element.id) { idx, track in
                        Button {
                            player.playQueue(container.recentlyPlayed, startIndex: idx)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(
                                    track: track,
                                    cornerRadius: CGFloat(theme.config.trackArtworkRadius),
                                    size: cardSize
                                )
                                Text(track.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: cardSize, alignment: .leading)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
        }
    }

    private var waveModesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Станции по настроению")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.white)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(WaveMode.allCases) { mode in
                        Button {
                            container.startWave(mode: mode)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Image(systemName: mode.systemImage)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(theme.accentColor)

                                Text(mode.rawValue)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)

                                Text(mode.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .frame(width: 162, alignment: .leading)
                            .padding(14)
                            .adaptiveCard()
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
        }
    }

    private var playlistsPreviewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                PlaylistsListView()
            } label: {
                HStack(spacing: 6) {
                    Text("Плейлисты")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.white)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            VStack(spacing: 10) {
                ForEach(container.playlists.prefix(5)) { playlist in
                    NavigationLink {
                        PlaylistDetailView(playlist: playlist)
                    } label: {
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.accentColor.opacity(0.18))
                                .frame(width: 48, height: 48)
                                .overlay(
                                    Image(systemName: "music.note.list")
                                        .foregroundStyle(theme.accentColor)
                                )
                            VStack(alignment: .leading, spacing: 3) {
                                Text(playlist.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("\(playlist.trackCount) треков • Офлайн: \(playlist.offlineCount)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .adaptiveCard()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var emptyOnboardingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Медиатека пока пуста")
                .font(.headline)
                .foregroundStyle(.white)
            Text("Нажмите «Плейлист по ссылке», чтобы импортировать плейлист из Spotify, SoundCloud или YouTube Music, либо добавьте локальные файлы через «Импорт файлов».")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveCard()
    }
}

struct RecentTracksListView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            List {
                ForEach(Array(container.recentlyPlayed.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track) {
                        player.playQueue(container.recentlyPlayed, startIndex: idx)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(Color.white.opacity(0.08))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .navigationTitle("Недавно прослушано")
        .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
    }
}
