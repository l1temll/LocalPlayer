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
            ZStack {
                AmbientTopGlowBackground(topGlowOpacity: 0.24)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 24) {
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
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                }
                .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
            }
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
                    .font(.system(size: 32, weight: .heavy))
                    .tracking(-0.5)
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
                        .frame(width: 38, height: 38)
                        .liquidGlassCircle()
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
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.primaryTextColor.opacity(0.9))
                        .frame(width: 38, height: 38)
                        .liquidGlassCircle()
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
                    .padding(.horizontal, 16)
            }
        case .favoriteArtists:
            if !container.favoriteArtists.isEmpty {
                favoriteArtistsSection
                    .padding(.horizontal, 16)
            }
        case .smartPlaylists:
            if !container.tracks.isEmpty {
                smartPlaylistsSection
                    .padding(.horizontal, 16)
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

    // MARK: - Open Hero "Моя волна" (No Box, Vinyl Disc + Equalizer Bars on Right)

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
        ZStack(alignment: .trailing) {
            MyWaveVinylHeroView(
                accent: theme.accentColor,
                shouldAnimate: shouldAnimateHeroVinyl,
                burstTrigger: vinylBurstTrigger
            )
            .offset(x: 68)
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 10) {
                Text("ПЕРСОНАЛЬНЫЙ ПОТОК")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(theme.secondaryTextColor)

                Text("Моя волна")
                    .font(.system(size: 34, weight: .heavy))
                    .foregroundStyle(theme.primaryTextColor)

                Text("Новая музыка на основе вашего вкуса")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(theme.secondaryTextColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 130)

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
                                .font(.system(size: 14, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.pressScale)

                    Button {
                        theme.triggerHaptic(.medium)
                        vinylBurstTrigger += 1
                        moreDiscovery.toggle()
                        player.waveMoreDiscovery = moreDiscovery
                        container.startWave(mode: .myWave, moreDiscovery: moreDiscovery)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(moreDiscovery ? theme.accentColor : theme.primaryTextColor)
                            Text("Больше нового")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(theme.primaryTextColor)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .liquidGlassCapsule(
                            tint: moreDiscovery
                                ? theme.accentColor.opacity(0.28)
                                : Color(white: 0.09).opacity(0.58)
                        )
                    }
                    .buttonStyle(.pressScale)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(minHeight: 196)
        .clipped()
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
                                Text(track.displayTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                    .lineLimit(1)
                                Text(track.displayArtist)
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.secondaryTextColor)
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
                .liquidGlass(cornerRadius: 14)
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
                .liquidGlass(cornerRadius: 14)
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

// MARK: - Open Hero Vinyl Disc + Equalizer Bars (60 FPS, Preserves Angle on Pause)

private struct MyWaveVinylHeroView: View {
    let accent: Color
    let shouldAnimate: Bool
    let burstTrigger: Int

    @State private var accumulatedAngle: Double = 0
    @State private var lastTick: Date?
    @State private var burstActive = false

    private let discSize: CGFloat = 212

    var body: some View {
        ZStack(alignment: .bottom) {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            accent.opacity(burstActive ? 0.56 : 0.28),
                            accent.opacity(0.08),
                            .clear
                        ],
                        center: .center,
                        startRadius: 20,
                        endRadius: 140
                    )
                )
                .frame(width: 250, height: 250)
                .scaleEffect(burstActive ? 1.12 : 1.0)
                .animation(.easeOut(duration: 0.45), value: burstActive)

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldAnimate)) { timeline in
                vinylDiscBody
                    .rotationEffect(.degrees(accumulatedAngle))
                    .onChange(of: timeline.date) { _, newDate in
                        if let prev = lastTick, shouldAnimate {
                            let dt = newDate.timeIntervalSince(prev)
                            if dt > 0 && dt < 0.5 {
                                // ~14 seconds per full clockwise rotation (360 / 14 ≈ 25.71 deg/s)
                                accumulatedAngle = (accumulatedAngle + dt * (360.0 / 14.0)).truncatingRemainder(dividingBy: 360.0)
                            }
                        }
                        lastTick = newDate
                    }
            }

            WaveVinylEqualizerBarsView(accent: accent, isAnimating: shouldAnimate)
                .frame(width: 150, height: 54)
                .offset(x: -18, y: -12)
        }
        .onAppear {
            lastTick = shouldAnimate ? Date() : nil
        }
        .onChange(of: shouldAnimate) { _, active in
            lastTick = active ? Date() : nil
        }
        .onChange(of: burstTrigger) { _, _ in
            burstActive = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 380_000_000)
                burstActive = false
            }
        }
    }

    private var vinylDiscBody: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(white: 0.16),
                            Color(white: 0.05),
                            Color(white: 0.12),
                            Color(white: 0.04)
                        ],
                        center: .center,
                        startRadius: 28,
                        endRadius: discSize * 0.5
                    )
                )
                .frame(width: discSize, height: discSize)
                .overlay(
                    Circle()
                        .stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.24), Color.white.opacity(0.04)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )

            // Subtle vinyl specular arc
            Circle()
                .trim(from: 0.08, to: 0.34)
                .stroke(Color.white.opacity(0.10), lineWidth: 14)
                .frame(width: discSize * 0.72, height: discSize * 0.72)
                .blur(radius: 6)

            // Center label
            Circle()
                .fill(
                    RadialGradient(
                        colors: [accent.opacity(0.55), Color(white: 0.08)],
                        center: .center,
                        startRadius: 4,
                        endRadius: 34
                    )
                )
                .frame(width: 64, height: 64)
                .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.7))

            Circle()
                .fill(Color.black)
                .frame(width: 14, height: 14)
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
        }
        .shadow(color: .black.opacity(0.65), radius: 20, y: 8)
    }
}

private struct WaveVinylEqualizerBarsView: View {
    let accent: Color
    let isAnimating: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<12, id: \.self) { idx in
                    let fi = Double(idx)
                    let centerWeight = 1.0 - abs((fi / 11.0) - 0.5) * 0.55
                    let wave = isAnimating
                        ? (0.28 + 0.72 * abs(sin(t * (2.6 + fi * 0.24) + fi * 0.75))) * centerWeight
                        : 0.14 * centerWeight
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [accent, accent.opacity(0.32)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 4.5, height: max(6, 48 * wave))
                }
            }
            .animation(.easeOut(duration: 0.28), value: isAnimating)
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
            AmbientTopGlowBackground(topGlowOpacity: 0.16)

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
