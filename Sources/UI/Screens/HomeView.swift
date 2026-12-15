import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var network: NetworkMonitor
    @EnvironmentObject private var theme: ThemeManager

    @Binding var path: NavigationPath

    @State private var showAudioImporter = false
    @State private var showFolderImporter = false
    @State private var showSettingsSheet = false
    @State private var heroSelectedMode: WaveMode = .myWave
    @State private var moreDiscovery: Bool = AudioPlayerManager.shared.waveMoreDiscovery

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
        NavigationStack(path: $path) {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        topHeaderBar

                        ForEach(theme.visibleHomeSections) { section in
                            sectionView(for: section)
                        }

                        if container.tracks.isEmpty {
                            emptyOnboardingCard
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                }
                .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppNavRoute.self) { route in
                switch route {
                case .recentTracks:
                    RecentTracksListView()
                case .playlistsList:
                    PlaylistsListView()
                case .artistsList:
                    ArtistsListView()
                case .albumsList:
                    AlbumsListView()
                case .songsCollection(let title, let mode):
                    SongsCollectionView(title: title, sourceMode: mode)
                case .playlistDetail(let playlist):
                    PlaylistDetailView(playlist: playlist)
                case .smartPlaylist(let kind):
                    SmartPlaylistDetailView(kind: kind)
                case .artistDetail(let group):
                    ArtistDetailView(group: group)
                case .albumDetail(let album):
                    AlbumDetailView(album: album)
                case .manageOffline:
                    ManageOfflineView()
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

    // MARK: - Top Safe Header

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Text("lplay")
                    .font(.system(size: 28, weight: .heavy))
                    .foregroundStyle(theme.primaryTextColor)

                if !network.isConnected {
                    Text("Офлайн")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                }
            }

            Spacer()

            HStack(spacing: 10) {
                Button {
                    theme.triggerHaptic(.light)
                    container.isShowingCustomization = true
                } label: {
                    Image(systemName: "paintbrush.pointed.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.6))
                }
                .buttonStyle(.pressScale)

                Button {
                    theme.triggerHaptic(.light)
                    if theme.visibleTabs.contains(.settings) {
                        withAnimation(theme.springAnimation) {
                            container.selectedTab = .settings
                        }
                    } else {
                        showSettingsSheet = true
                    }
                } label: {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.primaryTextColor.opacity(0.9))
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.6))
                }
                .buttonStyle(.pressScale)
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
            yandexWaveHero
        case .recentlyPlayed:
            if !container.recentlyPlayed.isEmpty {
                recentlyPlayedSection
            }
        case .favoriteArtists:
            if !container.favoriteArtists.isEmpty {
                favoriteArtistsSection
            }
        case .smartPlaylists:
            if !container.tracks.isEmpty {
                smartPlaylistsSection
            }
        case .quickImport:
            quickActionsRow
        case .playlists:
            if !container.playlists.isEmpty {
                playlistsPreviewSection
            }
        case .waveModes:
            EmptyView()
        }
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(network.isConnected ? theme.accentColor : .orange)
                .frame(width: 7, height: 7)

            Text(network.isConnected
                 ? "Загружается треков: \(container.pendingDownloadsCount)"
                 : "Офлайн • доступно треков: \(container.offlineTracksCount)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.primaryTextColor)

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

    // MARK: - Yandex Music Hero "Моя волна"

    private var isWaveActivelyPlaying: Bool {
        player.activeWaveMode != nil && player.isPlaying
    }

    private var yandexWaveHero: some View {
        let r = CGFloat(max(theme.config.cardCornerRadius, 22))
        let displayMode = player.activeWaveMode ?? heroSelectedMode

        return ZStack(alignment: .bottom) {
            OrganicWaveGradientView(
                accent: theme.accentColor,
                isPlaying: isWaveActivelyPlaying
            )

            VStack(spacing: 14) {
                HStack {
                    Label("LPLAY • ВОЛНА", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .heavy))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.82))
                    Spacer()
                    if isWaveActivelyPlaying, let cur = player.currentTrack {
                        Text(cur.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                            .frame(maxWidth: 160, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)

                Spacer(minLength: 4)

                // Center Play / Pause Wave Button
                Button {
                    if player.activeWaveMode == displayMode && player.currentTrack != nil {
                        player.togglePlayPause()
                    } else {
                        heroSelectedMode = displayMode
                        container.startWave(mode: displayMode, moreDiscovery: moreDiscovery)
                    }
                } label: {
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: isWaveActivelyPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 20, weight: .bold))
                            Text(isWaveActivelyPlaying ? "Пауза" : displayMode.rawValue)
                                .font(.system(size: 22, weight: .heavy))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 26)
                        .padding(.vertical, 14)
                        .background(.ultraThinMaterial, in: Capsule())
                        .background(theme.accentColor.opacity(0.42), in: Capsule())
                        .overlay(
                            Capsule().stroke(Color.white.opacity(0.32), lineWidth: 0.8)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)

                        Text(displayMode.subtitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.pressScale)

                Spacer(minLength: 4)

                // Horizontal Glass Mode Chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(WaveMode.allCases) { mode in
                            let selected = (displayMode == mode)
                            Button {
                                heroSelectedMode = mode
                                container.startWave(mode: mode, moreDiscovery: moreDiscovery)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: mode.systemImage)
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(mode == .discovery ? "Новое" : mode.rawValue)
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(selected ? .black : .white.opacity(0.92))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(selected ? Color.white : Color.white.opacity(0.14), in: Capsule())
                                .overlay(
                                    Capsule().stroke(Color.white.opacity(selected ? 0 : 0.2), lineWidth: 0.6)
                                )
                            }
                            .buttonStyle(.pressScale)
                        }

                        Button {
                            theme.triggerHaptic(.light)
                            moreDiscovery.toggle()
                            player.waveMoreDiscovery = moreDiscovery
                            if player.activeWaveMode == .myWave {
                                container.startWave(mode: .myWave, moreDiscovery: moreDiscovery)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: moreDiscovery ? "sparkles" : "sparkle")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Больше нового")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(moreDiscovery ? .black : .white.opacity(0.92))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(moreDiscovery ? Color.white : Color.white.opacity(0.14), in: Capsule())
                            .overlay(
                                Capsule().stroke(Color.white.opacity(moreDiscovery ? 0 : 0.2), lineWidth: 0.6)
                            )
                        }
                        .buttonStyle(.pressScale)

                        Button {
                            container.playRandomAll()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Всё вперемешку")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.14), in: Capsule())
                            .overlay(
                                Capsule().stroke(Color.white.opacity(0.2), lineWidth: 0.6)
                            )
                        }
                        .buttonStyle(.pressScale)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 5).onChanged { v in
                        if abs(v.translation.width) > abs(v.translation.height) {
                            container.suppressTabSwipeBriefly()
                        }
                    }
                )
            }
        }
        .frame(height: 270)
        .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.26), Color.white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.7
                )
        )
        .shadow(color: theme.accentColor.opacity(isWaveActivelyPlaying ? 0.28 : 0.14), radius: 18, y: 8)
    }

    // MARK: - Recently Played

    private var recentlyPlayedSection: some View {
        let cardSize: CGFloat = 126
        return VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: AppNavRoute.recentTracks) {
                HStack(spacing: 6) {
                    Text("Вы недавно слушали")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(theme.primaryTextColor)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.secondaryTextColor)
                    Spacer()
                }
            }
            .buttonStyle(.pressScale)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(container.recentlyPlayed.enumerated()), id: \.element.id) { idx, track in
                        Button {
                            player.playQueue(container.recentlyPlayed, startIndex: idx)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(
                                    track: track,
                                    cornerRadius: CGFloat(theme.config.trackArtworkRadius + 2),
                                    size: cardSize
                                )
                                Text(track.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.secondaryTextColor)
                                    .lineLimit(1)
                            }
                            .frame(width: cardSize, alignment: .leading)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 5).onChanged { v in
                    if abs(v.translation.width) > abs(v.translation.height) {
                        container.suppressTabSwipeBriefly()
                    }
                }
            )
        }
    }

    // MARK: - Favorite Artists

    private var favoriteArtistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: AppNavRoute.artistsList) {
                HStack(spacing: 6) {
                    Text("Любимые артисты")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(theme.primaryTextColor)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.secondaryTextColor)
                    Spacer()
                }
            }
            .buttonStyle(.pressScale)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(container.favoriteArtists) { artist in
                        NavigationLink(value: AppNavRoute.artistDetail(artist)) {
                            VStack(spacing: 7) {
                                ArtistAvatarView(group: artist, size: 84, showVerifiedBadge: true)
                                Text(artist.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                    .lineLimit(1)
                                Text("\(artist.tracks.count) трек.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.secondaryTextColor)
                                    .lineLimit(1)
                            }
                            .frame(width: 92)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 5).onChanged { v in
                    if abs(v.translation.width) > abs(v.translation.height) {
                        container.suppressTabSwipeBriefly()
                    }
                }
            )
        }
    }

    // MARK: - Smart Playlists

    private var smartPlaylistsSection: some View {
        let featured: [SmartPlaylistKind] = [.topMonth, .neverPlayed, .recentlyAdded, .liked, .soundCloud, .youtubeMusic, .localFiles]
        return VStack(alignment: .leading, spacing: 12) {
            Text("Умные плейлисты")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(theme.primaryTextColor)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(featured) { kind in
                        let items = container.tracks(for: kind)
                        NavigationLink(value: AppNavRoute.smartPlaylist(kind)) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Image(systemName: kind.systemImage)
                                        .font(.system(size: 18, weight: .bold))
                                        .foregroundStyle(theme.accentColor)
                                        .frame(width: 36, height: 36)
                                        .background(theme.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    Spacer()
                                    Text("\(items.count)")
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(theme.secondaryTextColor)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.white.opacity(0.08), in: Capsule())
                                }
                                Spacer(minLength: 4)
                                Text(kind.rawValue)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(theme.primaryTextColor)
                                    .lineLimit(1)
                                Text(kind.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.secondaryTextColor)
                                    .lineLimit(2)
                            }
                            .padding(14)
                            .frame(width: 176, height: 136, alignment: .leading)
                            .adaptiveCard(radius: 16)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 5).onChanged { v in
                    if abs(v.translation.width) > abs(v.translation.height) {
                        container.suppressTabSwipeBriefly()
                    }
                }
            )
        }
    }

    // MARK: - Quick Import Glass Bar

    private var quickActionsRow: some View {
        HStack(spacing: 10) {
            Button {
                container.isShowingImportSheet = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "link.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                    Text("Плейлист по ссылке")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.primaryTextColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 13)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.6)
                )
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
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.primaryTextColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 13)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.6)
                )
            }
        }
    }

    // MARK: - Playlists with 2x2 Artwork Collage

    private var playlistsPreviewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: AppNavRoute.playlistsList) {
                HStack(spacing: 6) {
                    Text("Ваши плейлисты")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(theme.primaryTextColor)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.secondaryTextColor)
                    Spacer()
                }
            }
            .buttonStyle(.pressScale)

            VStack(spacing: 10) {
                ForEach(container.playlists.prefix(6)) { playlist in
                    NavigationLink(value: AppNavRoute.playlistDetail(playlist)) {
                        HStack(spacing: 12) {
                            PlaylistCollageArtworkView(playlistID: playlist.id, size: 54, cornerRadius: 10)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(playlist.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                    .lineLimit(1)
                                Text("\(playlist.trackCount) треков • Офлайн: \(playlist.offlineCount)")
                                    .font(.caption)
                                    .foregroundStyle(theme.secondaryTextColor)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.secondaryTextColor)
                        }
                        .padding(12)
                        .adaptiveCard(radius: 14)
                    }
                    .buttonStyle(.pressScale)
                }
            }
        }
    }

    private var emptyOnboardingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Медиатека пока пуста")
                .font(.headline)
                .foregroundStyle(theme.primaryTextColor)
            Text("Нажмите «Плейлист по ссылке», чтобы импортировать плейлист из Spotify, SoundCloud или YouTube Music, либо добавьте локальные файлы через «Импорт файлов».")
                .font(.subheadline)
                .foregroundStyle(theme.secondaryTextColor)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveCard()
    }
}

// MARK: - Animated Organic Gradient for Yandex Wave Hero

private struct OrganicWaveGradientView: View {
    @EnvironmentObject private var container: AppContainer
    let accent: Color
    let isPlaying: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !isPlaying || container.isShowingNowPlaying || container.selectedTab != .listen)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate * (isPlaying ? 0.85 : 0.35)
            let dx1 = CGFloat(sin(t) * 0.18)
            let dy1 = CGFloat(cos(t * 0.7) * 0.18)
            let dx2 = CGFloat(cos(t * 0.9) * 0.20)
            let dy2 = CGFloat(sin(t * 0.6) * 0.20)

            ZStack {
                Color(red: 0.08, green: 0.07, blue: 0.11)

                RadialGradient(
                    colors: [accent.opacity(isPlaying ? 0.92 : 0.72), .clear],
                    center: UnitPoint(x: 0.28 + dx1, y: 0.26 + dy1),
                    startRadius: 10,
                    endRadius: 230
                )

                RadialGradient(
                    colors: [Color(red: 0.48, green: 0.16, blue: 0.86).opacity(isPlaying ? 0.72 : 0.52), .clear],
                    center: UnitPoint(x: 0.76 + dx2, y: 0.72 + dy2),
                    startRadius: 10,
                    endRadius: 240
                )

                RadialGradient(
                    colors: [Color(red: 0.98, green: 0.42, blue: 0.18).opacity(isPlaying ? 0.42 : 0.26), .clear],
                    center: UnitPoint(x: 0.52 - dx1 * 0.7, y: 0.85 - dy2 * 0.5),
                    startRadius: 8,
                    endRadius: 200
                )
            }
        }
    }
}

// MARK: - 2x2 Artwork Collage for Playlist Cards

struct PlaylistCollageArtworkView: View {
    @EnvironmentObject private var theme: ThemeManager
    let playlistID: String
    var size: CGFloat = 54
    var cornerRadius: CGFloat = 10

    @State private var collageTracks: [Track] = []

    var body: some View {
        let half = (size - 2) / 2
        Group {
            if collageTracks.count >= 4 {
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        ArtworkView(track: collageTracks[0], cornerRadius: 0, size: half)
                        ArtworkView(track: collageTracks[1], cornerRadius: 0, size: half)
                    }
                    HStack(spacing: 2) {
                        ArtworkView(track: collageTracks[2], cornerRadius: 0, size: half)
                        ArtworkView(track: collageTracks[3], cornerRadius: 0, size: half)
                    }
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else if let first = collageTracks.first {
                ArtworkView(track: first, cornerRadius: cornerRadius, size: size)
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(theme.accentColor.opacity(0.18))
                    .frame(width: size, height: size)
                    .overlay(
                        Image(systemName: "music.note.list")
                            .foregroundStyle(theme.accentColor)
                    )
            }
        }
        .task(id: playlistID) {
            let pid = playlistID
            let fetched = await Task.detached(priority: .utility) {
                DatabaseManager.shared.fetchTracks(inPlaylist: pid, limit: 4)
            }.value
            await MainActor.run {
                collageTracks = fetched
            }
        }
    }
}

struct RecentTracksListView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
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
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationTitle("Вы недавно слушали")
        .navigationBarTitleDisplayMode(.inline)
        .trackPushedDetail(container)
    }
}
