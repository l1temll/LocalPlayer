import SwiftUI
import UIKit
import CoreImage

struct NowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    // Local sheet states so nested sheets open reliably on iOS
    @State private var showQueue = false
    @State private var showEqualizer = false
    @State private var pendingQueueArtistTrack: Track?
    @State private var inspectingTrack: Track?
    @State private var addToPlaylistTrack: Track?
    @State private var manualReplaceMode: ManualPlaylistTrackSearchSheet.Mode?
    @State private var replaceCandidatePlaylists: [Playlist] = []
    @State private var replaceTargetTrack: Track?
    @State private var showReplacePlaylistPicker = false

    // Lyrics & share states
    @State private var showLyrics = false
    @State private var currentLyrics: TrackLyrics?
    @State private var currentLyricsTrackID: String?
    @State private var isLoadingLyrics = false
    @State private var lyricsTask: Task<Void, Never>?
    @State private var lyricsGeneration: Int = 0
    @State private var preferredLyricsSource: LyricsSource? = nil
    @State private var lyricsPickerTrack: Track?
    @State private var isViewVisible = false
    @State private var shareItem: ShareSheetItem?
    @State private var activeSharedFileURL: URL?
    @State private var shareFallbackURL: URL?
    @State private var showShareFallbackAlert = false
    @State private var isPreparingShare = false
    @State private var shareTask: Task<Void, Never>?
    @State private var currentTrackHasPlaylists = false

    private var cfg: ThemeConfig { theme.config }

    private var activeGlowColors: [Color] {
        if !cfg.nowPlayingShowGlow || cfg.nowPlayingBackground == .pureOLED {
            return [Color.clear, Color.clear]
        }
        if cfg.nowPlayingGlowMode == .customColor {
            let custom = Color(hex: cfg.nowPlayingCustomGlowHex)
            return [custom, custom.opacity(0.62), custom.opacity(0.28)]
        }
        if cfg.nowPlayingGlowMode == .themeAccent || cfg.nowPlayingBackground == .accentGlow {
            return [theme.accentColor, theme.accentHighlightColor, theme.accentDeepColor]
        }
        // Dominant accent colors extracted from the current track's artwork (cached off main thread)
        if !player.artworkColors.isEmpty {
            return player.artworkColors
        }
        return [theme.accentColor, theme.accentHighlightColor, theme.accentDeepColor]
    }

    private var effectiveGlowIntensity: Double {
        guard cfg.nowPlayingShowGlow && cfg.nowPlayingBackground != .pureOLED else { return 0 }
        return min(max(cfg.nowPlayingGlowIntensity, 0), 1.8)
    }

    private var effectiveGlowSpread: Double {
        min(max(cfg.nowPlayingGlowSpread, 0.5), 1.6)
    }

    var body: some View {
        GeometryReader { geo in
            let hPad: CGFloat = 24
            let artworkSize = max(210, min(geo.size.width - (hPad * 2) - 24, geo.size.height * 0.38))

            Group {
                if let track = player.currentTrack {
                    VStack(spacing: 0) {
                        topBar(for: track)

                        Spacer(minLength: 8)

                        stageView(for: track, artworkSize: artworkSize)

                        Spacer(minLength: 8)

                        trackInfoRow(for: track)

                        if let err = player.lastError {
                            errorBanner(err)
                                .padding(.top, 10)
                        }

                        Spacer(minLength: 8)

                        NowPlayingScrubberView()

                        Spacer(minLength: 8)

                        transportControls

                        if cfg.showVolumeSlider {
                            Spacer(minLength: 8)
                            volumeRow
                        }

                        Spacer(minLength: 8)

                        bottomActionsBar(for: track)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 14)
                    .padding(.bottom, 12)
                    .padding(.horizontal, hPad)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .background {
                let currentTrack = player.currentTrack
                NowPlayingBackdropView(
                    glowColors: activeGlowColors,
                    coverColors: player.artworkColors,
                    backdropStyle: cfg.nowPlayingBackground,
                    glowIntensity: effectiveGlowIntensity,
                    glowSpread: effectiveGlowSpread,
                    backgroundColor: theme.backgroundColor,
                    isLightBackground: theme.isLightBackground,
                    artworkImage: player.currentArtworkImage,
                    artworkCacheKey: currentTrack.map { "\($0.id)|\($0.relativeArtworkPath ?? "")" } ?? ""
                )
                .animation(.easeInOut(duration: 0.45), value: currentTrack?.id)
            }
        }
        .sheet(isPresented: $showQueue, onDismiss: {
            if let track = pendingQueueArtistTrack {
                pendingQueueArtistTrack = nil
                navRouter.openArtist(for: track, container: container)
            }
        }) {
            QueueSheetView { track in
                pendingQueueArtistTrack = track
            }
            .environmentObject(container)
            .environmentObject(player)
            .environmentObject(theme)
            .environmentObject(navRouter)
        }
        .sheet(isPresented: $showEqualizer) {
            EqualizerSheet()
                .environmentObject(player)
                .environmentObject(AudioEffectsEngine.shared)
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
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 280_000_000)
                            manualReplaceMode = .replaceTrack(playlists: [pl], oldTrack: targetTrack)
                        }
                    }
                }
                if replaceCandidatePlaylists.count > 1 {
                    let allPlaylists = replaceCandidatePlaylists
                    Button("Во всех (\(allPlaylists.count))") {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 280_000_000)
                            manualReplaceMode = .replaceTrack(playlists: allPlaylists, oldTrack: targetTrack)
                        }
                    }
                }
            }
            Button("Отмена", role: .cancel) {}
        }
        .sheet(item: $lyricsPickerTrack) { pickerTrack in
            LyricsSearchPickerSheet(track: pickerTrack) { appliedLyrics in
                if player.currentTrack?.id == pickerTrack.id {
                    lyricsTask?.cancel()
                    lyricsGeneration += 1
                    currentLyrics = appliedLyrics
                    currentLyricsTrackID = pickerTrack.id
                    preferredLyricsSource = appliedLyrics.source
                    isLoadingLyrics = false
                }
            }
            .environmentObject(theme)
        }
        .sheet(item: $shareItem, onDismiss: {
            if let sharedURL = activeSharedFileURL {
                TrackShareService.removeShareDirectory(for: sharedURL)
                activeSharedFileURL = nil
            }
        }) { item in
            ShareActivitySheet(activityItems: item.activityItems)
        }
        .confirmationDialog(
            "Трек не скачан на устройство",
            isPresented: $showShareFallbackAlert,
            titleVisibility: .visible
        ) {
            if let fallbackURL = shareFallbackURL {
                Button("Поделиться ссылкой") {
                    shareFallbackURL = nil
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 280_000_000)
                        shareItem = ShareSheetItem(activityItems: [fallbackURL])
                    }
                }
            }
            Button("Отмена", role: .cancel) {
                shareFallbackURL = nil
            }
        } message: {
            Text("Сначала скачайте трек для отправки аудиофайлом, либо отправьте ссылку.")
        }
        .onAppear {
            isViewVisible = true
            AudioBeatStore.shared.setSensitivity(cfg.nowPlayingPulseSensitivity)
            syncBeatStore()
            refreshTrackPlaylistPresence(for: player.currentTrack)
        }
        .onDisappear {
            isViewVisible = false
            lyricsTask?.cancel()
            lyricsTask = nil
            shareTask?.cancel()
            shareTask = nil
            isPreparingShare = false
            syncBeatStore()
            navRouter.onNowPlayingDismissed()
        }
        .onChange(of: player.isPlaying) { _, _ in syncBeatStore() }
        .onChange(of: scenePhase) { _, _ in syncBeatStore() }
        .onChange(of: cfg.nowPlayingPulseToBeat) { _, _ in syncBeatStore() }
        .onChange(of: cfg.nowPlayingPulseSensitivity) { _, newVal in
            AudioBeatStore.shared.setSensitivity(newVal)
        }
        .onChange(of: cfg.nowPlayingShowGlow) { _, _ in syncBeatStore() }
        .onChange(of: cfg.nowPlayingCoverBorderEqualizer) { _, _ in syncBeatStore() }
        .onChange(of: cfg.nowPlayingBackground) { _, _ in syncBeatStore() }
        .onChange(of: player.currentTrack?.id) { _, _ in
            preferredLyricsSource = nil
            lyricsTask?.cancel()
            lyricsTask = nil
            currentLyrics = nil
            currentLyricsTrackID = nil
            isLoadingLyrics = false
            syncBeatStore()
            refreshTrackPlaylistPresence(for: player.currentTrack)
            if showLyrics, let t = player.currentTrack {
                fetchLyrics(for: t, source: nil)
            }
        }
    }

    private func syncBeatStore() {
        let wantsGlowPulse = cfg.nowPlayingShowGlow && cfg.nowPlayingPulseToBeat && cfg.nowPlayingBackground != .pureOLED
        let wantsBorderEq = cfg.nowPlayingCoverBorderEqualizer
        let shouldPulse = isViewVisible
            && player.isPlaying
            && scenePhase == .active
            && (wantsGlowPulse || wantsBorderEq)
        AudioBeatStore.shared.setBandsEnabled(shouldPulse && wantsBorderEq)
        AudioBeatStore.shared.updateState(
            isPlaying: shouldPulse,
            isNowPlayingVisible: shouldPulse,
            isSceneActive: scenePhase == .active,
            usesEngineTap: shouldPulse && player.isUsingEffectsEngine
        )
    }

    // MARK: - 1. Top Bar (Close, Centered Source & Offline Status, Menu)

    private func topBar(for track: Track) -> some View {
        HStack {
            Button {
                theme.triggerHaptic(.light)
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(LplayPalette.primaryText.opacity(0.92))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)

            Spacer(minLength: 8)

            VStack(spacing: 2) {
                Text(sourceHeaderLabel(for: track))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LplayPalette.primaryText)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Circle()
                        .fill(track.isAvailableOffline ? theme.offlineGreen : theme.accentColor)
                        .frame(width: 6, height: 6)

                    Text(offlineAndQualityLabel(for: track))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LplayPalette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
            }

            Spacer(minLength: 8)

            Button {
                shareTrack(track)
            } label: {
                Group {
                    if isPreparingShare {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(LplayPalette.primaryText.opacity(0.94))
                    }
                }
                .frame(width: 36, height: 36)
                .lplayGlassCircle(interactive: true)
            }
            .accessibilityLabel("Поделиться треком")
            .buttonStyle(.pressScale)
            .disabled(isPreparingShare)
        }
    }

    private func sourceHeaderLabel(for track: Track) -> String {
        if player.currentQueueItem?.isSmartRecommendation == true {
            return "Smart Shuffle"
        }
        if player.discoveredTrackIDs.contains(track.id) {
            return "Моя волна • Новое"
        }
        if player.activeWaveMode == .myWave {
            return "Моя волна"
        }
        switch track.sourceID {
        case "local": return "Локальный файл"
        case "soundcloud": return "SoundCloud"
        case "youtube": return "YouTube Music"
        default: return track.sourceBadge
        }
    }

    private func offlineAndQualityLabel(for track: Track) -> String {
        let badge = player.playbackBadge.trimmingCharacters(in: .whitespacesAndNewlines)
        if cfg.showQualityBadge, !badge.isEmpty {
            if badge.hasPrefix("Офлайн") || badge.hasPrefix("Поток") {
                if badge == "Офлайн", !track.format.isEmpty {
                    return "Офлайн • \(track.format.uppercased())"
                }
                return badge
            }
            let prefix = track.isAvailableOffline ? "Офлайн" : "Поток"
            return "\(prefix) • \(badge)"
        }
        return track.isAvailableOffline ? "Офлайн" : "Поток"
    }

    // MARK: - 2. Artwork Stage (Clean Rounded Cover, No Constant Blur/Pulse)

    @ViewBuilder
    private func stageView(for track: Track, artworkSize: CGFloat) -> some View {
        if showLyrics {
            NowPlayingLyricsStageView(
                track: track,
                height: max(230, artworkSize + 18),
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
            let shouldShrink = cfg.animateArtworkScaleOnPause && !player.isPlaying
            let cornerRadius = cfg.artworkPresentation == .vinylDisc
                ? artworkSize * 0.5
                : min(max(CGFloat(cfg.nowPlayingArtworkRadius), 14), 26)
            let haloPrimary = activeGlowColors.first ?? theme.accentColor
            let haloSecondary = activeGlowColors.count > 1 ? activeGlowColors[1] : theme.accentHighlightColor

            ArtworkStageContainer(
                artworkSize: artworkSize,
                springAnimation: theme.springAnimation,
                onNext: { player.nextTrack(userInitiated: true) },
                onPrevious: { player.previousTrack() }
            ) {
                artworkContent(for: track, size: artworkSize, cornerRadius: cornerRadius)
                    .frame(width: artworkSize, height: artworkSize)
                    .background {
                        if effectiveGlowIntensity > 0.01 {
                            CoverBeatGlowView(
                                primaryColor: haloPrimary,
                                secondaryColor: haloSecondary,
                                artworkSize: artworkSize,
                                intensity: effectiveGlowIntensity,
                                spread: effectiveGlowSpread,
                                pulseEnabled: cfg.nowPlayingPulseToBeat,
                                isPlaying: player.isPlaying,
                                shouldShrink: shouldShrink,
                                trackID: track.id
                            )
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                    )
                    .overlay {
                        if cfg.nowPlayingCoverBorderEqualizer {
                            CoverBorderEqualizerView(
                                size: artworkSize,
                                cornerRadius: cornerRadius,
                                primaryColor: haloPrimary,
                                secondaryColor: haloSecondary,
                                isPlaying: player.isPlaying
                            )
                        }
                    }
                    .scaleEffect(shouldShrink ? 0.90 : 1.0)
                    .animation(.spring(response: 0.38, dampingFraction: 0.80), value: player.isPlaying)
            }
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    @ViewBuilder
    private func artworkContent(for track: Track, size: CGFloat, cornerRadius: CGFloat) -> some View {
        switch cfg.artworkPresentation {
        case .appleSquare:
            ArtworkView(track: track, cornerRadius: cornerRadius, size: size)
                .id(track.id)

        case .vinylDisc:
            VinylDiscStageView(track: track, size: size, isPlaying: player.isPlaying)
                .id(track.id)

        case .neonFrame:
            ArtworkView(track: track, cornerRadius: cornerRadius, size: size)
                .id(track.id)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(theme.accentColor.opacity(0.60), lineWidth: 1.2)
                )
        }
    }

    // MARK: - 3. Track Title + Clickable Artist + Favorite & Menu

    private func trackInfoRow(for track: Track) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(track.displayTitle)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(LplayPalette.primaryText)
                    .lineLimit(1)

                Button {
                    theme.triggerHaptic(.light)
                    navRouter.openArtist(for: track, container: container)
                } label: {
                    Text(track.displayArtist)
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(LplayPalette.secondaryText)
                        .lineLimit(1)
                }
                .buttonStyle(.pressScale)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                Button {
                    container.toggleFavorite(track)
                } label: {
                    let isFav = container.isFavorite(track.id)
                    Image(systemName: isFav ? "star.fill" : "star")
                        .font(.system(size: 16, weight: .semibold))
                        .symbolEffect(.bounce, value: isFav)
                        .foregroundStyle(isFav ? theme.accentColor : LplayPalette.primaryText.opacity(0.88))
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.08), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                }
                .buttonStyle(.pressScale)

                Menu {
                    trackContextMenu(for: track)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(LplayPalette.primaryText.opacity(0.88))
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.08), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                }
            }
        }
    }

    @ViewBuilder
    private func trackContextMenu(for track: Track) -> some View {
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
            addToPlaylistTrack = track
        } label: {
            Label("Добавить в плейлист...", systemImage: "text.badge.plus")
        }

        if track.canStream {
            if track.isAvailableOffline {
                Button(role: .destructive) {
                    DownloadManager.shared.removeOfflineCopy(for: track)
                    container.showToast("Удалено из офлайна")
                } label: {
                    Label("Удалить из офлайна", systemImage: "trash")
                }
            } else {
                Button {
                    DownloadManager.shared.enqueue([track])
                    container.showToast("Добавлено в загрузки")
                } label: {
                    Label("Загрузить офлайн", systemImage: "arrow.down.circle")
                }
            }
        }

        Button {
            container.startWave(mode: .similar, seedTrack: track)
        } label: {
            Label("Создать станцию (Похожее)", systemImage: "dot.radiowaves.left.and.right")
        }

        if currentTrackHasPlaylists || player.currentPlaylistID != nil {
            Button {
                beginTrackReplacement(for: track)
            } label: {
                Label("Заменить трек в плейлисте", systemImage: "arrow.triangle.2.circlepath")
            }
        }
    }

    private func errorBanner(_ err: String) -> some View {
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

    // MARK: - 5. Transport Controls (Open White Icons, No Circle Around Pause)

    private var transportControls: some View {
        let currentID = player.currentTrack?.id
        let fb = currentID.map { container.feedback(for: $0) } ?? .neutral

        return HStack(spacing: 0) {
            if cfg.showFeedbackButtons, let trackID = currentID {
                Button {
                    container.toggleDislike(trackID: trackID)
                } label: {
                    Image(systemName: fb == .disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(fb == .disliked ? theme.dangerColor : Color.white.opacity(0.48))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressScale)
                .accessibilityLabel("Не нравится")

                Spacer(minLength: 8)
            } else {
                Spacer(minLength: 8)
            }

            Button {
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)

            Spacer(minLength: 14)

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    if player.isLoadingStream {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.3)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 44, weight: .bold))
                            .foregroundStyle(LplayPalette.primaryText)
                    }
                }
                .frame(width: 58, height: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)

            Spacer(minLength: 14)

            Button {
                player.nextTrack(userInitiated: true)
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)

            if cfg.showFeedbackButtons, let trackID = currentID {
                Spacer(minLength: 8)

                Button {
                    container.toggleLike(trackID: trackID)
                } label: {
                    Image(systemName: fb == .liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .font(.system(size: 19, weight: .semibold))
                        .symbolEffect(.bounce, value: fb == .liked)
                        .foregroundStyle(fb == .liked ? theme.accentColor : Color.white.opacity(0.48))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressScale)
                .accessibilityLabel("Нравится")
            } else {
                Spacer(minLength: 8)
            }
        }
    }

    // MARK: - 6. Volume Slider

    private var volumeRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.55))
            SystemVolumeBar()
                .frame(height: 26)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.55))
        }
    }

    // MARK: - 7. Bottom Row of 5 Open Icons (Evenly Spaced, Clean Obsidian Surface)

    private func bottomActionsBar(for track: Track) -> some View {
        HStack(spacing: 0) {
            Button {
                inspectingTrack = track
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .frame(width: 40, height: 34)
                    .contentShape(Rectangle())
            }

            Spacer()

            EqualizerToolbarButton {
                showEqualizer = true
            }

            Spacer()

            Button {
                theme.triggerHaptic(.light)
                withAnimation(theme.springAnimation) {
                    showLyrics.toggle()
                }
                if showLyrics {
                    if currentLyricsTrackID != track.id || (currentLyrics == nil && !isLoadingLyrics) {
                        fetchLyrics(for: track, source: preferredLyricsSource)
                    }
                }
            } label: {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(showLyrics ? theme.accentColor : Color.white.opacity(0.78))
                    .frame(width: 40, height: 34)
                    .contentShape(Rectangle())
            }

            if cfg.showAirPlayButton {
                Spacer()
                AirPlayRouteButton(
                    tintColor: UIColor.white.withAlphaComponent(0.78),
                    activeTintColor: UIColor(theme.accentColor)
                )
                .frame(width: 40, height: 34)
            }

            Spacer()

            Button {
                showQueue = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(player.isAutoplayEnabled ? theme.accentColor : Color.white.opacity(0.78))
                    if player.isAutoplayEnabled {
                        Image(systemName: "infinity")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(theme.accentColor)
                            .offset(x: 9, y: -5)
                    }
                }
                .frame(width: 40, height: 34)
                .contentShape(Rectangle())
            }
        }
    }

    // MARK: - Helpers

    private func shareTrack(_ track: Track) {
        guard !isPreparingShare else { return }
        theme.triggerHaptic(.light)
        isPreparingShare = true
        shareTask?.cancel()
        shareTask = Task { [track] in
            let result = await TrackShareService.shared.prepareShareItem(for: track)
            guard !Task.isCancelled else {
                await MainActor.run { isPreparingShare = false }
                return
            }
            await MainActor.run {
                isPreparingShare = false
                switch result {
                case .file(let url):
                    activeSharedFileURL = url
                    shareItem = ShareSheetItem(activityItems: [url])
                case .notDownloaded(let fallbackURL):
                    if let fallbackURL {
                        shareFallbackURL = fallbackURL
                        showShareFallbackAlert = true
                    } else if track.sourceID == "local" {
                        container.showToast("Локальный файл не найден на устройстве")
                    } else {
                        container.showToast("Сначала скачайте трек для отправки файлом")
                    }
                }
            }
        }
    }

    private func refreshTrackPlaylistPresence(for track: Track?) {
        guard let track else {
            currentTrackHasPlaylists = false
            return
        }
        if player.currentPlaylistID != nil {
            currentTrackHasPlaylists = true
            return
        }
        let targetID = track.id
        Task.detached(priority: .utility) {
            let hasAny = !DatabaseManager.shared.fetchPlaylistsContaining(trackID: targetID).isEmpty
            await MainActor.run {
                guard player.currentTrack?.id == targetID else { return }
                currentTrackHasPlaylists = hasAny
            }
        }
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

    private func fetchLyrics(for track: Track, source: LyricsSource?, customQuery: String? = nil, forceRefresh: Bool = false) {
        lyricsTask?.cancel()
        lyricsGeneration += 1
        let gen = lyricsGeneration
        let targetID = track.id
        isLoadingLyrics = true
        lyricsTask = Task {
            let result = await Task.detached(priority: .utility) {
                await LyricsService.shared.loadLyrics(
                    for: track,
                    preferredSource: source,
                    customQuery: customQuery,
                    forceRefresh: forceRefresh
                )
            }.value
            guard !Task.isCancelled, lyricsGeneration == gen, player.currentTrack?.id == targetID else { return }
            currentLyrics = result
            currentLyricsTrackID = targetID
            isLoadingLyrics = false
        }
    }
}

// MARK: - Isolated Toolbar & Artwork Stage Containers

private struct EqualizerToolbarButton: View {
    @ObservedObject private var effects = AudioEffectsEngine.shared
    @EnvironmentObject private var theme: ThemeManager
    let action: () -> Void

    var body: some View {
        Button {
            theme.triggerHaptic(.light)
            action()
        } label: {
            Image(systemName: "slider.vertical.3")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(effects.config.isEffectActive ? theme.accentColor : Color.white.opacity(0.78))
                .frame(width: 40, height: 34)
                .contentShape(Rectangle())
        }
    }
}

private struct ArtworkStageContainer<Content: View>: View {
    let artworkSize: CGFloat
    let springAnimation: Animation
    let onNext: () -> Void
    let onPrevious: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var artworkDragX: CGFloat = 0

    var body: some View {
        ZStack {
            content()
                .offset(x: artworkDragX)
        }
        .frame(width: artworkSize, height: artworkSize)
        .overlay(
            HorizontalArtworkSwipeInstaller(
                onChanged: { dx in
                    artworkDragX = dx * 0.45
                },
                onEnded: { dx, vx in
                    if dx < -55 || vx < -420 {
                        withAnimation(springAnimation) { artworkDragX = 0 }
                        onNext()
                    } else if dx > 55 || vx > 420 {
                        withAnimation(springAnimation) { artworkDragX = 0 }
                        onPrevious()
                    } else {
                        withAnimation(springAnimation) { artworkDragX = 0 }
                    }
                },
                onCancelled: {
                    withAnimation(springAnimation) { artworkDragX = 0 }
                }
            )
        )
    }
}

// MARK: - Isolated Pure-GPU Beat-Reactive Cover Glow (Zero Offscreen Shadows, 60 FPS)

private struct CoverBeatGlowView: View {
    @ObservedObject private var beatStore = AudioBeatStore.shared

    let primaryColor: Color
    let secondaryColor: Color
    let artworkSize: CGFloat
    let intensity: Double
    let spread: Double
    let pulseEnabled: Bool
    let isPlaying: Bool
    let shouldShrink: Bool
    let trackID: String

    @State private var idleBreathe = false

    private var shouldIdleBreathe: Bool {
        isPlaying && pulseEnabled && !beatStore.hasRealAudioSignal
    }

    var body: some View {
        let hasReal = beatStore.hasRealAudioSignal && pulseEnabled && isPlaying
        let punch = hasReal ? Double(beatStore.beatPunch) : 0
        let bass = hasReal ? Double(beatStore.bassLevel) : 0

        let haloSize = artworkSize * max(1.65, 1.48 + 0.25 * spread)
        let intensityScale = min(max(intensity, 0.35), 1.40)

        let computedScale: CGFloat = {
            if shouldShrink { return 1.0 }
            if hasReal { return 1.0 + CGFloat(punch) * 0.22 }
            if shouldIdleBreathe { return idleBreathe ? 1.06 : 0.98 }
            return 1.0
        }()

        let computedOpacity: Double = {
            if shouldShrink { return 0.38 }
            if hasReal { return min(1.0, (0.62 + punch * 0.38) * intensityScale) }
            if shouldIdleBreathe { return min(1.0, (idleBreathe ? 0.82 : 0.64) * intensityScale) }
            return min(1.0, 0.68 * intensityScale)
        }()

        let bloomScale: CGFloat = hasReal
            ? (1.0 + CGFloat(min(1.0, bass * 0.6 + punch * 0.5)) * 0.24)
            : (shouldIdleBreathe ? (idleBreathe ? 1.08 : 0.97) : 1.0)

        let bloomOpacity: Double = shouldShrink
            ? 0.24
            : min(0.90, (hasReal ? (0.46 + (bass * 0.30 + punch * 0.24)) : 0.50) * intensityScale)

        ZStack {
            // Wide ambient color bloom behind the artwork
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: primaryColor.opacity(0.75), location: 0.0),
                            .init(color: secondaryColor.opacity(0.48), location: 0.42),
                            .init(color: primaryColor.opacity(0.16), location: 0.74),
                            .init(color: .clear, location: 1.0)
                        ],
                        center: .center,
                        startRadius: artworkSize * 0.16,
                        endRadius: haloSize * 0.58
                    )
                )
                .frame(width: haloSize * 1.16, height: haloSize * 1.16)
                .scaleEffect(bloomScale)
                .opacity(bloomOpacity)

            // Vivid core halo directly behind the cover edges (pure GPU RadialGradient, 0 offscreen shadow)
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: primaryColor.opacity(0.98), location: 0.0),
                            .init(color: primaryColor.opacity(0.86), location: 0.36),
                            .init(color: secondaryColor.opacity(0.54), location: 0.64),
                            .init(color: .clear, location: 1.0)
                        ],
                        center: .center,
                        startRadius: artworkSize * 0.22,
                        endRadius: haloSize * 0.50
                    )
                )
                .frame(width: haloSize, height: haloSize)
                .scaleEffect(computedScale)
                .opacity(computedOpacity)
        }
        .animation(.easeInOut(duration: 0.45), value: trackID)
        .onAppear { syncIdleBreathe(shouldIdleBreathe) }
        .onChange(of: shouldIdleBreathe) { _, active in syncIdleBreathe(active) }
        .allowsHitTesting(false)
    }

    private func syncIdleBreathe(_ active: Bool) {
        if active {
            idleBreathe = false
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                idleBreathe = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.35)) {
                idleBreathe = false
            }
        }
    }
}

// MARK: - Lightweight Smooth Liquid Spectrum Contour (Real PCM Only, 2 Batched Paths)

@MainActor
private enum PerimeterSampleCache {
    struct Sample {
        let point: CGPoint
        let normal: CGPoint
    }

    private static var cache: [String: [Sample]] = [:]

    static func samples(size: CGFloat, cornerRadius: CGFloat, count: Int) -> [Sample] {
        let key = "\(Int(round(size * 10)))|\(Int(round(cornerRadius * 10)))|\(count)"
        if let existing = cache[key] {
            return existing
        }
        let r = min(max(cornerRadius, 0), size * 0.5)
        let straight = max(0, size - 2 * r)
        let arcLen = (.pi * 0.5) * r
        let perimeter = max(4.0 * straight + 4.0 * arcLen, 1)
        let step = perimeter / Double(count)

        var built: [Sample] = []
        built.reserveCapacity(count)
        for i in 0..<count {
            let (pt, normal) = computeSample(
                distance: Double(i) * step,
                size: size,
                radius: r,
                straight: straight,
                arcLen: arcLen
            )
            built.append(Sample(point: pt, normal: normal))
        }
        if cache.count >= 24 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = built
        return built
    }

    private static func computeSample(
        distance rawD: Double,
        size: CGFloat,
        radius r: CGFloat,
        straight: CGFloat,
        arcLen: Double
    ) -> (CGPoint, CGPoint) {
        let s = Double(size)
        let rad = Double(r)
        let st = Double(straight)
        var d = rawD

        // Top edge (left to right)
        if d <= st {
            return (CGPoint(x: rad + d, y: 0), CGPoint(x: 0, y: -1))
        }
        d -= st

        // Top-right corner
        if d <= arcLen {
            let a = -.pi * 0.5 + (arcLen > 0 ? (d / rad) : 0)
            let cx = s - rad
            let cy = rad
            return (
                CGPoint(x: cx + rad * cos(a), y: cy + rad * sin(a)),
                CGPoint(x: cos(a), y: sin(a))
            )
        }
        d -= arcLen

        // Right edge (top to bottom)
        if d <= st {
            return (CGPoint(x: s, y: rad + d), CGPoint(x: 1, y: 0))
        }
        d -= st

        // Bottom-right corner
        if d <= arcLen {
            let a = arcLen > 0 ? (d / rad) : 0
            let cx = s - rad
            let cy = s - rad
            return (
                CGPoint(x: cx + rad * cos(a), y: cy + rad * sin(a)),
                CGPoint(x: cos(a), y: sin(a))
            )
        }
        d -= arcLen

        // Bottom edge (right to left)
        if d <= st {
            return (CGPoint(x: s - rad - d, y: s), CGPoint(x: 0, y: 1))
        }
        d -= st

        // Bottom-left corner
        if d <= arcLen {
            let a = .pi * 0.5 + (arcLen > 0 ? (d / rad) : 0)
            let cx = rad
            let cy = s - rad
            return (
                CGPoint(x: cx + rad * cos(a), y: cy + rad * sin(a)),
                CGPoint(x: cos(a), y: sin(a))
            )
        }
        d -= arcLen

        // Left edge (bottom to top)
        if d <= st {
            return (CGPoint(x: 0, y: s - rad - d), CGPoint(x: -1, y: 0))
        }
        d -= st

        // Top-left corner
        let a = .pi + (arcLen > 0 ? (d / rad) : 0)
        let cx = rad
        let cy = rad
        return (
            CGPoint(x: cx + rad * cos(a), y: cy + rad * sin(a)),
            CGPoint(x: cos(a), y: sin(a))
        )
    }
}

private struct CoverBorderEqualizerView: View {
    @ObservedObject private var beatStore = AudioBeatStore.shared

    let size: CGFloat
    let cornerRadius: CGFloat
    let primaryColor: Color
    let secondaryColor: Color
    let isPlaying: Bool

    private let sampleCount = 72
    private let outerMargin: CGFloat = 22

    var body: some View {
        if isPlaying && beatStore.hasRealAudioSignal {
            let totalSize = size + outerMargin * 2
            let punch = Double(beatStore.beatPunch)
            let bass = Double(beatStore.bassLevel)
            let rawBands = beatStore.bands
            let cachedSamples = PerimeterSampleCache.samples(size: size, cornerRadius: cornerRadius, count: sampleCount)

            Canvas { context, _ in
                let inset = outerMargin

                var amps = [CGFloat](repeating: 0, count: sampleCount)
                let bandCount = rawBands.count
                if bandCount > 0 {
                    let halfSamples = sampleCount / 2
                    for i in 0..<sampleCount {
                        let distFromTop = i <= halfSamples ? i : (sampleCount - i)
                        let normPos = Double(distFromTop) / Double(max(halfSamples, 1))
                        let bandFloat = (1.0 - normPos) * Double(bandCount - 1)
                        let b0 = max(0, min(bandCount - 1, Int(floor(bandFloat))))
                        let b1 = max(0, min(bandCount - 1, b0 + 1))
                        let frac = CGFloat(bandFloat - Double(b0))
                        let val = rawBands[b0] * (1.0 - frac) + rawBands[b1] * frac
                        amps[i] = min(1.0, val * 0.85 + CGFloat(punch * 0.25 + bass * 0.12))
                    }
                }

                var points: [CGPoint] = []
                points.reserveCapacity(sampleCount)
                let baseGap: CGFloat = 2.0
                let maxWaveHeight: CGFloat = 13.0

                for i in 0..<sampleCount {
                    let smoothed = amps[(i - 1 + sampleCount) % sampleCount] * 0.25
                        + amps[i] * 0.50
                        + amps[(i + 1) % sampleCount] * 0.25
                    let sample = cachedSamples[i]
                    let offset = baseGap + smoothed * maxWaveHeight
                    points.append(CGPoint(
                        x: sample.point.x + inset + sample.normal.x * offset,
                        y: sample.point.y + inset + sample.normal.y * offset
                    ))
                }

                let wavePath = buildClosedSmoothPath(points: points)

                // Pass 1: Soft outer luminous glow
                context.stroke(
                    wavePath,
                    with: .color(primaryColor.opacity(0.28 + punch * 0.40)),
                    style: StrokeStyle(lineWidth: 5.5, lineCap: .round, lineJoin: .round)
                )

                // Pass 2: Crisp vivid inner spectrum contour
                context.stroke(
                    wavePath,
                    with: .color(secondaryColor.opacity(0.75 + punch * 0.25)),
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                )
            }
            .frame(width: totalSize, height: totalSize)
            .allowsHitTesting(false)
        }
    }

    private func buildClosedSmoothPath(points: [CGPoint]) -> Path {
        var path = Path()
        let count = points.count
        guard count >= 3 else { return path }

        let last = points[count - 1]
        let first = points[0]
        path.move(to: CGPoint(x: (last.x + first.x) * 0.5, y: (last.y + first.y) * 0.5))

        for i in 0..<count {
            let curr = points[i]
            let next = points[(i + 1) % count]
            let mid = CGPoint(x: (curr.x + next.x) * 0.5, y: (curr.y + next.y) * 0.5)
            path.addQuadCurve(to: mid, control: curr)
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - Static Accent Atmospheric Backdrop (Off-Main Cached CIGaussianBlur, Zero Fullscreen Blur Passes)

private enum BlurredArtworkCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 8
        return c
    }()

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    static func cached(forKey key: String) -> UIImage? {
        guard !key.isEmpty else { return nil }
        return cache.object(forKey: key as NSString)
    }

    static func blurredImage(from image: UIImage, key: String) -> UIImage? {
        if let existing = cached(forKey: key) {
            return existing
        }
        let targetSize = CGSize(width: 128, height: 128)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let downsampled = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let ciInput = CIImage(image: downsampled),
              let filter = CIFilter(name: "CIGaussianBlur") else {
            return downsampled
        }
        let extent = ciInput.extent
        filter.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(18.0, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: extent),
              let cgImage = ciContext.createCGImage(output, from: extent) else {
            return downsampled
        }
        let result = UIImage(cgImage: cgImage)
        if !key.isEmpty {
            cache.setObject(result, forKey: key as NSString)
        }
        return result
    }
}

private struct NowPlayingBackdropView: View {
    let glowColors: [Color]
    let coverColors: [Color]
    let backdropStyle: NowPlayingBackdropStyle
    let glowIntensity: Double
    let glowSpread: Double
    let backgroundColor: Color
    let isLightBackground: Bool
    let artworkImage: UIImage?
    var artworkCacheKey: String = ""

    @State private var blurredArtwork: (key: String, image: UIImage)?

    private var displayedBlurredArtwork: UIImage? {
        if let current = blurredArtwork, current.key == artworkCacheKey {
            return current.image
        }
        return BlurredArtworkCache.cached(forKey: artworkCacheKey)
    }

    var body: some View {
        let primary = glowColors.first ?? Color.clear
        let secondary = glowColors.count > 1 ? glowColors[1] : primary.opacity(0.75)
        let tertiary = glowColors.count > 2 ? glowColors[2] : primary.opacity(0.45)
        let coverPrimary = coverColors.first ?? primary
        let coverSecondary = coverColors.count > 1 ? coverColors[1] : coverPrimary.opacity(0.78)
        let coverTertiary = coverColors.count > 2 ? coverColors[2] : coverSecondary.opacity(0.55)
        let intensity = min(max(glowIntensity, 0), 1.8)
        let spread = min(max(glowSpread, 0.5), 1.6)
        let blurTaskID = (backdropStyle == .blurredArtwork && !artworkCacheKey.isEmpty)
            ? "\(artworkCacheKey)|\(artworkImage != nil)"
            : ""

        ZStack {
            LinearGradient(
                colors: [backgroundColor, isLightBackground ? backgroundColor : LplayPalette.obsidianBottom],
                startPoint: .top,
                endPoint: .bottom
            )

            switch backdropStyle {
            case .pureOLED:
                Color.clear

            case .fullCoverColor:
                LinearGradient(
                    stops: [
                        .init(color: coverPrimary.opacity(0.72), location: 0.0),
                        .init(color: coverSecondary.opacity(0.58), location: 0.44),
                        .init(color: coverTertiary.opacity(0.46), location: 0.78),
                        .init(color: Color.black.opacity(0.68), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                RadialGradient(
                    stops: [
                        .init(color: coverSecondary.opacity(0.48), location: 0.0),
                        .init(color: coverPrimary.opacity(0.24), location: 0.55),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: UnitPoint(x: 0.85, y: 0.16),
                    startRadius: 10,
                    endRadius: 380 * spread
                )

                if intensity > 0.01 {
                    RadialGradient(
                        stops: [
                            .init(color: primary.opacity(min(0.44 * intensity, 0.74)), location: 0.0),
                            .init(color: secondary.opacity(min(0.24 * intensity, 0.45)), location: 0.48),
                            .init(color: .clear, location: 1.0)
                        ],
                        center: UnitPoint(x: 0.5, y: 0.34),
                        startRadius: 16,
                        endRadius: 300 * spread
                    )
                }

            case .blurredArtwork:
                if let img = displayedBlurredArtwork {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .opacity(0.32)
                        .clipped()
                }
                if intensity > 0.01 {
                    RadialGradient(
                        stops: [
                            .init(color: primary.opacity(min(0.36 * intensity, 0.64)), location: 0.0),
                            .init(color: secondary.opacity(min(0.18 * intensity, 0.36)), location: 0.50),
                            .init(color: .clear, location: 1.0)
                        ],
                        center: UnitPoint(x: 0.5, y: 0.32),
                        startRadius: 20,
                        endRadius: 340 * spread
                    )
                }

            case .dynamicCoverMesh, .pulsingEqualizer, .accentGlow:
                if intensity > 0.01 {
                    // Moderate, smooth purple-lavender radial glow behind artwork fading cleanly into #05050A
                    RadialGradient(
                        stops: [
                            .init(color: primary.opacity(min(0.40 * intensity, 0.70)), location: 0.0),
                            .init(color: secondary.opacity(min(0.24 * intensity, 0.45)), location: 0.30),
                            .init(color: tertiary.opacity(min(0.14 * intensity, 0.28)), location: 0.56),
                            .init(color: tertiary.opacity(min(0.05 * intensity, 0.12)), location: 0.80),
                            .init(color: .clear, location: 1.0)
                        ],
                        center: UnitPoint(x: 0.5, y: 0.34),
                        startRadius: 16,
                        endRadius: 340 * spread
                    )

                    // Subtle upper-right lavender sheen
                    RadialGradient(
                        stops: [
                            .init(color: primary.opacity(min(0.20 * intensity, 0.36)), location: 0.0),
                            .init(color: tertiary.opacity(min(0.07 * intensity, 0.16)), location: 0.50),
                            .init(color: .clear, location: 1.0)
                        ],
                        center: UnitPoint(x: 0.80, y: 0.12),
                        startRadius: 8,
                        endRadius: 250 * spread
                    )
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task(id: blurTaskID) {
            guard backdropStyle == .blurredArtwork, !artworkCacheKey.isEmpty else { return }
            if let cached = BlurredArtworkCache.cached(forKey: artworkCacheKey) {
                blurredArtwork = (key: artworkCacheKey, image: cached)
                return
            }
            guard let sourceImage = artworkImage else { return }
            let key = artworkCacheKey
            let generated = await Task.detached(priority: .utility) {
                BlurredArtworkCache.blurredImage(from: sourceImage, key: key)
            }.value
            guard !Task.isCancelled, let generated else { return }
            blurredArtwork = (key: key, image: generated)
        }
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
    @State private var pendingSeekTarget: Double?
    @State private var pendingSeekClearTask: Task<Void, Never>?

    var body: some View {
        let maxDur = max(progressStore.duration, 1)
        let current = isDraggingSlider
            ? dragValue
            : (pendingSeekTarget.map { min($0, maxDur) } ?? min(progressStore.currentTime, maxDur))
        let progress = min(max(current / maxDur, 0), 1)

        VStack(spacing: 6) {
            GeometryReader { geo in
                let barHeight: CGFloat = isDraggingSlider ? 7.5 : 4.5
                let fillWidth = max(barHeight, geo.size.width * progress)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.20))
                        .frame(height: barHeight)

                    Capsule()
                        .fill(LplayPalette.primaryText.opacity(0.92))
                        .frame(width: fillWidth, height: barHeight)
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
                            pendingSeekTarget = target
                            pendingSeekClearTask?.cancel()
                            pendingSeekClearTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 600_000_000)
                                guard !Task.isCancelled else { return }
                                pendingSeekTarget = nil
                            }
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
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(LplayPalette.secondaryText)
        }
        .onChange(of: progressStore.currentTime) { _, newTime in
            if let target = pendingSeekTarget, abs(newTime - target) < 0.75 {
                pendingSeekClearTask?.cancel()
                pendingSeekClearTask = nil
                pendingSeekTarget = nil
            }
        }
        .onDisappear {
            pendingSeekClearTask?.cancel()
            pendingSeekClearTask = nil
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
        guard lyrics.isSynced, !lyrics.lines.isEmpty else { return nil }
        let t = progressStore.currentTime + 0.15
        let lines = lyrics.lines
        var lo = 0
        var hi = lines.count - 1
        var best: Int? = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            guard let midTime = lines[mid].timeSec else {
                var idxFound: Int?
                for (idx, line) in lines.enumerated() {
                    if let time = line.timeSec, time <= t {
                        idxFound = idx
                    }
                }
                return idxFound
            }
            if midTime <= t {
                best = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return best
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
                                    LyricLineRowView(
                                        text: line.text,
                                        isSynced: lyrics.isSynced,
                                        isActive: isActive,
                                        isPast: isPast
                                    )
                                    .equatable()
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
                    .onChange(of: "\(currentLyrics?.source.rawValue ?? "")|\(currentLyrics?.lines.count ?? 0)") { _, _ in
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
        .lplayCalmSurface(cornerRadius: 20)
    }
}

private struct LyricLineRowView: View, Equatable {
    let text: String
    let isSynced: Bool
    let isActive: Bool
    let isPast: Bool

    var body: some View {
        Text(text)
            .font(.system(size: isActive ? 23 : 18, weight: isActive ? .bold : .semibold))
            .foregroundStyle(
                isSynced
                    ? (isActive ? Color.white : Color.white.opacity(isPast ? 0.30 : 0.56))
                    : Color.white.opacity(0.90)
            )
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, isActive ? 10 : 2)
            .padding(.vertical, isActive ? 6 : 2)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isActive ? Color.white.opacity(0.11) : Color.clear)
            )
            .animation(.spring(response: 0.36, dampingFraction: 0.85), value: isActive)
    }
}

// MARK: - Pure GPU Vinyl Disc Stage

private struct VinylDiscStageView: View {
    @Environment(\.scenePhase) private var scenePhase
    let track: Track
    let size: CGFloat
    let isPlaying: Bool

    @State private var accumulatedAngle: Double = 0
    @State private var spinStartDate: Date? = nil

    private let degreesPerSecond: Double = 360.0 / 14.0

    private var shouldSpin: Bool {
        isPlaying && scenePhase == .active
    }

    var body: some View {
        TimelineView(.animation(paused: !shouldSpin)) { context in
            let liveAngle: Double = {
                if let start = spinStartDate {
                    let elapsed = max(0, context.date.timeIntervalSince(start))
                    return accumulatedAngle + elapsed * degreesPerSecond
                }
                return accumulatedAngle
            }()
            discBody
                .rotationEffect(.degrees(liveAngle.truncatingRemainder(dividingBy: 360)))
        }
        .onAppear {
            if shouldSpin {
                spinStartDate = Date()
            }
        }
        .onChange(of: shouldSpin) { _, active in
            if active {
                if spinStartDate == nil {
                    spinStartDate = Date()
                }
            } else {
                if let start = spinStartDate {
                    let elapsed = max(0, Date().timeIntervalSince(start))
                    accumulatedAngle = (accumulatedAngle + elapsed * degreesPerSecond)
                        .truncatingRemainder(dividingBy: 360)
                    spinStartDate = nil
                }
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
    }
}

// MARK: - Queue Sheet

struct QueueSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    var onOpenArtist: ((Track) -> Void)? = nil

    @State private var addToPlaylistTrack: Track?

    private func openArtist(for track: Track) {
        if let onOpenArtist {
            onOpenArtist(track)
            dismiss()
        } else {
            dismiss()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 280_000_000)
                navRouter.openArtist(for: track, container: container)
            }
        }
    }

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

                    let upNextStart = max(0, min(player.currentIndex + 1, player.queueItems.count))
                    let upNextItems = Array(player.queueItems[upNextStart...])

                    List {
                        if player.queueItems.indices.contains(player.currentIndex) {
                            let currentItem = player.queueItems[player.currentIndex]
                            Section("Сейчас играет") {
                                HStack(spacing: 12) {
                                    ArtworkView(track: currentItem.track, cornerRadius: 8, size: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(currentItem.track.displayTitle)
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(theme.accentColor)
                                            .lineLimit(1)
                                        Text(currentItem.track.displayArtist)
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
                                        openArtist(for: currentItem.track)
                                    } label: {
                                        Label("Перейти к артисту", systemImage: "person.circle")
                                    }
                                }
                            }
                        }

                        Section("Далее в очереди (\(upNextItems.count))") {
                            ForEach(Array(upNextItems.enumerated()), id: \.element.id) { offset, item in
                                let realIndex = upNextStart + offset
                                HStack(spacing: 12) {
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
                                                    Text(item.track.displayTitle)
                                                        .font(.system(size: 14, weight: .medium))
                                                        .foregroundStyle(.white)
                                                        .lineLimit(1)
                                                }
                                                Text(item.track.displayArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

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
                                .listRowBackground(Color.clear)
                                .contextMenu {
                                    Button {
                                        openArtist(for: item.track)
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
    @State private var searchTask: Task<Void, Never>?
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
            .onDisappear {
                searchTask?.cancel()
                searchTask = nil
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

        searchTask?.cancel()
        searchGeneration += 1
        let gen = searchGeneration
        isSearching = true

        searchTask = Task {
            let found = await Task.detached(priority: .utility) {
                await LyricsService.shared.searchCandidates(
                    artist: trimmedArtist,
                    title: trimmedTitle,
                    duration: trackDuration
                )
            }.value
            guard !Task.isCancelled, searchGeneration == gen else { return }
            candidates = found
            isSearching = false
            hasSearchedOnce = true
        }
    }

    private func applyCandidate(_ candidate: LyricsCandidate) {
        guard applyingCandidateID == nil else { return }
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
