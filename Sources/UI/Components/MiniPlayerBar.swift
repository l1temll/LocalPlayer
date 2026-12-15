import SwiftUI

struct MiniPlayerBar: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    var isSystemAccessory: Bool = false

    @State private var dragOffsetX: CGFloat = 0

    private var cfg: ThemeConfig { theme.config }

    var body: some View {
        if let track = player.currentTrack {
            let isFullWidth = !isSystemAccessory && (cfg.miniPlayerStyle == .dockedFullWidth)
            let isCompact = isSystemAccessory || (cfg.miniPlayerStyle == .compactPill)
            let corner: CGFloat = isFullWidth ? 0 : (isCompact ? 26 : 18)
            let artSize: CGFloat = isSystemAccessory ? 34 : (isCompact ? 36 : 42)

            let coreContent = VStack(spacing: 0) {
                HStack(spacing: isSystemAccessory ? 10 : 12) {
                    ArtworkView(track: track, cornerRadius: isSystemAccessory ? 8 : (isCompact ? 18 : 9), size: artSize)
                        .id(track.id)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(track.displayTitle)
                            .font(.system(size: isSystemAccessory ? 13 : (isCompact ? 13 : 14), weight: .semibold))
                            .foregroundStyle(theme.primaryTextColor)
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            if track.isAvailableOffline {
                                Circle()
                                    .fill(theme.offlineGreen)
                                    .frame(width: 5.5, height: 5.5)
                            }
                            Text(player.isLoadingStream ? "Загрузка потока..." : track.displayArtist)
                                .font(.system(size: isSystemAccessory ? 11.5 : 12))
                                .foregroundStyle(theme.secondaryTextColor)
                                .lineLimit(1)

                            MiniEqualizerBarsView(
                                isAnimating: player.isPlaying && !container.isShowingNowPlaying && scenePhase == .active,
                                color: theme.accentColor
                            )
                        }
                    }
                    .id(track.id)

                    Spacer(minLength: 4)

                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: isSystemAccessory ? 16 : (isCompact ? 16 : 19), weight: .semibold))
                            .foregroundStyle(theme.primaryTextColor)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressScale)

                    if cfg.miniPlayerShowNextButton {
                        Button {
                            player.nextTrack(userInitiated: true)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: isSystemAccessory ? 15 : (isCompact ? 15 : 17), weight: .semibold))
                                .foregroundStyle(theme.primaryTextColor.opacity(0.9))
                                .frame(width: 30, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressScale)
                    }
                }
                .offset(x: dragOffsetX)
                .padding(.horizontal, isSystemAccessory ? 14 : (isFullWidth ? 16 : 12))
                .padding(.vertical, isSystemAccessory ? 6 : (isCompact ? 6 : 8))

                if cfg.miniPlayerShowProgress && !isSystemAccessory {
                    MiniPlayerProgressBar()
                }
            }
            .overlay(alignment: .bottom) {
                if cfg.miniPlayerShowProgress && isSystemAccessory {
                    MiniPlayerProgressBar()
                        .padding(.horizontal, 18)
                }
            }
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
                            dragOffsetX = min(max(dx * 0.65, -80), 80)
                        }
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        let isHorizontal = abs(dx) > abs(dy) * 1.2
                        let isSwipeUp = dy < -26 && abs(dy) > abs(dx) * 1.2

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

            if isSystemAccessory {
                coreContent
            } else {
                coreContent
                    .liquidGlass(cornerRadius: corner)
                    .shadow(color: Color.black.opacity(0.42), radius: 14, y: 5)
                    .padding(.horizontal, isFullWidth ? 0 : 12)
            }
        }
    }
}

// MARK: - Pure GPU 3-Bar Equalizer (Zero TimelineView / Zero Timers)

private struct MiniEqualizerBarsView: View {
    let isAnimating: Bool
    let color: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            MiniGPUBar(color: color, low: 0.25, high: 0.92, duration: 0.42, isAnimating: isAnimating)
            MiniGPUBar(color: color, low: 0.30, high: 1.00, duration: 0.34, isAnimating: isAnimating)
            MiniGPUBar(color: color, low: 0.22, high: 0.82, duration: 0.48, isAnimating: isAnimating)
        }
        .frame(height: 10, alignment: .bottom)
    }
}

private struct MiniGPUBar: View {
    let color: Color
    let low: CGFloat
    let high: CGFloat
    let duration: Double
    let isAnimating: Bool

    var body: some View {
        Capsule()
            .fill(color.opacity(isAnimating ? 0.92 : 0.45))
            .frame(width: 2.2, height: 10)
            .scaleEffect(y: isAnimating ? high : low, anchor: .bottom)
            .animation(
                isAnimating
                    ? .easeInOut(duration: duration).repeatForever(autoreverses: true)
                    : .easeOut(duration: 0.22),
                value: isAnimating
            )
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
