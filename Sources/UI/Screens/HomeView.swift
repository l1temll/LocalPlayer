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
                .containerRelativeFrame(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 16)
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
            HStack(spacing: 8) {
                Text("lplay")
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(.white)

                if !network.isConnected {
                    Text("Офлайн")
                        .font(.system(size: 11, weight: .semibold))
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
                    Image(systemName: "paintbrush.pointed")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 38, height: 38)
                        .lplayGlassCircle()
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
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 38, height: 38)
                        .lplayGlassCircle()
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
                .fill(network.isConnected ? theme.accentColor : .orange)
                .frame(width: 7, height: 7)

            Text(network.isConnected
                 ? "Загружается треков: \(container.pendingDownloadsCount)"
                 : "Офлайн • доступно треков: \(container.offlineTracksCount)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)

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
        .lplayGlassSurface(cornerRadius: 12)
    }

    // MARK: - Open Hero "Моя волна" (No Box, Fixed Height ~195 pt, Vinyl + Centered Equalizer in .background)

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
                .tracking(1.2)
                .foregroundStyle(Color.white.opacity(0.55))

            Text("Моя волна")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(.white)

            Text("Новая музыка на основе вашего вкуса")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.65))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 230, alignment: .leading)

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
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .frame(height: 42)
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
                    Text("Больше нового")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .frame(height: 42)
                        .lplayGlassCapsule(
                            tint: moreDiscovery
                                ? Color(red: 0.35, green: 0.18, blue: 1.0).opacity(0.24)
                                : LplayPalette.glassFill
                        )
                }
                .buttonStyle(.pressScale)
            }
            .padding(.top, 6)
        }
        .padding(.leading, 16)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity, minHeight: 195, maxHeight: 195, alignment: .leading)
        .background(alignment: .trailing) {
            VinylDiscHeroOverlay(
                accent: theme.accentColor,
                shouldAnimate: shouldAnimateHeroVinyl,
                burstTrigger: vinylBurstTrigger
            )
            .offset(x: 68)
            .allowsHitTesting(false)
        }
        .clipped()
    }

    // MARK: - Recently Played (112x112, cornerRadius 14, canonicalArtist)

    private var recentlyPlayedSection: some View {
        let cardSize: CGFloat = 112
        return VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: AppNavRoute.recentTracks) {
                HStack(spacing: 6) {
                    Text("Вы недавно слушали")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                    Spacer()
                }
                .padding(.horizontal, 16)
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
                                    cornerRadius: 14,
                                    size: cardSize
                                )
                                Text(track.displayTitle)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(track.displayArtist)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.white.opacity(0.58))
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

    // MARK: - Favorite Artists (74x74 circles with subtle 0.12 border)

    private var favoriteArtistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: AppNavRoute.artistsList) {
                HStack(spacing: 6) {
                    Text("Любимые артисты")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
            .buttonStyle(.pressScale)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(container.favoriteArtists) { artist in
                        NavigationLink(value: AppNavRoute.artistDetail(artist)) {
                            VStack(spacing: 7) {
                                ArtistAvatarView(group: artist, size: 74, showVerifiedBadge: false)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.white.opacity(0.12), lineWidth: 0.75)
                                    )
                                Text(artist.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .lineLimit(1)
                            }
                            .frame(width: 80)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
        }
    }

    // MARK: - Smart Playlists (Dark Glass Icon Containers, No Flat Purple Squares)

    private var smartPlaylistsSection: some View {
        let featured: [SmartPlaylistKind] = [.topMonth, .neverPlayed, .recentlyAdded, .liked, .soundCloud, .youtubeMusic, .localFiles]
        return VStack(alignment: .leading, spacing: 12) {
            Text("Умные плейлисты")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(featured) { kind in
                        let items = container.tracks(for: kind)
                        NavigationLink(value: AppNavRoute.smartPlaylist(kind)) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Image(systemName: kind.systemImage)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .lplayIconGlassTile(cornerRadius: 10, size: 34)
                                    Spacer()
                                    Text("\(items.count)")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(Color.white.opacity(0.60))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.white.opacity(0.08), in: Capsule())
                                }
                                Spacer(minLength: 4)
                                Text(kind.rawValue)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(kind.subtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color.white.opacity(0.58))
                                    .lineLimit(2)
                            }
                            .padding(14)
                            .frame(width: 172, height: 132, alignment: .leading)
                            .lplayGlassSurface(cornerRadius: 16)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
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
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("Плейлист по ссылке")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 13)
                .lplayGlassSurface(cornerRadius: 14)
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
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("Импорт файлов")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 13)
                .lplayGlassSurface(cornerRadius: 14)
            }
        }
    }

    // MARK: - Playlists Preview

    private var playlistsPreviewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: AppNavRoute.playlistsList) {
                HStack(spacing: 6) {
                    Text("Ваши плейлисты")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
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
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("\(playlist.trackCount) треков • Офлайн: \(playlist.offlineCount)")
                                    .font(.caption)
                                    .foregroundStyle(Color.white.opacity(0.58))
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.white.opacity(0.45))
                        }
                        .padding(12)
                        .lplayGlassSurface(cornerRadius: 14)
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
                .foregroundStyle(.white)
            Text("Нажмите «Плейлист по ссылке», чтобы импортировать плейлист из Spotify, SoundCloud или YouTube Music, либо добавьте локальные файлы через «Импорт файлов».")
                .font(.subheadline)
                .foregroundStyle(Color.white.opacity(0.65))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lplayGlassSurface(cornerRadius: 16)
    }
}

// MARK: - Glossy Vinyl Disc + Center-Aligned Equalizer Bars (Pure GPU, Zero Blur, Zero Timers)

private struct VinylDiscHeroOverlay: View {
    let accent: Color
    let shouldAnimate: Bool
    let burstTrigger: Int

    @State private var burstActive = false

    private let vinylSize: CGFloat = 215

    var body: some View {
        ZStack(alignment: .center) {
            RadialGradient(
                stops: [
                    .init(color: Color(red: 0.55, green: 0.36, blue: 0.96).opacity(burstActive ? 0.52 : 0.28), location: 0.0),
                    .init(color: Color(red: 0.25, green: 0.11, blue: 0.58).opacity(0.14), location: 0.52),
                    .init(color: .clear, location: 1.0)
                ],
                center: .center,
                startRadius: 18,
                endRadius: 138
            )
            .frame(width: 256, height: 256)
            .scaleEffect(burstActive ? 1.08 : 1.0)
            .animation(.easeOut(duration: 0.42), value: burstActive)

            VinylDiscView(shouldAnimate: shouldAnimate, size: vinylSize)

            // 11 thin vertical equalizer bars aligned strictly along the horizontal center of the vinyl
            VinylEqualizerBarsView(isAnimating: shouldAnimate)
                .offset(x: -24)
        }
        .onChange(of: burstTrigger) { _, _ in
            burstActive = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 360_000_000)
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
            // Radial dark graphite vinyl base (#1A1A24 -> #07070B)
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: Color(red: 0.027, green: 0.027, blue: 0.043), location: 0.0),  // #07070B
                            .init(color: Color(red: 0.102, green: 0.102, blue: 0.141), location: 0.46), // #1A1A24
                            .init(color: Color(red: 0.047, green: 0.047, blue: 0.071), location: 0.78),
                            .init(color: Color(red: 0.095, green: 0.095, blue: 0.135), location: 1.0)
                        ],
                        center: .center,
                        startRadius: 16,
                        endRadius: size * 0.5
                    )
                )
                .frame(width: size, height: size)

            // 14 thin concentric vinyl grooves
            ForEach(0..<14, id: \.self) { idx in
                let fraction = 0.34 + CGFloat(idx) * 0.044
                Circle()
                    .stroke(Color.white.opacity(0.065), lineWidth: 0.6)
                    .frame(width: size * fraction, height: size * fraction)
            }

            // Glossy conical specular highlight at ~5 o'clock (0.16) and ~11 o'clock (0.66)
            Circle()
                .fill(
                    AngularGradient(
                        stops: [
                            .init(color: .clear, location: 0.00),
                            .init(color: .clear, location: 0.09),
                            .init(color: Color(red: 139/255, green: 92/255, blue: 246/255).opacity(0.25), location: 0.14),
                            .init(color: Color.white.opacity(0.22), location: 0.18),
                            .init(color: Color(red: 139/255, green: 92/255, blue: 246/255).opacity(0.18), location: 0.22),
                            .init(color: .clear, location: 0.29),
                            .init(color: .clear, location: 0.56),
                            .init(color: Color(red: 139/255, green: 92/255, blue: 246/255).opacity(0.25), location: 0.62),
                            .init(color: Color.white.opacity(0.22), location: 0.67),
                            .init(color: Color(red: 139/255, green: 92/255, blue: 246/255).opacity(0.20), location: 0.72),
                            .init(color: .clear, location: 0.79),
                            .init(color: .clear, location: 1.00)
                        ],
                        center: .center
                    )
                )
                .frame(width: size, height: size)

            // Outer light rim
            Circle()
                .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                .frame(width: size, height: size)

            // Dark center label with soft violet label ring
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(red: 0.12, green: 0.11, blue: 0.18), Color(red: 0.04, green: 0.04, blue: 0.06)],
                        center: .center,
                        startRadius: 2,
                        endRadius: 26
                    )
                )
                .frame(width: 52, height: 52)
                .overlay(
                    Circle()
                        .stroke(Color(red: 139/255, green: 92/255, blue: 246/255).opacity(0.45), lineWidth: 1.5)
                        .padding(4)
                )
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.16), lineWidth: 0.6)
                )

            // 8 pt spindle hole
            Circle()
                .fill(Color.black)
                .frame(width: 8, height: 8)
                .overlay(Circle().stroke(Color.white.opacity(0.24), lineWidth: 0.5))
        }
        .rotationEffect(.degrees(isSpinning ? 360 : 0))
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

private struct VinylEqualizerBarsView: View {
    let isAnimating: Bool

    private let specs: [(low: CGFloat, high: CGFloat, dur: Double)] = [
        (0.22, 0.48, 0.46),
        (0.30, 0.72, 0.38),
        (0.38, 0.90, 0.52),
        (0.26, 0.64, 0.41),
        (0.44, 0.98, 0.35),
        (0.34, 0.84, 0.49),
        (0.30, 0.76, 0.43),
        (0.42, 0.94, 0.37),
        (0.28, 0.68, 0.54),
        (0.32, 0.80, 0.40),
        (0.22, 0.52, 0.47)
    ]

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            ForEach(Array(specs.enumerated()), id: \.offset) { _, spec in
                VinylGPUBar(
                    lowScale: spec.low,
                    highScale: spec.high,
                    duration: spec.dur,
                    isAnimating: isAnimating
                )
            }
        }
        .frame(height: 54, alignment: .center)
    }
}

private struct VinylGPUBar: View {
    let lowScale: CGFloat
    let highScale: CGFloat
    let duration: Double
    let isAnimating: Bool

    var body: some View {
        Capsule()
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.86, green: 0.80, blue: 1.0).opacity(0.95),
                        Color(red: 0.48, green: 0.25, blue: 0.96).opacity(0.65)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: 3, height: 50)
            .scaleEffect(y: isAnimating ? highScale : lowScale, anchor: .center)
            .animation(
                isAnimating
                    ? .easeInOut(duration: duration).repeatForever(autoreverses: true)
                    : .easeOut(duration: 0.24),
                value: isAnimating
            )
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
                    .foregroundStyle(.white.opacity(0.75))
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
                .listRowSeparatorTint(Color.white.opacity(0.08))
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
