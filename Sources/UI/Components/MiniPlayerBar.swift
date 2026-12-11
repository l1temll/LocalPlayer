import SwiftUI

struct MiniPlayerBar: View {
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
                        Text(track.title)
                            .font(.system(size: isCompact ? 13 : 14, weight: .semibold))
                            .foregroundStyle(theme.primaryTextColor)
                            .lineLimit(1)

                        if !isCompact {
                            HStack(spacing: 5) {
                                if track.isAvailableOffline {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(theme.offlineGreen)
                                }
                                Text(player.isLoadingStream ? "Загрузка потока..." : track.artist)
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.secondaryTextColor)
                                    .lineLimit(1)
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
            .background(.ultraThinMaterial)
            .background(theme.elevatedColor.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isFullWidth ? 0.14 : 0.28),
                                Color.white.opacity(0.06)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.6
                    )
            )
            .shadow(color: Color.black.opacity(0.42), radius: 16, y: 6)
            .padding(.horizontal, isFullWidth ? 0 : 12)
            .contentShape(Rectangle())
            .onTapGesture {
                theme.triggerHaptic(.light)
                container.isShowingNowPlaying = true
            }
            .gesture(
                DragGesture(minimumDistance: 16)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                        container.suppressTabSwipeBriefly()
                        let clamped = min(max(value.translation.width * 0.65, -80), 80)
                        dragOffsetX = clamped
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        let isHorizontal = abs(dx) > abs(value.translation.height) * 1.2
                        if isHorizontal && dx < -55 {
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
