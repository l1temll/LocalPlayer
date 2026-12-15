import SwiftUI

struct MiniPlayerBar: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @State private var dragOffsetX: CGFloat = 0

    private var cfg: ThemeConfig { theme.config }

    var body: some View {
        if let track = player.currentTrack {
            let isFullWidth = (cfg.miniPlayerStyle == .dockedFullWidth)
            let isCompact = (cfg.miniPlayerStyle == .compactPill)
            let corner: CGFloat = isFullWidth ? 0 : (isCompact ? 26 : 18)
            let artSize: CGFloat = isCompact ? 36 : 42

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ArtworkView(track: track, cornerRadius: isCompact ? 18 : 9, size: artSize)
                        .id(track.id)
                        .transition(.opacity)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .font(.system(size: isCompact ? 13 : 14, weight: .semibold))
                            .foregroundStyle(theme.primaryTextColor)
                            .lineLimit(1)

                        if !isCompact {
                            HStack(spacing: 5) {
                                if track.isAvailableOffline {
                                    Circle()
                                        .fill(theme.offlineGreen)
                                        .frame(width: 6, height: 6)
                                }
                                Text(player.isLoadingStream ? "Загрузка потока..." : track.displayArtist)
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.secondaryTextColor)
                                    .lineLimit(1)

                                MiniEqualizerBarsView(
                                    isAnimating: player.isPlaying && !container.isShowingNowPlaying && scenePhase == .active,
                                    color: theme.accentColor
                                )
                            }
                        }
                    }
                    .id(track.id)
                    .transition(.opacity)

                    Spacer(minLength: 6)

                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: isCompact ? 16 : 19, weight: .semibold))
                            .foregroundStyle(theme.primaryTextColor)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.pressScale)

                    if cfg.miniPlayerShowNextButton {
                        Button {
                            player.nextTrack(userInitiated: true)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: isCompact ? 15 : 17, weight: .semibold))
                                .foregroundStyle(theme.primaryTextColor.opacity(0.9))
                                .frame(width: 32, height: 34)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
                .offset(x: dragOffsetX)
                .padding(.horizontal, isFullWidth ? 16 : 12)
                .padding(.vertical, isCompact ? 6 : 8)

                if cfg.miniPlayerShowProgress {
                    MiniPlayerProgressBar()
                }
            }
            .liquidGlass(cornerRadius: corner)
            .shadow(color: Color.black.opacity(0.42), radius: 14, y: 5)
            .padding(.horizontal, isFullWidth ? 0 : 12)
            .contentShape(Rectangle())
            .onTapGesture {
                theme.triggerHaptic(.light)
                container.isShowingNowPlaying = true
            }
            .gesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if abs(dx) > abs(dy) * 1.2 {
                            container.suppressTabSwipeBriefly()
                            let clamped = min(max(dx * 0.65, -80), 80)
                            dragOffsetX = clamped
                        }
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        let isHorizontal = abs(dx) > abs(dy) * 1.2
                        let isSwipeUp = dy < -28 && abs(dy) > abs(dx) * 1.2

                        if isSwipeUp {
                            withAnimation(theme.springAnimation) { dragOffsetX = 0 }
                            theme.triggerHaptic(.light)
                            container.isShowingNowPlaying = true
                        } else if isHorizontal && dx < -55 {
                            withAnimation(theme.springAnimation) { dragOffsetX = 0 }
                            player.nextTrack(userInitiated: true)
                        } else if isHorizontal && dx > 55 {
                            withAnimation(theme.springAnimation) { dragOffsetX = 0 }
                            player.previousTrack()
                        } else {
                            withAnimation(theme.springAnimation) { dragOffsetX = 0 }
                        }
                    }
            )
        }
    }
}

private struct MiniEqualizerBarsView: View {
    let isAnimating: Bool
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isAnimating)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { idx in
                    let wave = isAnimating ? (0.32 + 0.68 * abs(sin(t * (3.6 + Double(idx) * 1.15) + Double(idx) * 1.1))) : 0.22
                    Capsule()
                        .fill(color.opacity(isAnimating ? 0.92 : 0.45))
                        .frame(width: 2.2, height: max(3, 10 * wave))
                }
            }
            .frame(height: 11, alignment: .bottom)
            .animation(.easeOut(duration: 0.25), value: isAnimating)
        }
    }
}

private struct MiniPlayerProgressBar: View {
    @EnvironmentObject private var progressStore: PlaybackProgressStore
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
            Rectangle()
                .fill(theme.accentColor)
                .scaleEffect(x: progressStore.progress, y: 1, anchor: .leading)
        }
        .frame(height: 2)
    }
}
