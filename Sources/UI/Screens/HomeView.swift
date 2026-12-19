import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var network: NetworkMonitor
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    @Binding var path: NavigationPath

    @State private var showAudioImporter = false
    @State private var showFolderImporter = false
    @State private var showSettingsSheet = false
    @State private var isHomeVisible = true
    @State private var isWaveHeroOnscreen = true
    @State private var playPlaylistTask: Task<Void, Never>?

    private static let audioOnlyTypes: [UTType] = {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff, .mpeg4Movie]
        for ext in ["flac", "alac", "caf", "aac", "aif"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }()

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                AppAmbientBackdrop(intensity: 1.0, isActive: isHomeVisible)

                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        topHeaderBar
                            .padding(.horizontal, 16)
                            .zIndex(2)

                        ForEach(theme.visibleHomeSections) { section in
                            sectionView(for: section)
                        }

                        if container.tracks.isEmpty {
                            emptyOnboardingCard
                                .padding(.horizontal, 16)
                        }

                        // Extra clearance above native iOS 26+ .tabViewBottomAccessory & TabBar
                        Color.clear
                            .frame(height: bottomScrollClearance > 0 ? 12 : (player.currentTrack != nil ? 96 : 28))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                }
                .contentMargins(.bottom, bottomScrollClearance > 0 ? bottomScrollClearance : nil, for: .scrollContent)
            }
            .clipped()
            .toolbar(.hidden, for: .navigationBar)
            .withAppNavDestinations()
            .onAppear { isHomeVisible = true }
            .onDisappear {
                isHomeVisible = false
                playPlaylistTask?.cancel()
                playPlaylistTask = nil
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(isPresentedAsSheet: true)
                    .environmentObject(container)
                    .environmentObject(player)
                    .environmentObject(player.progressStore)
                    .environmentObject(container.downloads)
                    .environmentObject(container.downloads.progressStore)
                    .environmentObject(network)
                    .environmentObject(AudioEffectsEngine.shared)
                    .environmentObject(theme)
                    .environmentObject(navRouter)
            }
            .background {
                Color.clear
                    .fileImporter(
                        isPresented: $showAudioImporter,
                        allowedContentTypes: Self.audioOnlyTypes,
                        allowsMultipleSelection: true
                    ) { result in
                        switch result {
                        case .success(let urls):
                            Task { await container.importLocalFiles(urls) }
                        case .failure(let error):
                            container.showToast("Ошибка импорта: \(error.localizedDescription)")
                        }
                    }
                Color.clear
                    .fileImporter(
                        isPresented: $showFolderImporter,
                        allowedContentTypes: [.folder],
                        allowsMultipleSelection: true
                    ) { result in
                        switch result {
                        case .success(let urls):
                            Task { await container.importLocalFiles(urls) }
                        case .failure(let error):
                            container.showToast("Ошибка импорта: \(error.localizedDescription)")
                        }
                    }
            }
        }
    }

    // MARK: - Header

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Text("lplay")
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(LplayPalette.primaryText)

                if !network.isConnected {
                    Text("Офлайн")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                }
            }

            Spacer()

            HStack(spacing: 10) {
                Button {
                    theme.triggerHaptic(.light)
                    container.isShowingCustomization = true
                } label: {
                    Image(systemName: "paintbrush.pointed")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(LplayPalette.primaryText.opacity(0.92))
                        .frame(width: 38, height: 38)
                        .lplayGlassCircle(interactive: true)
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
                    Image(systemName: "gearshape")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(LplayPalette.primaryText.opacity(0.92))
                        .frame(width: 38, height: 38)
                        .lplayGlassCircle(interactive: true)
                }
                .accessibilityLabel("Настройки")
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
                    .padding(.horizontal, 16)
            }
        case .topPicks:
            openWaveHero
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
                .padding(.horizontal, 16)
        case .playlists:
            if !container.playlists.isEmpty || !container.favoriteTracks.isEmpty {
                playlistsPreviewSection
                    .padding(.horizontal, 16)
            }
        case .waveModes:
            // Deprecated section kept for persisted HomeSectionID decoding compatibility.
            EmptyView()
        }
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(network.isConnected ? theme.accentColor : .orange)
                .frame(width: 6.5, height: 6.5)

            Text(network.isConnected
                 ? "Загружается треков: \(container.pendingDownloadsCount)"
                 : "Офлайн • доступно треков: \(container.offlineTracksCount)")
                .font(.caption.weight(.medium))
                .foregroundStyle(LplayPalette.primaryText)

            Spacer()

            if container.pendingDownloadsCount > 0 {
                Button {
                    withAnimation(theme.springAnimation) {
                        container.selectedTab = .downloads
                    }
                } label: {
                    Text("Открыть")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.accentColor)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .lplayCalmSurface(cornerRadius: 12)
    }

    // MARK: - Open Hero "Моя волна" (Abstract Glowing Sound Wave, No Vinyl)

    private var isMyWavePlaying: Bool {
        player.activeWaveMode == .myWave && player.isPlaying
    }

    private var shouldAnimateWave: Bool {
        isMyWavePlaying
            && isHomeVisible
            && isWaveHeroOnscreen
            && container.selectedTab == .listen
            && !container.isShowingNowPlaying
            && scenePhase == .active
    }

    private var openWaveHero: some View {
        let moreDiscovery = player.waveMoreDiscovery
        return VStack(alignment: .leading, spacing: 6) {
            Text("ПЕРСОНАЛЬНЫЙ ПОТОК")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(LplayPalette.secondaryText)

            Text("Моя волна")
                .font(.system(size: 32, weight: .bold))
                .tracking(-0.5)
                .foregroundStyle(LplayPalette.primaryText)

            Text("Новая музыка на основе вашего вкуса")
                .font(.system(size: 13.5, weight: .regular))
                .lineSpacing(2)
                .foregroundStyle(LplayPalette.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 204, alignment: .leading)

            HStack(spacing: 10) {
                Button {
                    theme.triggerHaptic(.medium)
                    if player.activeWaveMode == .myWave && player.currentTrack != nil {
                        player.togglePlayPause()
                    } else {
                        container.startWave(mode: .myWave, moreDiscovery: moreDiscovery)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isMyWavePlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                        Text(isMyWavePlaying ? "Пауза" : "Слушать")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(LplayPalette.background)
                    .padding(.horizontal, 20)
                    .frame(height: 40)
                    .background(LplayPalette.primaryText, in: Capsule())
                }
                .buttonStyle(.pressScale)

                Button {
                    theme.triggerHaptic(.medium)
                    let nextDiscovery = !player.waveMoreDiscovery
                    player.waveMoreDiscovery = nextDiscovery
                    container.startWave(mode: .myWave, moreDiscovery: nextDiscovery)
                } label: {
                    Text("Больше нового")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, 18)
                        .frame(height: 40)
                        .lplayGlassCapsule(
                            tint: moreDiscovery ? theme.accentColor.opacity(0.28) : LplayPalette.iconGlassFill,
                            interactive: true
                        )
                }
                .buttonStyle(.pressScale)
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            AbstractSoundWaveHeroView(
                isAnimating: shouldAnimateWave,
                accentColor: theme.accentColor,
                accentDeep: theme.accentDeepColor,
                accentHighlight: theme.accentHighlightColor
            )
            .equatable()
            .allowsHitTesting(false)
        }
        .onAppear { isWaveHeroOnscreen = true }
        .onDisappear { isWaveHeroOnscreen = false }
        .zIndex(1)
    }

    // MARK: - Recently Played (114x114 Square Covers + Clean Title & Artist Below)

    private var recentlyPlayedSection: some View {
        let cardSize: CGFloat = 114
        return VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: AppNavRoute.recentTracks) {
                HStack(spacing: 5) {
                    Text("Вы недавно слушали")
                        .font(.system(size: 18.5, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(LplayPalette.secondaryText)
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
            .buttonStyle(.pressScale)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 11) {
                    ForEach(Array(container.recentlyPlayed.enumerated()), id: \.element.id) { idx, track in
                        Button {
                            player.playQueue(container.recentlyPlayed, startIndex: idx)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(
                                    track: track,
                                    cornerRadius: 12,
                                    size: cardSize
                                )
                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(track.displayTitle)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(LplayPalette.primaryText)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(track.displayArtist)
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundStyle(LplayPalette.secondaryText)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            .frame(width: cardSize, alignment: .leading)
                        }
                        .buttonStyle(.pressScale)
                        .contextMenu {
                            Button {
                                navRouter.openArtist(for: track, container: container)
                            } label: {
                                Label("Перейти к артисту", systemImage: "person.circle")
                            }
                            Button {
                                player.enqueueNext(track)
                                container.showToast("Играет следующим")
                            } label: {
                                Label("Играть следующим", systemImage: "text.insert")
                            }
                            Button {
                                container.addToPlaylistTrack = track
                            } label: {
                                Label("Добавить в плейлист...", systemImage: "text.badge.plus")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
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

    // MARK: - Favorite Artists (Compact 74x74 Borderless Circles)

    private var favoriteArtistsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: AppNavRoute.artistsList) {
                HStack(spacing: 5) {
                    Text("Любимые артисты")
                        .font(.system(size: 18.5, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LplayPalette.secondaryText)
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
            .buttonStyle(.pressScale)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(container.favoriteArtists) { artist in
                        NavigationLink(value: AppNavRoute.artistDetail(artist)) {
                            VStack(spacing: 6) {
                                ArtistAvatarView(group: artist, size: 76, showVerifiedBadge: false, showBorder: false)
                                Text(artist.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(LplayPalette.primaryText)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(width: 78, alignment: .center)
                            }
                            .frame(width: 78)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
                .padding(.horizontal, 16)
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

    // MARK: - Smart Playlists (Compact Dark Tiles)

    private var smartPlaylistsSection: some View {
        let featured: [SmartPlaylistKind] = [.topMonth, .neverPlayed, .recentlyAdded, .liked, .soundCloud, .youtubeMusic, .localFiles]
        return VStack(alignment: .leading, spacing: 9) {
            Text("Умные плейлисты")
                .font(.system(size: 18.5, weight: .semibold))
                .foregroundStyle(LplayPalette.primaryText)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(featured) { kind in
                        let count = container.smartPlaylistCount(for: kind)
                        NavigationLink(value: AppNavRoute.smartPlaylist(kind)) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: kind.systemImage)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(theme.accentColor)
                                        .frame(width: 28, height: 28)
                                        .background(theme.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    Spacer()
                                    Text("\(count)")
                                        .font(.caption.weight(.medium).monospacedDigit())
                                        .foregroundStyle(LplayPalette.secondaryText)
                                }
                                Spacer(minLength: 2)
                                Text(kind.rawValue)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(LplayPalette.primaryText)
                                    .lineLimit(1)
                                Text(kind.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(LplayPalette.secondaryText)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(width: 152, height: 86, alignment: .leading)
                            .lplayCalmSurface(cornerRadius: 14)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
                .padding(.horizontal, 16)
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

    // MARK: - Quick Import Actions

    private var quickActionsRow: some View {
        HStack(spacing: 10) {
            Button {
                container.isShowingImportSheet = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "link.badge.plus")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.accentColor)
                    Text("Плейлист по ссылке")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(LplayPalette.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
                .lplayCalmSurface(cornerRadius: 13)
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
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.accentColor)
                    Text("Импорт файлов")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(LplayPalette.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
                .lplayCalmSurface(cornerRadius: 13)
            }
        }
    }

    // MARK: - Playlists Preview (Flat List with Artwork, Track Count, Offline Status & Play Button)

    private var playlistsPreviewSection: some View {
        let previewPlaylists = Array(container.playlists.prefix(6))
        return VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: AppNavRoute.playlistsList) {
                HStack(spacing: 5) {
                    Text("Ваши плейлисты")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(LplayPalette.secondaryText)
                    Spacer()
                }
            }
            .buttonStyle(.pressScale)

            VStack(spacing: 0) {
                pinnedFavoritesHomeRow

                if !previewPlaylists.isEmpty {
                    Rectangle()
                        .fill(LplayPalette.separator)
                        .frame(height: 0.5)
                        .padding(.leading, 64)
                }

                ForEach(Array(previewPlaylists.enumerated()), id: \.element.id) { idx, playlist in
                    HStack(spacing: 12) {
                        NavigationLink(value: AppNavRoute.playlistDetail(playlist)) {
                            HStack(spacing: 12) {
                                PlaylistCollageArtworkView(playlistID: playlist.id, size: 52, cornerRadius: 9)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(LplayPalette.primaryText)
                                        .lineLimit(1)

                                    HStack(spacing: 6) {
                                        Text("\(playlist.trackCount) треков")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(LplayPalette.secondaryText)

                                        if playlist.offlineCount > 0 {
                                            Circle()
                                                .fill(theme.offlineGreen)
                                                .frame(width: 5, height: 5)
                                            Text("Офлайн: \(playlist.offlineCount)")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(LplayPalette.secondaryText)
                                        }
                                    }
                                    .lineLimit(1)
                                }

                                Spacer(minLength: 4)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            theme.triggerHaptic(.light)
                            playPlaylistTask?.cancel()
                            let pid = playlist.id
                            playPlaylistTask = Task {
                                let fetched = await Task.detached(priority: .utility) {
                                    DatabaseManager.shared.fetchTracks(inPlaylist: pid)
                                }.value
                                guard !Task.isCancelled, !fetched.isEmpty else { return }
                                player.playQueue(fetched, startIndex: 0, playlistID: pid)
                            }
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LplayPalette.primaryText)
                                .frame(width: 32, height: 32)
                                .background(Color.white.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(.pressScale)
                    }
                    .padding(.vertical, 8)

                    if idx < previewPlaylists.count - 1 {
                        Rectangle()
                            .fill(LplayPalette.separator)
                            .frame(height: 0.5)
                            .padding(.leading, 64)
                    }
                }
            }
        }
    }

    private var pinnedFavoritesHomeRow: some View {
        let favTracks = container.favoriteTracks
        let offlineFavCount = favTracks.filter(\.isAvailableOffline).count
        return HStack(spacing: 12) {
            NavigationLink(value: AppNavRoute.favorites) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor.opacity(0.85), theme.accentDeepColor.opacity(0.95)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 52, height: 52)
                        Image(systemName: "star.fill")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text("Избранное")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(LplayPalette.primaryText)
                                .lineLimit(1)
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(theme.accentColor)
                        }

                        HStack(spacing: 6) {
                            Text("\(favTracks.count) треков")
                                .font(.system(size: 12.5))
                                .foregroundStyle(LplayPalette.secondaryText)

                            if offlineFavCount > 0 {
                                Circle()
                                    .fill(theme.offlineGreen)
                                    .frame(width: 5, height: 5)
                                Text("Офлайн: \(offlineFavCount)")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(LplayPalette.secondaryText)
                            }
                        }
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                theme.triggerHaptic(.light)
                guard !favTracks.isEmpty else { return }
                player.playQueue(favTracks, startIndex: 0)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LplayPalette.primaryText)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.pressScale)
            .disabled(favTracks.isEmpty)
        }
        .padding(.vertical, 8)
    }

    private var emptyOnboardingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Медиатека пока пуста")
                .font(.headline)
                .foregroundStyle(LplayPalette.primaryText)
            Text("Нажмите «Плейлист по ссылке», чтобы импортировать плейлист из Spotify, SoundCloud или YouTube Music, либо добавьте локальные файлы через «Импорт файлов».")
                .font(.subheadline)
                .foregroundStyle(LplayPalette.secondaryText)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lplayCalmSurface(cornerRadius: 15)
    }
}

// MARK: - Abstract Luminous Accent Sound Wave Hero (GPU-Cached Periodic Layers, Zero Blur, 60 FPS)

private struct AbstractSoundWaveHeroView: View, Equatable {
    let isAnimating: Bool
    let accentColor: Color
    let accentDeep: Color
    let accentHighlight: Color

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 320)
            let h = geo.size.height

            ZStack(alignment: .leading) {
                // Soft localized radial accent glow behind the right wave crests
                RadialGradient(
                    stops: [
                        .init(color: accentColor.opacity(0.32), location: 0.0),
                        .init(color: accentDeep.opacity(0.16), location: 0.48),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: UnitPoint(x: 0.80, y: 0.44),
                    startRadius: 6,
                    endRadius: max(w * 0.48, 170)
                )

                // Wave 3 (Lower gentle harmonic, moves right-to-left)
                PeriodicWaveLayer(
                    width: w,
                    height: h,
                    period: 256,
                    baselineRatio: 0.62,
                    amplitude: 16,
                    direction: -1,
                    duration: 5.2,
                    peakOpacity: 0.56,
                    includeRibbonFill: true,
                    accentColor: accentColor,
                    accentDeep: accentDeep,
                    accentHighlight: accentHighlight,
                    isAnimating: isAnimating
                )

                // Wave 2 (Intersecting mid crest, moves left-to-right for real wave interference)
                PeriodicWaveLayer(
                    width: w,
                    height: h,
                    period: 184,
                    baselineRatio: 0.46,
                    amplitude: 20,
                    direction: 1,
                    duration: 3.4,
                    peakOpacity: 0.74,
                    includeRibbonFill: false,
                    accentColor: accentColor,
                    accentDeep: accentDeep,
                    accentHighlight: accentHighlight,
                    isAnimating: isAnimating
                )

                // Wave 1 (Primary bright upper crest + luminous ribbon fill, moves right-to-left)
                PeriodicWaveLayer(
                    width: w,
                    height: h,
                    period: 224,
                    baselineRatio: 0.36,
                    amplitude: 23,
                    direction: -1,
                    duration: 4.1,
                    peakOpacity: 0.90,
                    includeRibbonFill: true,
                    accentColor: accentColor,
                    accentDeep: accentDeep,
                    accentHighlight: accentHighlight,
                    isAnimating: isAnimating
                )
            }
            .frame(width: w, height: h, alignment: .leading)
            .clipped()
            // Soft left-side fade so wave emerges organically without nested offscreen masks
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .white.opacity(0.24), location: 0.34),
                        .init(color: .white, location: 0.62),
                        .init(color: .white, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
        .frame(height: 224)
        .offset(y: -14)
    }
}

/// Renders a C1-smooth periodic wave once onto a GPU Metal layer (.drawingGroup) and translates it cleanly via offset(x:).
private struct PeriodicWaveLayer: View {
    let width: CGFloat
    let height: CGFloat
    let period: CGFloat
    let baselineRatio: CGFloat
    let amplitude: CGFloat
    let direction: CGFloat
    let duration: Double
    let peakOpacity: Double
    let includeRibbonFill: Bool
    let accentColor: Color
    let accentDeep: Color
    let accentHighlight: Color
    let isAnimating: Bool

    @State private var phaseActive = false

    private var periodCount: Int {
        max(2, Int(ceil((width + period) / period)))
    }

    private var totalWidth: CGFloat {
        CGFloat(periodCount) * period
    }

    private var restOffset: CGFloat {
        direction < 0 ? 0 : -period
    }

    private var targetOffset: CGFloat {
        direction < 0 ? -period : 0
    }

    var body: some View {
        let curve = PeriodicSineWavePath(
            periodCount: periodCount,
            period: period,
            baselineY: height * baselineRatio,
            amplitude: amplitude,
            closedToBottom: false
        )

        ZStack(alignment: .topLeading) {
            if includeRibbonFill {
                PeriodicSineWavePath(
                    periodCount: periodCount,
                    period: period,
                    baselineY: height * baselineRatio,
                    amplitude: amplitude,
                    closedToBottom: true
                )
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: accentColor.opacity(0.28 * peakOpacity), location: 0.0),
                            .init(color: accentDeep.opacity(0.11 * peakOpacity), location: 0.60),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }

            // Soft wide halo stroke (replaces offscreen blur)
            curve.stroke(
                accentColor.opacity(0.26 * peakOpacity),
                style: StrokeStyle(lineWidth: 7.5, lineCap: .round, lineJoin: .round)
            )

            // Crisp luminous crest stroke
            curve.stroke(
                LinearGradient(
                    colors: [
                        accentColor.opacity(0.68 * peakOpacity),
                        accentHighlight.opacity(peakOpacity),
                        accentColor.opacity(0.70 * peakOpacity)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: totalWidth, height: height, alignment: .topLeading)
        .offset(x: phaseActive ? targetOffset : restOffset)
        .onAppear {
            syncAnimation(isAnimating)
        }
        .onChange(of: isAnimating) { _, active in
            syncAnimation(active)
        }
    }

    private func syncAnimation(_ active: Bool) {
        if active {
            phaseActive = false
            withAnimation(.linear(duration: duration).repeatForever(autoreverses: false)) {
                phaseActive = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.35)) {
                phaseActive = false
            }
        }
    }
}

private struct PeriodicSineWavePath: Shape {
    let periodCount: Int
    let period: CGFloat
    let baselineY: CGFloat
    let amplitude: CGFloat
    let closedToBottom: Bool

    func path(in rect: CGRect) -> Path {
        Path { p in
            guard periodCount > 0 else { return }
            p.move(to: CGPoint(x: 0, y: baselineY))

            for idx in 0..<periodCount {
                let x0 = CGFloat(idx) * period
                p.addCurve(
                    to: CGPoint(x: x0 + period * 0.25, y: baselineY - amplitude),
                    control1: CGPoint(x: x0 + period * 0.09, y: baselineY - amplitude * 0.56),
                    control2: CGPoint(x: x0 + period * 0.16, y: baselineY - amplitude)
                )
                p.addCurve(
                    to: CGPoint(x: x0 + period * 0.75, y: baselineY + amplitude),
                    control1: CGPoint(x: x0 + period * 0.41, y: baselineY - amplitude),
                    control2: CGPoint(x: x0 + period * 0.59, y: baselineY + amplitude)
                )
                p.addCurve(
                    to: CGPoint(x: x0 + period, y: baselineY),
                    control1: CGPoint(x: x0 + period * 0.84, y: baselineY + amplitude),
                    control2: CGPoint(x: x0 + period * 0.91, y: baselineY + amplitude * 0.56)
                )
            }

            if closedToBottom {
                let maxX = CGFloat(periodCount) * period
                p.addLine(to: CGPoint(x: maxX, y: rect.height))
                p.addLine(to: CGPoint(x: 0, y: rect.height))
                p.closeSubpath()
            }
        }
    }
}

// MARK: - 2x2 Artwork Collage for Playlist Cards (Cached in Memory)

@MainActor
enum PlaylistCollageCache {
    private static var cache: [String: [Track]] = [:]

    static func tracks(for playlistID: String) -> [Track]? {
        cache[playlistID]
    }

    static func set(_ tracks: [Track], for playlistID: String) {
        if cache.count >= 80 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[playlistID] = tracks
    }

    static func invalidate(playlistID: String) {
        cache.removeValue(forKey: playlistID)
    }

    static func invalidateAll() {
        cache.removeAll(keepingCapacity: true)
    }
}

struct PlaylistCollageArtworkView: View {
    let playlistID: String
    var size: CGFloat = 54
    var cornerRadius: CGFloat = 10

    @State private var collageTracks: [Track] = []

    var body: some View {
        let half = (size - 2) / 2
        let cached = PlaylistCollageCache.tracks(for: playlistID)
        let displayTracks = cached ?? collageTracks
        Group {
            if displayTracks.count >= 4 {
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        ArtworkView(track: displayTracks[0], cornerRadius: 0, size: half)
                        ArtworkView(track: displayTracks[1], cornerRadius: 0, size: half)
                    }
                    HStack(spacing: 2) {
                        ArtworkView(track: displayTracks[2], cornerRadius: 0, size: half)
                        ArtworkView(track: displayTracks[3], cornerRadius: 0, size: half)
                    }
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else if let first = displayTracks.first {
                ArtworkView(track: first, cornerRadius: cornerRadius, size: size)
            } else {
                Image(systemName: "music.note.list")
                    .font(.system(size: max(14, size * 0.34), weight: .semibold))
                    .foregroundStyle(LplayPalette.primaryText.opacity(0.75))
                    .lplayIconGlassTile(cornerRadius: cornerRadius, size: size)
            }
        }
        .task(id: playlistID) {
            let pid = playlistID
            if PlaylistCollageCache.tracks(for: pid) != nil {
                return
            }
            let fetched = await Task.detached(priority: .utility) {
                DatabaseManager.shared.fetchTracks(inPlaylist: pid, limit: 4)
            }.value
            guard !Task.isCancelled else { return }
            PlaylistCollageCache.set(fetched, for: pid)
            if fetched.map(\.id) != collageTracks.map(\.id) || fetched.map(\.relativeArtworkPath) != collageTracks.map(\.relativeArtworkPath) {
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
            AppAmbientBackdrop(intensity: 0.7)

            List {
                ForEach(Array(container.recentlyPlayed.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track) {
                        player.playQueue(container.recentlyPlayed, startIndex: idx)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(LplayPalette.separator)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance > 0 ? bottomScrollClearance : nil, for: .scrollContent)
        }
        .navigationTitle("Вы недавно слушали")
        .navigationBarTitleDisplayMode(.inline)
        .trackPushedDetail(container)
    }
}
