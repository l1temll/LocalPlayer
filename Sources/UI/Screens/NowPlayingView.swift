import SwiftUI
import UIKit

struct NowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var effects: AudioEffectsEngine
    @EnvironmentObject private var theme: ThemeManager

    // Local sheet states so nested sheets open reliably on iOS
    @State private var showQueue = false
    @State private var showCustomization = false
    @State private var showEqualizer = false
    @State private var inspectingTrack: Track?
    @State private var addToPlaylistTrack: Track?

    // Lyrics & artwork swipe states
    @State private var showLyrics = false
    @State private var currentLyrics: TrackLyrics?
    @State private var isLoadingLyrics = false
    @State private var preferredLyricsSource: LyricsSource? = nil
    @State private var lyricsPickerTrack: Track?
    @State private var artworkDragX: CGFloat = 0

    private var cfg: ThemeConfig { theme.config }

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
                            Button { dismiss() } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 36, height: 36)
                            }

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
                                            .foregroundStyle(.white.opacity(0.78))
                                    }
                                    .lineLimit(1)
                                } else {
                                    let headerLabel = player.discoveredTrackIDs.contains(track.id)
                                        ? "МОЯ ВОЛНА • НОВОЕ"
                                        : (player.activeWaveMode?.rawValue.uppercased() ?? "СЕЙЧАС ИГРАЕТ")
                                    Text(headerLabel)
                                        .font(.system(size: 10, weight: .bold))
                                        .tracking(1.1)
                                        .foregroundStyle(.white.opacity(0.68))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }

                                if cfg.showQualityBadge {
                                    Text(player.playbackBadge)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(track.isAvailableOffline ? theme.offlineGreen : .white)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 3)
                                        .background(Color.white.opacity(0.14), in: Capsule())
                                }
                            }

                            Spacer()

                            Button {
                                showCustomization = true
                            } label: {
                                Image(systemName: "paintbrush.pointed")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .frame(width: 36, height: 36)
                            }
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
                                .gesture(
                                    DragGesture(minimumDistance: 24)
                                        .onChanged { value in
                                            guard abs(value.translation.width) > abs(value.translation.height) * 1.25 else { return }
                                            artworkDragX = value.translation.width * 0.45
                                        }
                                        .onEnded { value in
                                            let dx = value.translation.width
                                            let isHorizontal = abs(dx) > abs(value.translation.height) * 1.2
                                            if isHorizontal && dx < -60 {
                                                withAnimation(theme.springAnimation) { artworkDragX = 0 }
                                                player.nextTrack(userInitiated: true)
                                            } else if isHorizontal && dx > 60 {
                                                withAnimation(theme.springAnimation) { artworkDragX = 0 }
                                                player.previousTrack()
                                            } else {
                                                withAnimation(theme.springAnimation) { artworkDragX = 0 }
                                            }
                                        }
                                )
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        }

                        Spacer(minLength: 2)

                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.title)
                                    .font(.system(size: 21, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                Text(track.artist)
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(1)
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
                                        .foregroundStyle(liked ? theme.accentColor : .white)
                                        .frame(width: 34, height: 34)
                                        .background(Color.white.opacity(0.14), in: Circle())
                                }
                            }

                            Menu {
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
                                    .background(Color.white.opacity(0.14), in: Circle())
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
                                Image(systemName: "text.quote")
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
        }
        .sheet(isPresented: $showCustomization) {
            CustomizationView()
                .environmentObject(container)
                .environmentObject(theme)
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
        .onChange(of: player.currentTrack?.id) { _, _ in
            if showLyrics, let t = player.currentTrack {
                fetchLyrics(for: t, source: preferredLyricsSource)
            } else {
                currentLyrics = nil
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

    // MARK: - Backdrop Styles

    @ViewBuilder
    private func backdropLayer(size: CGSize) -> some View {
        switch cfg.nowPlayingBackground {
        case .dynamicCoverMesh:
            let c1 = player.artworkColors.first ?? theme.accentColor.opacity(0.5)
            let c2 = player.artworkColors.last ?? Color(white: 0.1)
            ZStack {
                Color.black
                RadialGradient(colors: [c1, .clear], center: .topLeading, startRadius: 20, endRadius: 460)
                RadialGradient(colors: [c2, .clear], center: .bottomTrailing, startRadius: 30, endRadius: 500)
                Color.black.opacity(0.32)
            }
            .animation(.easeInOut(duration: 0.8), value: player.currentTrack?.id)

        case .blurredArtwork:
            ZStack {
                Color.black
                if let img = player.currentArtworkImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .blur(radius: 55)
                        .opacity(0.55)
                } else {
                    RadialGradient(colors: [theme.accentColor.opacity(0.35), .black], center: .top, startRadius: 20, endRadius: 500)
                }
                Color.black.opacity(0.38)
            }
            .frame(width: size.width, height: size.height)
            .clipped()

        case .pulsingEqualizer:
            PulsingEqualizerBackdropView(
                colors: player.artworkColors,
                accent: theme.accentColor,
                isPlaying: player.isPlaying
            )
            .frame(width: size.width, height: size.height)
            .clipped()

        case .accentGlow:
            ZStack {
                Color.black
                RadialGradient(colors: [theme.accentColor.opacity(0.35), .black], center: .top, startRadius: 20, endRadius: 520)
            }

        case .pureOLED:
            Color.black
        }
    }

    // MARK: - Responsive Artwork Styles

    @ViewBuilder
    private func artworkStage(for track: Track, size: CGFloat) -> some View {
        let shouldShrink = cfg.animateArtworkScaleOnPause && !player.isPlaying

        switch cfg.artworkPresentation {
        case .appleSquare:
            ArtworkView(
                track: track,
                cornerRadius: CGFloat(cfg.nowPlayingArtworkRadius),
                size: size
            )
            .scaleEffect(shouldShrink ? 0.88 : 1.0)
            .shadow(color: .black.opacity(0.55), radius: 24, y: 12)
            .animation(theme.springAnimation, value: player.isPlaying)

        case .vinylDisc:
            VinylDiscStageView(track: track, size: size, isPlaying: player.isPlaying)

        case .neonFrame:
            ArtworkView(
                track: track,
                cornerRadius: CGFloat(cfg.nowPlayingArtworkRadius),
                size: size
            )
            .overlay(
                RoundedRectangle(cornerRadius: CGFloat(cfg.nowPlayingArtworkRadius), style: .continuous)
                    .stroke(theme.accentColor.opacity(0.75), lineWidth: 2)
            )
            .shadow(color: theme.accentColor.opacity(0.42), radius: 22)
            .scaleEffect(shouldShrink ? 0.89 : 1.0)
            .animation(theme.springAnimation, value: player.isPlaying)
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

// MARK: - Smooth TimelineView Vinyl Disc (freezes cleanly on pause, never stacks animations)

private struct VinylDiscStageView: View {
    let track: Track
    let size: CGFloat
    let isPlaying: Bool

    @State private var accumulatedAngle: Double = 0
    @State private var lastTick: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { timeline in
            discBody
                .rotationEffect(.degrees(accumulatedAngle))
                .onChange(of: timeline.date) { _, newDate in
                    if let prev = lastTick, isPlaying {
                        let dt = newDate.timeIntervalSince(prev)
                        if dt > 0 && dt < 0.5 {
                            accumulatedAngle = (accumulatedAngle + dt * 26.0).truncatingRemainder(dividingBy: 360.0)
                        }
                    }
                    lastTick = newDate
                }
        }
        .onChange(of: isPlaying) { _, playing in
            lastTick = playing ? Date() : nil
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

// MARK: - Pulsing Color + Equalizer Backdrop

private struct PulsingEqualizerBackdropView: View {
    let colors: [Color]
    let accent: Color
    let isPlaying: Bool

    private var primaryColor: Color {
        colors.first ?? accent
    }

    private var secondaryColor: Color {
        colors.count > 1 ? colors[1] : accent.opacity(0.78)
    }

    private var tertiaryColor: Color {
        colors.count > 2 ? colors[2] : primaryColor.opacity(0.65)
    }

    var body: some View {
        ZStack {
            Color.black

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                ZStack {
                    auraCanvas(time: t)
                        .opacity(isPlaying ? 1.0 : 0.58)
                        .animation(.easeOut(duration: 0.65), value: isPlaying)

                    barsCanvas(time: t)
                        .blur(radius: 16)
                        .scaleEffect(y: isPlaying ? 1.0 : 0.22, anchor: .bottom)
                        .opacity(isPlaying ? 1.0 : 0.24)
                        .animation(.easeOut(duration: 0.65), value: isPlaying)
                }
            }

            Color.black.opacity(0.34)
        }
        .clipped()
    }

    private func auraCanvas(time t: Double) -> some View {
        Canvas { context, size in
            let w: CGFloat = size.width
            let h: CGFloat = size.height

            let pulse1 = 0.5 + 0.5 * sin(t * 0.85)
            let pulse2 = 0.5 + 0.5 * cos(t * 0.62)
            let pulse3 = 0.5 + 0.5 * sin(t * 0.47 + 1.2)

            drawGlow(
                in: &context,
                color: primaryColor.opacity(0.55 + 0.15 * pulse1),
                center: CGPoint(x: w * CGFloat(0.30 + 0.10 * sin(t * 0.42)), y: h * CGFloat(0.28 + 0.08 * cos(t * 0.36))),
                radius: max(w, h) * CGFloat(0.52 + 0.10 * pulse1)
            )
            drawGlow(
                in: &context,
                color: secondaryColor.opacity(0.46 + 0.14 * pulse2),
                center: CGPoint(x: w * CGFloat(0.72 + 0.10 * cos(t * 0.38)), y: h * CGFloat(0.68 + 0.08 * sin(t * 0.33))),
                radius: max(w, h) * CGFloat(0.50 + 0.12 * pulse2)
            )
            drawGlow(
                in: &context,
                color: tertiaryColor.opacity(0.28 + 0.10 * pulse3),
                center: CGPoint(x: w * CGFloat(0.50 + 0.08 * sin(t * 0.29)), y: h * CGFloat(0.48 + 0.06 * cos(t * 0.25))),
                radius: max(w, h) * CGFloat(0.42 + 0.08 * pulse3)
            )
        }
    }

    private func drawGlow(in context: inout GraphicsContext, color: Color, center: CGPoint, radius: CGFloat) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(colors: [color, .clear]),
                center: center,
                startRadius: 12,
                endRadius: radius
            )
        )
    }

    private func barsCanvas(time t: Double) -> some View {
        Canvas { context, size in
            let barCount = 14
            let horizontalInset = size.width * 0.06
            let usableWidth = max(size.width - horizontalInset * 2, 1)
            let step = usableWidth / CGFloat(barCount)
            let barWidth = max(step * 0.56, 8)
            let maxBarHeight = size.height * 0.52

            for i in 0..<barCount {
                let fi = Double(i)
                let w1 = sin(t * (2.15 + fi * 0.17) + fi * 0.85)
                let w2 = sin(t * (3.65 + fi * 0.23) + fi * 1.45) * 0.55
                let w3 = cos(t * (1.30 + fi * 0.11) + fi * 2.05) * 0.45
                let centerBias = 1.0 - abs((fi / Double(barCount - 1)) - 0.5) * 0.35
                let level = max(0.10, min(1.0, (0.44 + (w1 + w2 + w3) * 0.24) * centerBias))

                let barH = maxBarHeight * CGFloat(level)
                let x = horizontalInset + CGFloat(i) * step + (step - barWidth) * 0.5
                let y = size.height - barH - size.height * 0.06
                let rect = CGRect(x: x, y: y, width: barWidth, height: barH)
                let barColor = (i % 3 == 0) ? secondaryColor : primaryColor
                let path = RoundedRectangle(cornerRadius: barWidth * 0.5, style: .continuous).path(in: rect)
                context.fill(path, with: .color(barColor.opacity(0.32)))
            }
        }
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
