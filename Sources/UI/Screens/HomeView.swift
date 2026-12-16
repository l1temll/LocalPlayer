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
                            .frame(height: bottomScrollClearance > 0 ? 12 : (player.currentTrack != nil ? 76 : 24))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                }
                .contentMargins(.bottom, bottomScrollClearance > 0 ? bottomScrollClearance : nil, for: .scrollContent)
            }
            .clipped()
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
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(LplayPalette.primaryText.opacity(0.92))
                        .frame(width: 36, height: 36)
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
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(LplayPalette.primaryText.opacity(0.92))
                        .frame(width: 36, height: 36)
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

    // MARK: - Open Hero "Моя волна" (Proportional Right Vinyl, Non-Overlapping Text & Buttons)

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
        VStack(alignment: .leading, spacing: 5) {
            Text("ПЕРСОНАЛЬНЫЙ ПОТОК")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(LplayPalette.secondaryText)

            Text("Моя волна")
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(LplayPalette.primaryText)

            Text("Новая музыка на основе вашего вкуса")
                .font(.system(size: 13.5, weight: .regular))
                .lineSpacing(2)
                .foregroundStyle(LplayPalette.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 192, alignment: .leading)

            HStack(spacing: 8) {
                Button {
                    theme.triggerHaptic(.medium)
                    if player.activeWaveMode == .myWave && player.currentTrack != nil {
                        player.togglePlayPause()
                    } else {
                        container.startWave(mode: .myWave, moreDiscovery: moreDiscovery)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isMyWavePlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 11.5, weight: .bold))
                        Text(isMyWavePlaying ? "Пауза" : "Слушать")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .foregroundStyle(LplayPalette.background)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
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
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .lplayGlassCapsule(
                            tint: moreDiscovery ? LplayPalette.primaryPurple.opacity(0.28) : LplayPalette.iconGlassFill,
                            interactive: true
                        )
                }
                .buttonStyle(.pressScale)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topTrailing) {
            VinylDiscView(shouldAnimate: shouldAnimateHeroVinyl, size: 266)
                // 266pt disc with center just past right edge -> large glossy vinyl arc, clear of text/buttons & next section
                .offset(x: 138, y: -48)
                .allowsHitTesting(false)
        }
        .zIndex(1)
    }

    // MARK: - Recently Played (Compact 108x108 Covers, Clean Leading Inset)

    private var recentlyPlayedSection: some View {
        let cardSize: CGFloat = 108
        return VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: AppNavRoute.recentTracks) {
                HStack(spacing: 5) {
                    Text("Вы недавно слушали")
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
                LazyHStack(spacing: 11) {
                    ForEach(Array(container.recentlyPlayed.enumerated()), id: \.element.id) { idx, track in
                        Button {
                            player.playQueue(container.recentlyPlayed, startIndex: idx)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                ArtworkView(
                                    track: track,
                                    cornerRadius: 11,
                                    size: cardSize
                                )
                                Text(track.displayTitle)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(LplayPalette.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text(track.displayArtist)
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundStyle(LplayPalette.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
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
                LazyHStack(spacing: 12) {
                    ForEach(container.favoriteArtists) { artist in
                        NavigationLink(value: AppNavRoute.artistDetail(artist)) {
                            VStack(spacing: 6) {
                                ArtistAvatarView(group: artist, size: 74, showVerifiedBadge: false, showBorder: false)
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
                            .padding(11)
                            .frame(width: 152, height: 94, alignment: .leading)
                            .lplayCalmSurface(cornerRadius: 13)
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

// MARK: - Glossy Half-Clipped Vinyl Disc (266pt, Center Past Right Edge, Crisp Grooves & Specular Glint)

private struct VinylDiscView: View {
    let shouldAnimate: Bool
    let size: CGFloat

    @State private var isSpinning = false

    var body: some View {
        let labelSize = size * 0.25
        let holeSize = max(7, size * 0.042)

        ZStack {
            // Soft focused violet reflection behind the vinyl interacting with upper-right ambient light
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: LplayPalette.primaryPurple.opacity(0.28), location: 0.0),
                            .init(color: LplayPalette.deepPurple.opacity(0.14), location: 0.50),
                            .init(color: .clear, location: 1.0)
                        ],
                        center: .center,
                        startRadius: size * 0.16,
                        endRadius: size * 0.62
                    )
                )
                .frame(width: size * 1.22, height: size * 1.22)
                .allowsHitTesting(false)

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
                            startRadius: 14,
                            endRadius: size * 0.5
                        )
                    )
                    .frame(width: size, height: size)

                // Detailed concentric vinyl grooves
                ForEach(0..<22, id: \.self) { idx in
                    let fraction = 0.29 + CGFloat(idx) * 0.031
                    Circle()
                        .stroke(
                            idx % 3 == 0 ? Color.white.opacity(0.12) : Color.white.opacity(0.052),
                            lineWidth: idx % 4 == 0 ? 0.85 : 0.5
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
                            startRadius: 3,
                            endRadius: labelSize * 0.52
                        )
                    )
                    .frame(width: labelSize, height: labelSize)
                    .overlay(
                        Circle()
                            .stroke(
                                AngularGradient(
                                    colors: [
                                        LplayPalette.primaryPurple.opacity(0.65),
                                        Color.white.opacity(0.20),
                                        LplayPalette.deepPurple.opacity(0.32),
                                        LplayPalette.primaryPurple.opacity(0.65)
                                    ],
                                    center: .center
                                ),
                                lineWidth: 1.2
                            )
                            .padding(4)
                    )
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.15), lineWidth: 0.5)
                    )

                // Spindle hole
                Circle()
                    .fill(Color.black)
                    .frame(width: holeSize, height: holeSize)
                    .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.5))
            }
            .rotationEffect(.degrees(isSpinning ? 360 : 0))

            // Stationary diagonal specular light glare across the glossy vinyl
            Circle()
                .fill(
                    AngularGradient(
                        stops: [
                            .init(color: .clear, location: 0.00),
                            .init(color: .clear, location: 0.08),
                            .init(color: LplayPalette.primaryPurple.opacity(0.26), location: 0.13),
                            .init(color: Color.white.opacity(0.32), location: 0.17),
                            .init(color: LplayPalette.primaryPurple.opacity(0.20), location: 0.21),
                            .init(color: .clear, location: 0.28),
                            .init(color: .clear, location: 0.56),
                            .init(color: LplayPalette.primaryPurple.opacity(0.28), location: 0.61),
                            .init(color: Color.white.opacity(0.34), location: 0.65),
                            .init(color: LplayPalette.primaryPurple.opacity(0.20), location: 0.70),
                            .init(color: .clear, location: 0.78),
                            .init(color: .clear, location: 1.00)
                        ],
                        center: .center
                    )
                )
                .frame(width: size, height: size)
                .allowsHitTesting(false)

            // Crisp outer edge rim
            Circle()
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.24), LplayPalette.primaryPurple.opacity(0.20), Color.white.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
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
