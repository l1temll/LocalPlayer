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
    @State private var moreDiscovery: Bool = AudioPlayerManager.shared.waveMoreDiscovery
    @State private var isHomeVisible = true
    @State private var vinylBurstTrigger = 0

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
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    topHeaderBar
                        .padding(.horizontal, 16)

                    ForEach(theme.visibleHomeSections) { section in
                        sectionView(for: section)
                    }

                    if container.tracks.isEmpty {
                        emptyOnboardingCard
                            .padding(.horizontal, 16)
                    }
                }
                .containerRelativeFrame(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 18)
            }
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
            .appAmbientBackdrop()
            .toolbar(.hidden, for: .navigationBar)
            .withAppNavDestinations()
            .onAppear { isHomeVisible = true }
            .onDisappear { isHomeVisible = false }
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
            HStack(spacing: 9) {
                Text("lplay")
                    .font(.system(size: 34, weight: .bold))
                    .tracking(-0.5)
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

    // MARK: - Open Hero "Моя волна" (Open Composition, Half-Clipped Glossy Vinyl)

    private var isMyWavePlaying: Bool {
        player.activeWaveMode == .myWave && player.isPlaying
    }

    private var shouldAnimateHeroVinyl: Bool {
        player.isPlaying
            && isHomeVisible
            && container.selectedTab == .listen
            && !container.isShowingNowPlaying
            && scenePhase == .active
    }

    private var openWaveHero: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ПЕРСОНАЛЬНЫЙ ПОТОК")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.3)
                .foregroundStyle(LplayPalette.secondaryText)

            Text("Моя волна")
                .font(.system(size: 32, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(LplayPalette.primaryText)

            Text("Новая музыка на основе вашего вкуса")
                .font(.system(size: 14.5, weight: .regular))
                .lineSpacing(2.5)
                .foregroundStyle(LplayPalette.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 214, alignment: .leading)

            HStack(spacing: 10) {
                Button {
                    theme.triggerHaptic(.medium)
                    vinylBurstTrigger += 1
                    if player.activeWaveMode == .myWave && player.currentTrack != nil {
                        player.togglePlayPause()
                    } else {
                        container.startWave(mode: .myWave, moreDiscovery: moreDiscovery)
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: isMyWavePlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text(isMyWavePlaying ? "Пауза" : "Слушать")
                            .font(.system(size: 14.5, weight: .semibold))
                    }
                    .foregroundStyle(LplayPalette.background)
                    .padding(.horizontal, 18)
                    .frame(height: 42)
                    .background(LplayPalette.primaryText, in: Capsule())
                }
                .buttonStyle(.pressScale)

                Button {
                    theme.triggerHaptic(.medium)
                    vinylBurstTrigger += 1
                    moreDiscovery.toggle()
                    player.waveMoreDiscovery = moreDiscovery
                    container.startWave(mode: .myWave, moreDiscovery: moreDiscovery)
                } label: {
                    Text("Больше нового")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .frame(height: 42)
                        .lplayGlassCapsule(
                            tint: moreDiscovery
                                ? LplayPalette.primaryPurple.opacity(0.30)
                                : LplayPalette.glassFill,
                            interactive: true
                        )
                }
                .buttonStyle(.pressScale)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 222, alignment: .leading)
        .background(alignment: .trailing) {
            Color.clear
                .frame(height: 316)
                .overlay(alignment: .trailing) {
                    VinylDiscHeroOverlay(
                        shouldAnimate: shouldAnimateHeroVinyl,
                        burstTrigger: vinylBurstTrigger
                    )
                    // 276pt vinyl shifted right so left half sits naturally on the canvas
                    .offset(x: 134, y: -4)
                }
                .clipped()
                .allowsHitTesting(false)
        }
    }

    // MARK: - Recently Played (128x128 Standalone Artwork, Crisp Typography)

    private var recentlyPlayedSection: some View {
        let cardSize: CGFloat = 128
        return VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: AppNavRoute.recentTracks) {
                HStack(spacing: 6) {
                    Text("Вы недавно слушали")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LplayPalette.secondaryText)
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
            .buttonStyle(.pressScale)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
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
                                Text(track.displayTitle)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(LplayPalette.primaryText)
                                    .lineLimit(1)
                                Text(track.displayArtist)
                                    .font(.system(size: 12.5, weight: .regular))
                                    .foregroundStyle(LplayPalette.secondaryText)
                                    .lineLimit(1)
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
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
        }
    }

    // MARK: - Favorite Artists (84x84 Circles, Centered Alignment)

    private var favoriteArtistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: AppNavRoute.artistsList) {
                HStack(spacing: 6) {
                    Text("Любимые артисты")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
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
                            VStack(spacing: 8) {
                                ArtistAvatarView(group: artist, size: 84, showVerifiedBadge: false)
                                Text(artist.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(LplayPalette.primaryText)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(1)
                                    .frame(width: 88, alignment: .center)
                            }
                            .frame(width: 88)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
        }
    }

    // MARK: - Smart Playlists (Calm Dark Tiles)

    private var smartPlaylistsSection: some View {
        let featured: [SmartPlaylistKind] = [.topMonth, .neverPlayed, .recentlyAdded, .liked, .soundCloud, .youtubeMusic, .localFiles]
        return VStack(alignment: .leading, spacing: 12) {
            Text("Умные плейлисты")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(LplayPalette.primaryText)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(featured) { kind in
                        let items = container.tracks(for: kind)
                        NavigationLink(value: AppNavRoute.smartPlaylist(kind)) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: kind.systemImage)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(LplayPalette.primaryPurple)
                                        .lplayIconGlassTile(cornerRadius: 9, size: 32, glowTint: LplayPalette.primaryPurple)
                                    Spacer()
                                    Text("\(items.count)")
                                        .font(.caption.weight(.medium).monospacedDigit())
                                        .foregroundStyle(LplayPalette.secondaryText)
                                }
                                Spacer(minLength: 4)
                                Text(kind.rawValue)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(LplayPalette.primaryText)
                                    .lineLimit(1)
                                Text(kind.subtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LplayPalette.secondaryText)
                                    .lineLimit(2)
                            }
                            .padding(14)
                            .frame(width: 168, height: 124, alignment: .leading)
                            .lplayCalmSurface(cornerRadius: 15)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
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
                        .font(.system(size: 14.5, weight: .medium))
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
                        .font(.system(size: 14.5, weight: .medium))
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
        return VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: AppNavRoute.playlistsList) {
                HStack(spacing: 6) {
                    Text("Ваши плейлисты")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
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
                                PlaylistCollageArtworkView(playlistID: playlist.id, size: 54, cornerRadius: 10)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.title)
                                        .font(.system(size: 15.5, weight: .medium))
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
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(LplayPalette.primaryText)
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(.pressScale)
                    }
                    .padding(.vertical, 9)

                    if idx < previewPlaylists.count - 1 {
                        Rectangle()
                            .fill(LplayPalette.separator)
                            .frame(height: 0.5)
                            .padding(.leading, 66)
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
        .lplayCalmSurface(cornerRadius: 16)
    }
}

// MARK: - Glossy Half-Clipped Vinyl Disc (Deep Black, Grooves, Specular Glint, Pure Radial Halo)

private struct VinylDiscHeroOverlay: View {
    let shouldAnimate: Bool
    let burstTrigger: Int

    @State private var burstActive = false

    private let vinylSize: CGFloat = 276

    var body: some View {
        VinylDiscView(shouldAnimate: shouldAnimate, size: vinylSize)
            .frame(width: vinylSize, height: vinylSize)
            .background {
                // Single-pass GPU radial halo (zero offscreen .blur())
                RadialGradient(
                    stops: [
                        .init(color: LplayPalette.primaryPurple.opacity(burstActive ? 0.48 : 0.34), location: 0.0),
                        .init(color: LplayPalette.deepPurple.opacity(burstActive ? 0.36 : 0.24), location: 0.44),
                        .init(color: LplayPalette.indigo.opacity(0.14), location: 0.72),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: .center,
                    startRadius: 28,
                    endRadius: 200
                )
                .frame(width: 400, height: 400)
                .scaleEffect(burstActive ? 1.06 : 1.0)
                .animation(.easeOut(duration: 0.38), value: burstActive)
            }
            .onChange(of: burstTrigger) { _, _ in
                burstActive = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 340_000_000)
                    burstActive = false
                }
            }
    }
}

private struct VinylDiscView: View {
    let shouldAnimate: Bool
    let size: CGFloat

    @State private var isSpinning = false

    var body: some View {
        ZStack {
            // Rotating vinyl disc body (grooves + dark center label)
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            stops: [
                                .init(color: Color(red: 0.018, green: 0.018, blue: 0.030), location: 0.0),
                                .init(color: Color(red: 0.075, green: 0.072, blue: 0.110), location: 0.36),
                                .init(color: Color(red: 0.025, green: 0.025, blue: 0.042), location: 0.65),
                                .init(color: Color(red: 0.068, green: 0.065, blue: 0.102), location: 0.89),
                                .init(color: Color(red: 0.024, green: 0.024, blue: 0.038), location: 1.0)
                            ],
                            center: .center,
                            startRadius: 20,
                            endRadius: size * 0.5
                        )
                    )
                    .frame(width: size, height: size)

                // Detailed concentric vinyl grooves
                ForEach(0..<22, id: \.self) { idx in
                    let fraction = 0.29 + CGFloat(idx) * 0.031
                    Circle()
                        .stroke(
                            idx % 3 == 0 ? Color.white.opacity(0.085) : Color.white.opacity(0.040),
                            lineWidth: idx % 4 == 0 ? 0.75 : 0.45
                        )
                        .frame(width: size * fraction, height: size * fraction)
                }

                // Subtle rotating groove sheen so spin is visibly perceptible
                Circle()
                    .fill(
                        AngularGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: Color.white.opacity(0.045), location: 0.12),
                                .init(color: .clear, location: 0.25),
                                .init(color: Color.white.opacity(0.045), location: 0.62),
                                .init(color: .clear, location: 0.75),
                                .init(color: .clear, location: 1.0)
                            ],
                            center: .center
                        )
                    )
                    .frame(width: size, height: size)

                // Dark glossy center label with refined violet rim
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(red: 0.12, green: 0.10, blue: 0.20),
                                Color(red: 0.03, green: 0.03, blue: 0.06)
                            ],
                            center: .center,
                            startRadius: 4,
                            endRadius: 34
                        )
                    )
                    .frame(width: 66, height: 66)
                    .overlay(
                        Circle()
                            .stroke(
                                AngularGradient(
                                    colors: [
                                        LplayPalette.primaryPurple.opacity(0.70),
                                        Color.white.opacity(0.22),
                                        LplayPalette.deepPurple.opacity(0.35),
                                        LplayPalette.primaryPurple.opacity(0.70)
                                    ],
                                    center: .center
                                ),
                                lineWidth: 1.5
                            )
                            .padding(5)
                    )
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.16), lineWidth: 0.6)
                    )

                // 10 pt spindle hole
                Circle()
                    .fill(Color.black)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 0.6))
            }
            .rotationEffect(.degrees(isSpinning ? 360 : 0))

            // Stationary diagonal specular light glare across the glossy vinyl
            Circle()
                .fill(
                    AngularGradient(
                        stops: [
                            .init(color: .clear, location: 0.00),
                            .init(color: .clear, location: 0.08),
                            .init(color: LplayPalette.primaryPurple.opacity(0.22), location: 0.13),
                            .init(color: Color.white.opacity(0.28), location: 0.17),
                            .init(color: LplayPalette.primaryPurple.opacity(0.18), location: 0.21),
                            .init(color: .clear, location: 0.28),
                            .init(color: .clear, location: 0.56),
                            .init(color: LplayPalette.primaryPurple.opacity(0.24), location: 0.61),
                            .init(color: Color.white.opacity(0.32), location: 0.65),
                            .init(color: LplayPalette.primaryPurple.opacity(0.18), location: 0.70),
                            .init(color: .clear, location: 0.78),
                            .init(color: .clear, location: 1.00)
                        ],
                        center: .center
                    )
                )
                .frame(width: size, height: size)
                .allowsHitTesting(false)

            // Broad diagonal lamp reflection streak
            Circle()
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: Color.white.opacity(0.12), location: 0.28),
                            .init(color: Color(red: 0.86, green: 0.82, blue: 1.0).opacity(0.16), location: 0.36),
                            .init(color: .clear, location: 0.52),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)
                .allowsHitTesting(false)

            // Crisp outer edge rim
            Circle()
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.26), LplayPalette.primaryPurple.opacity(0.20), Color.white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
                .frame(width: size, height: size)
        }
        .onAppear { syncSpin(shouldAnimate) }
        .onChange(of: shouldAnimate) { _, active in syncSpin(active) }
    }

    private func syncSpin(_ active: Bool) {
        if active {
            isSpinning = false
            withAnimation(.linear(duration: 14).repeatForever(autoreverses: false)) {
                isSpinning = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.25)) {
                isSpinning = false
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
        .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        .appAmbientBackdrop(intensity: 0.7)
        .navigationTitle("Вы недавно слушали")
        .navigationBarTitleDisplayMode(.inline)
        .trackPushedDetail(container)
    }
}
