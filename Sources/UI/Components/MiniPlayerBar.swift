import SwiftUI

struct MiniPlayerBar: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    private var cfg: ThemeConfig { theme.config }

    var body: some View {
        if let track = player.currentTrack {
            let isFullWidth = (cfg.miniPlayerStyle == .dockedFullWidth)
            let isCompact = (cfg.miniPlayerStyle == .compactPill)
            let corner: CGFloat = isFullWidth ? 0 : (isCompact ? 26 : 16)
            let artSize: CGFloat = isCompact ? 36 : 42

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ArtworkView(track: track, cornerRadius: isCompact ? 18 : 8, size: artSize)
                        .id(track.id)
                        .transition(.opacity)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.system(size: isCompact ? 13 : 14, weight: .semibold))
                            .foregroundStyle(.white)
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
                                    .foregroundStyle(.secondary)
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
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)

                    if cfg.miniPlayerShowNextButton {
                        Button {
                            player.nextTrack(userInitiated: true)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: isCompact ? 15 : 17, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .frame(width: 32, height: 34)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, isFullWidth ? 16 : 12)
                .padding(.vertical, isCompact ? 6 : 8)

                if cfg.miniPlayerShowProgress {
                    GeometryReader { geo in
                        let ratio = player.duration > 0 ? min(max(player.currentTime / player.duration, 0), 1) : 0
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.08))
                            Rectangle()
                                .fill(theme.accentColor)
                                .frame(width: geo.size.width * ratio)
                        }
                    }
                    .frame(height: 2)
                }
            }
            .background(.ultraThinMaterial)
            .background(theme.elevatedColor.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .stroke(Color.white.opacity(isFullWidth ? 0.08 : 0.14), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
            .padding(.horizontal, isFullWidth ? 0 : 12)
            .onTapGesture {
                theme.triggerHaptic(.light)
                container.isShowingNowPlaying = true
            }
        }
    }
}
