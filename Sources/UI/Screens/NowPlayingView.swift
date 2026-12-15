import SwiftUI
import UIKit

struct NowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var effects: AudioEffectsEngine
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    // Local sheet states so nested sheets open reliably on iOS
    @State private var showQueue = false
    @State private var showEqualizer = false
    @State private var inspectingTrack: Track?
    @State private var addToPlaylistTrack: Track?
    @State private var manualReplaceMode: ManualPlaylistTrackSearchSheet.Mode?
    @State private var replaceCandidatePlaylists: [Playlist] = []
    @State private var replaceTargetTrack: Track?
    @State private var showReplacePlaylistPicker = false

    // Lyrics & artwork swipe states
    @State private var showLyrics = false
    @State private var currentLyrics: TrackLyrics?
    @State private var isLoadingLyrics = false
    @State private var preferredLyricsSource: LyricsSource? = nil
    @State private var lyricsPickerTrack: Track?
    @State private var artworkDragX: CGFloat = 0
    @State private var isViewVisible = false

    private var cfg: ThemeConfig { theme.config }

    private var activeGlowColors: [Color] {
        if cfg.nowPlayingBackground == .pureOLED {
            return [Color.white.opacity(0.08), Color.clear]
        }
        if cfg.nowPlayingGlowMode == .themeAccent || cfg.nowPlayingBackground == .accentGlow {
            return [theme.accentColor, theme.accentColor.opacity(0.68)]
        }
        let c1 = player.artworkColors.first ?? theme.accentColor
        let c2 = player.artworkColors.count > 1 ? player.artworkColors[1] : c1.opacity(0.68)
        return [c1, c2]
    }

    var body: some View {
        GeometryReader { geo in
            let isCompactHeight = geo.size.height < 760
            let vSpacing: CGFloat = isCompactHeight ? 12 : 17
            let hPad: CGFloat = geo.size.width <= 375 ? 20 : 24
            let maxArtWidth = geo.size.width - (hPad * 2) - 8
            let heightBudgetFactor: CGFloat = cfg.showVolumeSlider ? 0.35 : 0.41
            let artworkSize = max(185, min(315, min(maxArtWidth, geo.size.height * heightBudgetFactor)))

            ZStack {
                Color.black.ignoresSafeArea()

                backdropLayer(size: geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()

                if let track = player.currentTrack {
                    VStack(spacing: vSpacing) {
                        HStack {
                            Button {
                                theme.triggerHaptic(.light)
                                dismiss()
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .frame(width: 36, height: 36)
                                    .liquidGlassCircle()
                            }
                            .buttonStyle(.pressScale)

                            Spacer()

                            VStack(spacing: 3) {
                                let isSmartRec = player.currentQueueItem?.isSmartRecommendation == true
                                if isSmartRec {
                                    HStack(spacing: 4) {
                                        Image(systemName: "sparkles")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(theme.accentColor)
                                        Text("SMART SHUFFLE")
                                            .font(.system(size: 10, weight: .bold))
                                            .tracking(1.1)
                                            .foregroundStyle(.white.opacity(0.75))
                                    }
                                    .lineLimit(1)
                                } else if player.discoveredTrackIDs.contains(track.id) || player.activeWaveMode != nil {
                                    let headerLabel = player.discoveredTrackIDs.contains(track.id)
                                        ? "МОЯ ВОЛНА • НОВОЕ"
                                        : (player.activeWaveMode?.rawValue.uppercased() ?? "")
                                    if !headerLabel.isEmpty {
                                        Text(headerLabel)
                                            .font(.system(size: 10, weight: .bold))
                                            .tracking(1.1)
                                            .foregroundStyle(.white.opacity(0.62))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.85)
                                    }
                                }

                                if cfg.showQualityBadge, !player.playbackBadge.isEmpty {
                                    Text(player.playbackBadge)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(track.isAvailableOffline ? Color.white.opacity(0.82) : .white.opacity(0.82))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 4)
                                        .liquidGlassCapsule()
                                }
                            }

                            Spacer()

                            Color.clear
                                .frame(width: 36, height: 36)
                        }

                        Spacer(minLength: 2)

                        if showLyrics {
                            NowPlayingLyricsStageView(
                                track: track,
                                height: max(250, artworkSize + 20),
                                currentLyrics: currentLyrics,
                                isLoadingLyrics: isLoadingLyrics,
                                preferredLyricsSource: $preferredLyricsSource,
                                onSelectSource: { src in
                                    fetchLyrics(for: track, source: src, forceRefresh: true)
                                },
                                onOpenManualSearch: {
                                    lyricsPickerTrack = track
                                }
                            )
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        } else {
                            artworkStage(for: track, size: artworkSize)
                                .offset(x: artworkDragX)
                                .background(
                                    HorizontalArtworkSwipeInstaller(
                                        onChanged: { dx in
                                            artworkDragX = dx * 0.45
                                        },
                                        onEnded: { dx, vx in
                                            if dx < -55 || vx < -420 {
                                                withAnimation(theme.springAnimation) { artworkDragX = 0 }
                                                player.nextTrack(userInitiated: true)
                                            } else if dx > 55 || vx > 420 {
                                                withAnimation(theme.springAnimation) { artworkDragX = 0 }
                                                player.previousTrack()
                                            } else {
                                                withAnimation(theme.springAnimation) { artworkDragX = 0 }
                                            }
                                        },
                                        onCancelled: {
                                            withAnimation(theme.springAnimation) { artworkDragX = 0 }
                                        }
                                    )
                                )
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        }

                        Spacer(minLength: 2)

                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(track.displayTitle)
                                        .font(.system(size: 21, weight: .bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)

                                    if let vTag = track.versionTag, !vTag.isEmpty {
                                        Text(vTag)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white.opacity(0.75))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.white.opacity(0.12), in: Capsule())
                                    }
                                }

                                Button {
                                    theme.triggerHaptic(.light)
                                    navRouter.openArtist(for: track, container: container)
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(track.displayArtist)
                                            .font(.system(size: 16, weight: .regular))
                                            .lineLimit(1)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .opacity(0.7)
                                    }
                                    .foregroundStyle(.white.opacity(0.76))
                                }
                                .buttonStyle(.pressScale)
                            }

                            Spacer(minLength: 8)

                            if player.currentQueueItem?.isSmartRecommendation == true {
                                Button {
                                    addToPlaylistTrack = track
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "sparkles")
                                            .font(.system(size: 11, weight: .bold))
                                        Text("+ В плейлист")
                                            .font(.system(size: 11, weight: .bold))
                                    }
                                    .foregroundStyle(theme.onAccentColor)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(theme.accentColor, in: Capsule())
                                }
                                .buttonStyle(.pressScale)
                            }

                            if cfg.showFeedbackButtons {
                                Button {
                                    container.toggleLike(trackID: track.id)
                                } label: {
                                    let liked = container.feedback(for: track.id) == .liked
                                    Image(systemName: liked ? "star.fill" : "star")
                                        .font(.system(size: 15, weight: .semibold))
                                        .symbolEffect(.bounce, value: liked)
                                        .foregroundStyle(liked ? theme.accentColor : .white)
                                        .frame(width: 34, height: 34)
                                        .liquidGlassCircle()
                                }
                                .buttonStyle(.pressScale)
                            }

                            Menu {
                                let artistChoices = container.artistChoices(for: track)
                                if artistChoices.count > 1 {
                                    Menu {
                                        ForEach(artistChoices) { choice in
                                            Button {
                                                navRouter.openArtist(key: choice.key, name: choice.name, container: container)
                                            } label: {
                                                Label(choice.name, systemImage: "person.circle")
                                            }
                                        }
                                    } label: {
                                        Label("Перейти к артисту", systemImage: "person.circle")
                                    }
                                } else if let primary = artistChoices.first {
                                    Button {
                                        navRouter.openArtist(key: primary.key, name: primary.name, container: container)
                                    } label: {
                                        Label("Перейти к артисту", systemImage: "person.circle")
                                    }
                                }

                                Button {
                                    beginTrackReplacement(for: track)
                                } label: {
                                    Label("Заменить трек в плейлисте", systemImage: "arrow.triangle.2.circlepath")
                                }

                                Divider()

                                Button {
                                    addToPlaylistTrack = track
                                } label: {
                                    Label("Добавить в плейлист...", systemImage: "text.badge.plus")
                                }

                                if !track.isAvailableOffline && track.canStream {
                                    Button {
                                        downloads.enqueue([track])
                                        container.showToast("Добавлено в загрузки")
                                    } label: {
                                        Label("Загрузить офлайн", systemImage: "arrow.down.circle")
                                    }
                                }

                                Button {
                                    container.startWave(mode: .similar, seedTrack: track)
                                } label: {
                                    Label("Создать станцию (Похожее)", systemImage: "dot.radiowaves.left.and.right")
                                }

                                if cfg.showFeedbackButtons {
                                    Button {
                                        container.toggleDislike(trackID: track.id)
                                    } label: {
                                        Label("Меньше такого", systemImage: "hand.thumbsdown")
                                    }
                                }

                                Button {
                                    inspectingTrack = track
                                } label: {
                                    Label("Свойства и теги", systemImage: "info.circle")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .liquidGlassCircle()
                            }
                        }

                        if let err = player.lastError {
                            HStack(spacing: 8) {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(theme.dangerColor)
                                    .lineLimit(1)
                                Spacer()
                                Button("Повторить") {
                                    player.retryCurrentTrack()
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(theme.dangerColor.opacity(0.3), in: Capsule())
                            }
                        }

                        NowPlayingScrubberView()

                        HStack(spacing: 42) {
                            Button {
                                player.previousTrack()
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 30, weight: .semibold))
                                    .foregroundStyle(.white)
                            }

                            Button {
                                player.togglePlayPause()
                            } label: {
                                ZStack {
                                    if player.isLoadingStream {
                                        ProgressView()
                                            .tint(.white)
                                            .scaleEffect(1.35)
                                    } else {
                                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                            .font(.system(size: 44, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .frame(width: 60, height: 60)
                            }

                            Button {
                                player.nextTrack(userInitiated: true)
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 30, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }

                        if cfg.showVolumeSlider {
                            HStack(spacing: 12) {
                                Image(systemName: "speaker.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.6))
                                SystemVolumeBar()
                                    .frame(height: 26)
                                Image(systemName: "speaker.wave.3.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                        }

                        HStack {
                            Button {
                                inspectingTrack = track
                            } label: {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 19, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .frame(width: 40, height: 34)
                            }

                            Spacer()

                            Button {
                                theme.triggerHaptic(.light)
                                showEqualizer = true
                            } label: {
                                Image(systemName: "slider.vertical.3")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(effects.config.isEffectActive ? theme.accentColor : .white.opacity(0.82))
                                    .frame(width: 40, height: 34)
                            }

                            Spacer()

                            Button {
                                theme.triggerHaptic(.light)
                                withAnimation(theme.springAnimation) {
                                    showLyrics.toggle()
                                }
                                if showLyrics {
                                    fetchLyrics(for: track, source: preferredLyricsSource)
                                }
                            } label: {
                                Image(systemName: "quote.bubble")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(showLyrics ? theme.accentColor : .white.opacity(0.82))
                                    .frame(width: 40, height: 34)
                            }

                            if cfg.showAirPlayButton {
                                Spacer()
                                AirPlayRouteButton(tintColor: .white, activeTintColor: UIColor(theme.accentColor))
                                    .frame(width: 40, height: 34)
                            }

                            Spacer()

                            Button {
                                showQueue = true
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: "list.bullet")
                                        .font(.system(size: 19, weight: .semibold))
                                        .foregroundStyle(player.isAutoplayEnabled ? theme.accentColor : .white.opacity(0.85))
                                    if player.isAutoplayEnabled {
                                        Image(systemName: "infinity")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(theme.accentColor)
                                            .offset(x: 9, y: -5)
                                    }
                                }
                                .frame(width: 40, height: 34)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                    }
                    .padding(.top, 14)
                    .padding(.horizontal, hPad)
                }
            }
        }
        .sheet(isPresented: $showQueue) {
            QueueSheetView()
                .environmentObject(container)
                .environmentObject(player)
                .environmentObject(theme)
                .environmentObject(navRouter)
        }
        .sheet(isPresented: $showEqualizer) {
            EqualizerSheet()
                .environmentObject(player)
                .environmentObject(effects)
                .environmentObject(theme)
        }
        .sheet(item: $inspectingTrack) { track in
            TrackInspectorSheet(track: track)
                .environmentObject(container)
                .environmentObject(theme)
        }
        .sheet(item: $addToPlaylistTrack) { track in
            AddToPlaylistSheet(track: track)
                .environmentObject(container)
                .environmentObject(theme)
        }
        .sheet(item: $manualReplaceMode) { mode in
            ManualPlaylistTrackSearchSheet(mode: mode)
                .environmentObject(container)
                .environmentObject(theme)
        }
        .confirmationDialog(
            "В каком плейлисте заменить трек?",
            isPresented: $showReplacePlaylistPicker,
            titleVisibility: .visible
        ) {
            if let targetTrack = replaceTargetTrack {
                ForEach(replaceCandidatePlaylists) { pl in
                    Button(pl.title) {
                        manualReplaceMode = .replaceTrack(playlists: [pl], oldTrack: targetTrack)
                    }
                }
                if replaceCandidatePlaylists.count > 1 {
                    Button("Во всех (\(replaceCandidatePlaylists.count))") {
                        manualReplaceMode = .replaceTrack(playlists: replaceCandidatePlaylists, oldTrack: targetTrack)
                    }
                }
            }
            Button("Отмена", role: .cancel) {}
        }
        .sheet(item: $lyricsPickerTrack) { pickerTrack in
            LyricsSearchPickerSheet(track: pickerTrack) { appliedLyrics in
                if player.currentTrack?.id == pickerTrack.id {
                    currentLyrics = appliedLyrics
                    preferredLyricsSource = appliedLyrics.source
                    isLoadingLyrics = false
                }
            }
            .environmentObject(theme)
        }
        .onAppear {
            isViewVisible = true
            syncBeatStore()
        }
        .onDisappear {
            isViewVisible = false
            AudioBeatStore.shared.updateState(isPlaying: false, isNowPlayingVisible: false, isSceneActive: scenePhase == .active, usesEngineTap: false)
        }
        .onChange(of: player.isPlaying) { _, _ in
            syncBeatStore()
        }
        .onChange(of: scenePhase) { _, _ in
            syncBeatStore()
        }
        .onChange(of: player.currentTrack?.id) { _, _ in
            syncBeatStore()
            if showLyrics, let t = player.currentTrack {
                fetchLyrics(for: t, source: preferredLyricsSource)
            } else {
                currentLyrics = nil
            }
        }
    }

    private func syncBeatStore() {
        AudioBeatStore.shared.updateState(
            isPlaying: player.isPlaying,
            isNowPlayingVisible: isViewVisible,
            isSceneActive: scenePhase == .active,
            usesEngineTap: player.isUsingEffectsEngine
        )
    }

    private func beginTrackReplacement(for track: Track) {
        let activePlaylistID = player.currentPlaylistID
        Task.detached(priority: .utility) {
            let playlists = DatabaseManager.shared.fetchPlaylistsContaining(trackID: track.id)
            await MainActor.run {
                guard !playlists.isEmpty else {
                    container.showToast("Трек не входит ни в один плейлист")
                    return
                }
                if let activeID = activePlaylistID, let exact = playlists.first(where: { $0.id == activeID }) {
                    manualReplaceMode = .replaceTrack(playlists: [exact], oldTrack: track)
                } else if playlists.count == 1, let single = playlists.first {
                    manualReplaceMode = .replaceTrack(playlists: [single], oldTrack: track)
                } else {
                    replaceTargetTrack = track
                    replaceCandidatePlaylists = playlists
                    showReplacePlaylistPicker = true
                }
            }
        }
    }

    // MARK: - Lyrics Fetch

    private func fetchLyrics(for track: Track, source: LyricsSource?, customQuery: String? = nil, forceRefresh: Bool = false) {
        let targetID = track.id
        isLoadingLyrics = true
        Task.detached(priority: .utility) {
            let result = await LyricsService.shared.loadLyrics(
                for: track,
                preferredSource: source,
                customQuery: customQuery,
                forceRefresh: forceRefresh
            )
            await MainActor.run {
                guard player.currentTrack?.id == targetID else { return }
                currentLyrics = result
                isLoadingLyrics = false
            }
        }
    }

    // MARK: - Backdrop Styles (Deep OLED Dark, No Equalizer Bars)

    @ViewBuilder
    private func backdropLayer(size: CGSize) -> some View {
        let glowColors = activeGlowColors
        let topTint = (glowColors.first ?? theme.accentColor).opacity(0.24)
        let secondaryTint = (glowColors.count > 1 ? glowColors[1] : topTint).opacity(0.14)

        switch cfg.nowPlayingBackground {
        case .pureOLED:
            Color.black

        case .blurredArtwork:
            ZStack {
                Color(red: 0.02, green: 0.02, blue: 0.03)
                if let img = player.currentArtworkImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .opacity(0.14)
                }
                RadialGradient(colors: [topTint, secondaryTint, .clear], center: .top, startRadius: 10, endRadius: 420)
                LinearGradient(
                    colors: [Color.black.opacity(0.35), Color.black.opacity(0.86)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .animation(.easeInOut(duration: 0.5), value: player.currentTrack?.id)

        case .dynamicCoverMesh, .pulsingEqualizer, .accentGlow:
            ZStack {
                Color(red: 0.02, green: 0.02, blue: 0.03)
                EllipticalGradient(
                    colors: [topTint, secondaryTint, .clear],
                    center: UnitPoint(x: 0.5, y: 0.14),
                    startRadiusFraction: 0.04,
                    endRadiusFraction: 0.72
                )
            }
            .animation(.easeInOut(duration: 0.5), value: player.currentTrack?.id)
            .animation(.easeInOut(duration: 0.5), value: cfg.nowPlayingGlowMode)
        }
    }

    // MARK: - Responsive Artwork Stage with Beat-Reactive Glow Strictly Behind Cover

    @ViewBuilder
    private func artworkStage(for track: Track, size: CGFloat) -> some View {
        let shouldShrink = cfg.animateArtworkScaleOnPause && !player.isPlaying
        let glowColors = activeGlowColors

        ZStack {
            CoverBeatGlowView(
                colors: glowColors,
                size: size,
                isPlaying: player.isPlaying,
                trackID: track.id
            )

            Group {
                switch cfg.artworkPresentation {
                case .appleSquare:
                    ArtworkView(
                        track: track,
                        cornerRadius: CGFloat(cfg.nowPlayingArtworkRadius),
                        size: size
                    )
                    .id(track.id)
                    .transition(.opacity)
                    .scaleEffect(shouldShrink ? 0.86 : 1.0)
                    .shadow(color: .black.opacity(shouldShrink ? 0.35 : 0.60), radius: shouldShrink ? 12 : 24, y: shouldShrink ? 6 : 12)
                    .animation(.spring(response: 0.42, dampingFraction: 0.78), value: player.isPlaying)
                    .animation(.easeInOut(duration: 0.32), value: track.id)

                case .vinylDisc:
                    VinylDiscStageView(track: track, size: size, isPlaying: player.isPlaying)
                        .id(track.id)
                        .transition(.opacity)
                        .scaleEffect(shouldShrink ? 0.86 : 1.0)
                        .animation(.spring(response: 0.42, dampingFraction: 0.78), value: player.isPlaying)

                case .neonFrame:
                    ArtworkView(
                        track: track,
                        cornerRadius: CGFloat(cfg.nowPlayingArtworkRadius),
                        size: size
                    )
                    .id(track.id)
                    .transition(.opacity)
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(cfg.nowPlayingArtworkRadius), style: .continuous)
                            .stroke(theme.accentColor.opacity(0.65), lineWidth: 1.5)
                    )
                    .shadow(color: theme.accentColor.opacity(shouldShrink ? 0.16 : 0.34), radius: shouldShrink ? 10 : 20)
                    .scaleEffect(shouldShrink ? 0.86 : 1.0)
                    .animation(.spring(response: 0.42, dampingFraction: 0.78), value: player.isPlaying)
                    .animation(.easeInOut(duration: 0.32), value: track.id)
                }
            }
        }
    }
}

// MARK: - Isolated Beat-Reactive Glow Behind Artwork (Pure RadialGradient, Zero Blur, Observes AudioBeatStore Only)

private struct CoverBeatGlowView: View {
    @ObservedObject private var beatStore = AudioBeatStore.shared

    let colors: [Color]
    let size: CGFloat
    let isPlaying: Bool
    let trackID: String

    var body: some View {
        let c1 = colors.first ?? Color(red: 0.25, green: 0.24, blue: 0.30)
        let c2 = colors.count > 1 ? colors[1] : c1.opacity(0.62)
        let c3 = colors.count > 2 ? colors[2] : c2.opacity(0.30)
        let intensity = isPlaying ? beatStore.beatIntensity : 0
        let pulseScale: CGFloat = 1.0 + intensity * 0.12
        let pulseOpacity: Double = isPlaying ? (0.44 + Double(intensity) * 0.36) : 0.24

        Circle()
            .fill(
                RadialGradient(
                    stops: [
                        .init(color: c1.opacity(0.86), location: 0.0),
                        .init(color: c2.opacity(0.56), location: 0.38),
                        .init(color: c3.opacity(0.24), location: 0.68),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: .center,
                    startRadius: size * 0.14,
                    endRadius: size * 0.84
                )
            )
            .frame(width: size * 1.66, height: size * 1.66)
            .scaleEffect(pulseScale)
            .opacity(pulseOpacity)
            .animation(.easeOut(duration: 0.14), value: beatStore.beatIntensity)
            .animation(.easeOut(duration: 0.42), value: isPlaying)
            .animation(.easeInOut(duration: 0.50), value: trackID)
            .allowsHitTesting(false)
    }
}

// MARK: - Conflict-Free Horizontal Swipe Recognizer for Artwork (Preserves Sheet Pull-Down)

private struct HorizontalArtworkSwipeInstaller: UIViewRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void
    let onCancelled: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChanged: onChanged, onEnded: onEnded, onCancelled: onCancelled)
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true
        view.coordinator = context.coordinator
        view.addGestureRecognizer(context.coordinator.panRecognizer)
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.onCancelled = onCancelled
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onChanged: (CGFloat) -> Void
        var onEnded: (CGFloat, CGFloat) -> Void
        var onCancelled: () -> Void

        lazy var panRecognizer: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.cancelsTouchesInView = false
            pan.delegate = self
            return pan
        }()

        init(
            onChanged: @escaping (CGFloat) -> Void,
            onEnded: @escaping (CGFloat, CGFloat) -> Void,
            onCancelled: @escaping () -> Void
        ) {
            self.onChanged = onChanged
            self.onEnded = onEnded
            self.onCancelled = onCancelled
            super.init()
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let t = pan.translation(in: view)
            let v = pan.velocity(in: view)
            switch pan.state {
            case .changed:
                onChanged(t.x)
            case .ended:
                onEnded(t.x, v.x)
            case .cancelled, .failed:
                onCancelled()
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else { return false }
            let v = pan.velocity(in: view)
            return abs(v.x) > abs(v.y) * 1.35 && abs(v.x) > 15
        }
    }
}

// MARK: - Dedicated Scrubber Observing PlaybackProgressStore Only

private struct NowPlayingScrubberView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var progressStore: PlaybackProgressStore

    @State private var isDraggingSlider = false
    @State private var dragValue: Double = 0

    var body: some View {
        let maxDur = max(progressStore.duration, 1)
        let current = isDraggingSlider ? dragValue : min(progressStore.currentTime, maxDur)
        let progress = min(max(current / maxDur, 0), 1)

        VStack(spacing: 6) {
            GeometryReader { geo in
                let barHeight: CGFloat = isDraggingSlider ? 9 : 5
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(isDraggingSlider ? Color.white : Color.white.opacity(0.88))
                        .frame(width: max(barHeight, geo.size.width * progress), height: barHeight)
                }
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDraggingSlider {
                                withAnimation(.easeOut(duration: 0.15)) {
                                    isDraggingSlider = true
                                }
                            }
                            let ratio = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                            dragValue = ratio * maxDur
                        }
                        .onEnded { value in
                            let ratio = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                            let target = ratio * maxDur
                            player.seek(to: target)
                            withAnimation(.easeOut(duration: 0.15)) {
                                isDraggingSlider = false
                            }
                        }
                )
            }
            .frame(height: 22)

            HStack {
                Text(formatTime(current))
                Spacer()
                Text("-" + formatTime(max(0, maxDur - current)))
            }
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.58))
        }
    }

    private func formatTime(_ sec: Double) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Dedicated Synced Lyrics Stage Observing PlaybackProgressStore Only

private struct NowPlayingLyricsStageView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var progressStore: PlaybackProgressStore
    @EnvironmentObject private var theme: ThemeManager

    let track: Track
    let height: CGFloat
    let currentLyrics: TrackLyrics?
    let isLoadingLyrics: Bool
    @Binding var preferredLyricsSource: LyricsSource?
    let onSelectSource: (LyricsSource) -> Void
    let onOpenManualSearch: () -> Void

    @State private var manualScrollUntil: Date = .distantPast

    private func activeLyricIndex(in lyrics: TrackLyrics) -> Int? {
        guard lyrics.isSynced else { return nil }
        let t = progressStore.currentTime + 0.15
        var idxFound: Int?
        for (idx, line) in lyrics.lines.enumerated() {
            if let time = line.timeSec, time <= t {
                idxFound = idx
            }
        }
        return idxFound
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(LyricsSource.allCases) { src in
                    let isSelected = (currentLyrics?.source ?? preferredLyricsSource ?? .lrclib) == src
                    Button {
                        preferredLyricsSource = src
                        onSelectSource(src)
                    } label: {
                        Text(src.rawValue)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(isSelected ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(isSelected ? Color.white : Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button {
                    onOpenManualSearch()
                } label: {
                    Label("Другой вариант", systemImage: "magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if isLoadingLyrics {
                Spacer()
                ProgressView("Ищем текст песни...")
                    .tint(.white)
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
            } else if let lyrics = currentLyrics, !lyrics.lines.isEmpty {
                let activeIdx = activeLyricIndex(in: lyrics)
                HStack(spacing: 6) {
                    Circle()
                        .fill(lyrics.isSynced ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(lyrics.isSynced ? "Синхронизация по таймингам • Нажми на строку для перемотки" : "Без таймингов — нажми LRCLIB или «Другой вариант»")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                    Spacer()
                }

                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if lyrics.isSynced {
                                Color.clear.frame(height: max(28, height * 0.22))
                            }
                            ForEach(Array(lyrics.lines.enumerated()), id: \.element.id) { idx, line in
                                let isActive = (activeIdx == idx)
                                let isPast = (activeIdx != nil && idx < activeIdx!)
                                Button {
                                    if let time = line.timeSec {
                                        theme.triggerHaptic(.light)
                                        player.seek(to: time)
                                        manualScrollUntil = .distantPast
                                    }
                                } label: {
                                    Text(line.text)
                                        .font(.system(size: isActive ? 23 : 18, weight: isActive ? .bold : .semibold))
                                        .foregroundStyle(
                                            lyrics.isSynced
                                                ? (isActive ? Color.white : Color.white.opacity(isPast ? 0.30 : 0.56))
                                                : Color.white.opacity(0.90)
                                        )
                                        .blur(radius: (lyrics.isSynced && isPast) ? 0.5 : 0)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, isActive ? 10 : 2)
                                        .padding(.vertical, isActive ? 6 : 2)
                                        .background(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(isActive ? Color.white.opacity(0.11) : Color.clear)
                                        )
                                        .shadow(color: isActive ? .white.opacity(0.28) : .clear, radius: 8)
                                        .animation(.spring(response: 0.36, dampingFraction: 0.85), value: activeIdx)
                                }
                                .buttonStyle(.plain)
                                .id(idx)
                            }
                            if lyrics.isSynced {
                                Color.clear.frame(height: max(40, height * 0.28))
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12).onChanged { _ in
                            manualScrollUntil = Date().addingTimeInterval(3.5)
                        }
                    )
                    .onAppear {
                        if let idx = activeIdx {
                            DispatchQueue.main.async {
                                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                    proxy.scrollTo(idx, anchor: .center)
                                }
                            }
                        }
                    }
                    .onChange(of: currentLyrics?.lines.count) { _, _ in
                        if let idx = activeLyricIndex(in: lyrics) {
                            DispatchQueue.main.async {
                                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                    proxy.scrollTo(idx, anchor: .center)
                                }
                            }
                        }
                    }
                    .onChange(of: activeIdx) { _, newIdx in
                        guard let idx = newIdx, Date() > manualScrollUntil else { return }
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            proxy.scrollTo(idx, anchor: .center)
                        }
                    }
                }
            } else {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 30))
                        .foregroundStyle(.white.opacity(0.55))
                    Text("Текст не найден")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Button("Найти вручную") {
                        onOpenManualSearch()
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.18), in: Capsule())
                }
                Spacer()
            }
        }
        .padding(16)
        .frame(height: height)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.7)
        )
    }
}

// MARK: - Pure GPU Vinyl Disc (CoreAnimation repeatForever, zero CPU frame wakeups)

private struct VinylDiscStageView: View {
    @Environment(\.scenePhase) private var scenePhase
    let track: Track
    let size: CGFloat
    let isPlaying: Bool

    @State private var isSpinning = false

    private var shouldSpin: Bool {
        isPlaying && scenePhase == .active
    }

    var body: some View {
        discBody
            .rotationEffect(.degrees(isSpinning ? 360 : 0))
            .onAppear { syncSpin(shouldSpin) }
            .onChange(of: shouldSpin) { _, active in syncSpin(active) }
    }

    private func syncSpin(_ active: Bool) {
        if active {
            isSpinning = false
            withAnimation(.linear(duration: 14).repeatForever(autoreverses: false)) {
                isSpinning = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.22)) {
                isSpinning = false
            }
        }
    }

    private var discBody: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(white: 0.16), Color(white: 0.05), Color(white: 0.14), Color(white: 0.04)],
                        center: .center,
                        startRadius: size * 0.13,
                        endRadius: size * 0.5
                    )
                )
                .frame(width: size, height: size)
                .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))

            ArtworkView(track: track, cornerRadius: size * 0.24, size: size * 0.48)

            Circle()
                .fill(Color.black)
                .frame(width: 18, height: 18)
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
        }
        .shadow(color: .black.opacity(0.6), radius: 22, y: 10)
    }
}

// MARK: - Apple Music Queue Sheet with Unique QueueItem IDs

struct QueueSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    @State private var addToPlaylistTrack: Track?

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        modePill(
                            title: player.shuffleMode == .smart ? "Умный микс" : "Перемешать",
                            icon: player.shuffleMode == .smart ? "sparkles" : "shuffle",
                            isActive: player.shuffleMode != .off
                        ) {
                            player.toggleShuffle()
                        }

                        modePill(
                            title: player.repeatMode == .one ? "Повтор 1" : "Повтор",
                            icon: player.repeatMode == .one ? "repeat.1" : "repeat",
                            isActive: player.repeatMode != .off
                        ) {
                            player.cycleRepeatMode()
                        }

                        modePill(
                            title: "Автоволна",
                            icon: "infinity",
                            isActive: player.isAutoplayEnabled
                        ) {
                            theme.triggerHaptic(.light)
                            player.isAutoplayEnabled.toggle()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)

                    let upNextStart = min(player.currentIndex + 1, player.queueItems.count)
                    let upNextItems = Array(player.queueItems[upNextStart...])

                    List {
                        if player.queueItems.indices.contains(player.currentIndex) {
                            let currentItem = player.queueItems[player.currentIndex]
                            Section("Сейчас играет") {
                                HStack(spacing: 12) {
                                    ArtworkView(track: currentItem.track, cornerRadius: 8, size: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(currentItem.track.title)
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(theme.accentColor)
                                            .lineLimit(1)
                                        Text(currentItem.track.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "waveform")
                                        .foregroundStyle(theme.accentColor)
                                }
                                .listRowBackground(Color.clear)
                                .contextMenu {
                                    Button {
                                        dismiss()
                                        navRouter.openArtist(for: currentItem.track, container: container)
                                    } label: {
                                        Label("Перейти к артисту", systemImage: "person.circle")
                                    }
                                }
                            }
                        }

                        Section("Далее в очереди (\(upNextItems.count))") {
                            ForEach(Array(upNextItems.enumerated()), id: \.element.id) { offset, item in
                                let realIndex = upNextStart + offset
                                Button {
                                    player.playQueueItem(at: realIndex)
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkView(track: item.track, cornerRadius: 8, size: 44)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 5) {
                                                if item.isSmartRecommendation {
                                                    Image(systemName: "sparkles")
                                                        .font(.system(size: 11, weight: .bold))
                                                        .foregroundStyle(theme.accentColor)
                                                }
                                                Text(item.track.title)
                                                    .font(.system(size: 14, weight: .medium))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                            }
                                            Text(item.track.artist)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if item.isSmartRecommendation {
                                            Button {
                                                addToPlaylistTrack = item.track
                                            } label: {
                                                Text("+ В плейлист")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(theme.accentColor)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                                    .background(theme.accentColor.opacity(0.16), in: Capsule())
                                            }
                                            .buttonStyle(.borderless)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(Color.clear)
                                .contextMenu {
                                    Button {
                                        dismiss()
                                        navRouter.openArtist(for: item.track, container: container)
                                    } label: {
                                        Label("Перейти к артисту", systemImage: "person.circle")
                                    }
                                }
                            }
                            .onDelete { offsets in
                                let mapped = IndexSet(offsets.map { $0 + upNextStart })
                                player.removeFromQueue(at: mapped)
                            }
                            .onMove { from, to in
                                let mappedFrom = IndexSet(from.map { $0 + upNextStart })
                                let mappedTo = to + upNextStart
                                player.moveInQueue(from: mappedFrom, to: mappedTo)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Очередь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .sheet(item: $addToPlaylistTrack) { track in
                AddToPlaylistSheet(track: track)
                    .environmentObject(container)
                    .environmentObject(theme)
            }
        }
    }

    private func modePill(title: String, icon: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(isActive ? theme.accentColor : theme.elevatedColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .foregroundStyle(isActive ? theme.onAccentColor : .secondary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Manual Lyrics Search & Candidate Picker Sheet

private struct LyricsSearchPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeManager

    let track: Track
    let onApplyLyrics: (TrackLyrics) -> Void

    @State private var artistQuery: String
    @State private var titleQuery: String
    @State private var candidates: [LyricsCandidate] = []
    @State private var isSearching = false
    @State private var hasSearchedOnce = false
    @State private var searchGeneration = 0
    @State private var applyingCandidateID: String?

    init(track: Track, onApplyLyrics: @escaping (TrackLyrics) -> Void) {
        self.track = track
        self.onApplyLyrics = onApplyLyrics
        let best = LyricsService.shared.bestLyricsQuery(for: track)
        _artistQuery = State(initialValue: best.artist)
        _titleQuery = State(initialValue: best.title)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                VStack(spacing: 12) {
                    searchForm
                        .padding(.horizontal, 16)
                        .padding(.top, 6)

                    if isSearching && candidates.isEmpty {
                        Spacer()
                        ProgressView("Ищем варианты...")
                            .tint(.white)
                            .foregroundStyle(theme.secondaryTextColor)
                        Spacer()
                    } else if candidates.isEmpty && hasSearchedOnce {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: "text.magnifyingglass")
                                .font(.system(size: 28))
                                .foregroundStyle(theme.secondaryTextColor)
                            Text("Подходящие тексты не найдены")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.primaryTextColor)
                            Text("Попробуй сократить название или оставить только трек")
                                .font(.caption)
                                .foregroundStyle(theme.secondaryTextColor)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                        Spacer()
                    } else {
                        ScrollView(showsIndicators: false) {
                            LazyVStack(spacing: 10) {
                                ForEach(candidates) { candidate in
                                    candidateRow(candidate)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 20)
                        }
                    }
                }
            }
            .navigationTitle("Другой вариант")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .task(id: track.id) {
                runSearch()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var searchForm: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("Исполнитель", text: $artistQuery)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { runSearch() }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.primaryTextColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 0.7)
                    )

                if !artistQuery.isEmpty {
                    Button {
                        artistQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                TextField("Название", text: $titleQuery)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { runSearch() }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.primaryTextColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 0.7)
                    )

                Button {
                    runSearch()
                } label: {
                    Group {
                        if isSearching {
                            ProgressView()
                                .tint(theme.onAccentColor)
                                .scaleEffect(0.85)
                        } else {
                            Text("Найти")
                                .font(.system(size: 13, weight: .bold))
                        }
                    }
                    .foregroundStyle(theme.onAccentColor)
                    .frame(minWidth: 72, minHeight: 36)
                    .background(theme.accentColor, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(titleQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.7)
        )
    }

    private func candidateRow(_ candidate: LyricsCandidate) -> some View {
        Button {
            applyCandidate(candidate)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(candidate.title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(theme.primaryTextColor)
                            .lineLimit(1)
                        Text(candidate.artist)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.secondaryTextColor)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    if applyingCandidateID == candidate.id {
                        ProgressView()
                            .scaleEffect(0.8)
                            .tint(.white)
                    }
                }

                HStack(spacing: 6) {
                    Text(candidate.source.rawValue)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(candidate.source == .lrclib ? Color.cyan : Color.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (candidate.source == .lrclib ? Color.cyan : Color.orange).opacity(0.16),
                            in: Capsule()
                        )

                    if candidate.isSynced {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(theme.offlineGreen)
                                .frame(width: 5, height: 5)
                            Text("Тайминги")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(theme.offlineGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(theme.offlineGreen.opacity(0.16), in: Capsule())
                    }

                    if let dur = candidate.duration, dur > 0 {
                        Text(formatDuration(dur))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(theme.secondaryTextColor)
                    }

                    Spacer()
                }

                if !candidate.previewLines.isEmpty {
                    Text(candidate.previewLines.joined(separator: "\n"))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.primaryTextColor.opacity(0.75))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
        .disabled(applyingCandidateID != nil)
    }

    private func runSearch() {
        let trimmedTitle = titleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        let trimmedArtist = artistQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let trackDuration = track.duration

        searchGeneration += 1
        let gen = searchGeneration
        isSearching = true

        Task.detached(priority: .utility) {
            let found = await LyricsService.shared.searchCandidates(
                artist: trimmedArtist,
                title: trimmedTitle,
                duration: trackDuration
            )
            await MainActor.run {
                guard searchGeneration == gen else { return }
                candidates = found
                isSearching = false
                hasSearchedOnce = true
            }
        }
    }

    private func applyCandidate(_ candidate: LyricsCandidate) {
        applyingCandidateID = candidate.id
        let trackID = track.id
        Task.detached(priority: .utility) {
            let applied = await LyricsService.shared.applyCandidate(candidate, for: trackID)
            await MainActor.run {
                theme.triggerHaptic(.light)
                onApplyLyrics(applied)
                dismiss()
            }
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
