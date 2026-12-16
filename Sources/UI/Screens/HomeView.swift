import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var network: NetworkMonitor
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    @Binding var path: NavigationPath

    @State private var showAudioImporter = false
    @State private var showFolderImporter = false
    @State private var showSettingsSheet = false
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
                AppAmbientBackdrop(intensity: 1.0)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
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
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(isPresentedAsSheet: true)
                    .environmentObject(container)
                    .environmentObject(player)
                    .environmentObject(container.downloads)
                    .environmentObject(theme)
                    .environmentObject(navRouter)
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
                    Image(systemName: "person.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(LplayPalette.primaryText.opacity(0.92))
                        .frame(width: 38, height: 38)
                        .lplayGlassCircle(interactive: true)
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
            if !container.playlists.isEmpty {
                playlistsPreviewSection
                    .padding(.horizontal, 16)
            }
        case .waveModes:
            EmptyView()
        }
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(network.isConnected ? LplayPalette.primaryPurple : .orange)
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
                        .foregroundStyle(LplayPalette.primaryPurple)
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

    private var openWaveHero: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                    moreDiscovery.toggle()
                    player.waveMoreDiscovery = moreDiscovery
                    container.startWave(mode: .myWave, moreDiscovery: moreDiscovery)
                } label: {
                    Text("Больше нового")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, 18)
                        .frame(height: 40)
                        .lplayGlassCapsule(
                            tint: moreDiscovery ? LplayPalette.primaryPurple.opacity(0.28) : LplayPalette.iconGlassFill,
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
            AbstractSoundWaveHeroView()
                .allowsHitTesting(false)
        }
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
                        let items = container.tracks(for: kind)
                        NavigationLink(value: AppNavRoute.smartPlaylist(kind)) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: kind.systemImage)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(LplayPalette.primaryPurple)
                                        .frame(width: 28, height: 28)
                                        .background(LplayPalette.primaryPurple.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    Spacer()
                                    Text("\(items.count)")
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
                        .foregroundStyle(LplayPalette.primaryPurple)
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
                        .foregroundStyle(LplayPalette.primaryPurple)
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
                            let pid = playlist.id
                            Task.detached(priority: .utility) {
                                let fetched = DatabaseManager.shared.fetchTracks(inPlaylist: pid)
                                await MainActor.run {
                                    guard !fetched.isEmpty else { return }
                                    player.playQueue(fetched, startIndex: 0, playlistID: pid)
                                }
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

// MARK: - Abstract Luminous Purple Sound Wave Hero (Pure SwiftUI Paths, Zero Blur, 60 FPS)

private struct AbstractSoundWaveHeroView: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack {
                // Soft localized radial violet illumination behind the right wave crests
                RadialGradient(
                    stops: [
                        .init(color: LplayPalette.primaryPurple.opacity(0.32), location: 0.0),
                        .init(color: LplayPalette.deepPurple.opacity(0.16), location: 0.48),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: UnitPoint(x: 0.80, y: 0.44),
                    startRadius: 6,
                    endRadius: max(w * 0.48, 170)
                )

                // Ribbon 1 (Lower flowing translucent veil)
                waveRibbonPath(
                    width: w,
                    height: h,
                    y0: 0.72, cp1x: 0.48, cp1y: 0.50, cp2x: 0.68, cp2y: 0.86, y1: 0.46,
                    endCp1x: 0.88, endCp1y: 0.30, endX: 1.04, endY: 0.48
                )
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: LplayPalette.primaryPurple.opacity(0.24), location: 0.0),
                            .init(color: LplayPalette.indigo.opacity(0.08), location: 0.65),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Ribbon 2 (Upper glowing crest veil)
                waveRibbonPath(
                    width: w,
                    height: h,
                    y0: 0.44, cp1x: 0.44, cp1y: 0.24, cp2x: 0.62, cp2y: 0.56, y1: 0.28,
                    endCp1x: 0.86, endCp1y: 0.14, endX: 1.04, endY: 0.32
                )
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color(red: 0.65, green: 0.44, blue: 1.0).opacity(0.28), location: 0.0),
                            .init(color: LplayPalette.deepPurple.opacity(0.10), location: 0.62),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Luminous Curve 1 (Primary high crest)
                waveStrokeLayer(
                    path: waveCurvePath(
                        width: w,
                        height: h,
                        y0: 0.44, cp1x: 0.44, cp1y: 0.24, cp2x: 0.62, cp2y: 0.56, y1: 0.28,
                        endCp1x: 0.86, endCp1y: 0.14, endX: 1.04, endY: 0.32
                    ),
                    peakOpacity: 0.88
                )

                // Luminous Curve 2 (Intersecting mid crest)
                waveStrokeLayer(
                    path: waveCurvePath(
                        width: w,
                        height: h,
                        y0: 0.60, cp1x: 0.46, cp1y: 0.72, cp2x: 0.66, cp2y: 0.18, y1: 0.38,
                        endCp1x: 0.88, endCp1y: 0.52, endX: 1.04, endY: 0.22
                    ),
                    peakOpacity: 0.72
                )

                // Luminous Curve 3 (Subtle lower wave line)
                waveStrokeLayer(
                    path: waveCurvePath(
                        width: w,
                        height: h,
                        y0: 0.72, cp1x: 0.48, cp1y: 0.50, cp2x: 0.68, cp2y: 0.86, y1: 0.46,
                        endCp1x: 0.88, endCp1y: 0.30, endX: 1.04, endY: 0.48
                    ),
                    peakOpacity: 0.56
                )
            }
            // Soft left-side & vertical fade so wave emerges organically without any hard bounding edges
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .white.opacity(0.22), location: 0.34),
                        .init(color: .white, location: 0.62),
                        .init(color: .white, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .white, location: 0.16),
                            .init(color: .white, location: 0.82),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        }
        .frame(height: 224)
        .offset(y: -14)
    }

    @ViewBuilder
    private func waveStrokeLayer(path: Path, peakOpacity: Double) -> some View {
        // Soft wide glow stroke (zero offscreen blur pass)
        path.stroke(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: LplayPalette.primaryPurple.opacity(0.24 * peakOpacity), location: 0.42),
                    .init(color: Color(red: 0.76, green: 0.56, blue: 1.0).opacity(0.32 * peakOpacity), location: 0.76),
                    .init(color: LplayPalette.deepPurple.opacity(0.18 * peakOpacity), location: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            ),
            style: StrokeStyle(lineWidth: 7, lineCap: .round)
        )

        // Crisp luminous core line
        path.stroke(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: LplayPalette.primaryPurple.opacity(0.58 * peakOpacity), location: 0.40),
                    .init(color: Color(red: 0.88, green: 0.76, blue: 1.0).opacity(peakOpacity), location: 0.76),
                    .init(color: LplayPalette.primaryPurple.opacity(0.60 * peakOpacity), location: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            ),
            style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
        )
    }

    private func waveCurvePath(
        width w: CGFloat,
        height h: CGFloat,
        y0: CGFloat,
        cp1x: CGFloat, cp1y: CGFloat,
        cp2x: CGFloat, cp2y: CGFloat,
        y1: CGFloat,
        endCp1x: CGFloat, endCp1y: CGFloat,
        endX: CGFloat, endY: CGFloat
    ) -> Path {
        Path { p in
            p.move(to: CGPoint(x: w * 0.14, y: h * y0))
            p.addCurve(
                to: CGPoint(x: w * 0.74, y: h * y1),
                control1: CGPoint(x: w * cp1x, y: h * cp1y),
                control2: CGPoint(x: w * cp2x, y: h * cp2y)
            )
            p.addQuadCurve(
                to: CGPoint(x: w * endX, y: h * endY),
                control: CGPoint(x: w * endCp1x, y: h * endCp1y)
            )
        }
    }

    private func waveRibbonPath(
        width w: CGFloat,
        height h: CGFloat,
        y0: CGFloat,
        cp1x: CGFloat, cp1y: CGFloat,
        cp2x: CGFloat, cp2y: CGFloat,
        y1: CGFloat,
        endCp1x: CGFloat, endCp1y: CGFloat,
        endX: CGFloat, endY: CGFloat
    ) -> Path {
        var p = waveCurvePath(
            width: w,
            height: h,
            y0: y0, cp1x: cp1x, cp1y: cp1y, cp2x: cp2x, cp2y: cp2y, y1: y1,
            endCp1x: endCp1x, endCp1y: endCp1y, endX: endX, endY: endY
        )
        p.addLine(to: CGPoint(x: w * endX, y: h * 0.96))
        p.addLine(to: CGPoint(x: w * 0.14, y: h * 0.96))
        p.closeSubpath()
        return p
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
                Image(systemName: "music.note.list")
                    .font(.system(size: max(14, size * 0.34), weight: .semibold))
                    .foregroundStyle(LplayPalette.primaryText.opacity(0.75))
                    .lplayIconGlassTile(cornerRadius: cornerRadius, size: size)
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
