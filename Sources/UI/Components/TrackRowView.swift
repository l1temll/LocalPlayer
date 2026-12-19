import SwiftUI

struct TrackRowView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    let track: Track
    var trackNumber: Int? = nil
    var useCleanMetadata: Bool = false
    var onReplaceTrack: ((Track) -> Void)? = nil
    var onTap: () -> Void

    private var isCurrent: Bool {
        player.currentTrack?.id == track.id
    }

    private var cfg: ThemeConfig {
        theme.config
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    if let num = trackNumber, !cfg.showRowArtwork {
                        Text("\(num)")
                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                            .foregroundStyle(isCurrent ? theme.accentColor : .secondary)
                            .frame(width: 24, alignment: .trailing)
                    }

                    if cfg.showRowArtwork {
                        let sz = cfg.rowDensity.artworkSize
                        let rad = CGFloat(cfg.trackArtworkRadius)
                        ZStack {
                            ArtworkView(track: track, cornerRadius: rad, size: sz)
                            if isCurrent {
                                RoundedRectangle(cornerRadius: rad, style: .continuous)
                                    .fill(Color.black.opacity(0.48))
                                    .frame(width: sz, height: sz)
                                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(theme.accentColor)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            if container.isFavorite(track.id) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(theme.accentColor)
                            }
                            Text(useCleanMetadata ? track.displayTitle : track.title)
                                .font(.system(size: 15, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? theme.accentColor : theme.primaryTextColor)
                                .lineLimit(1)

                            if useCleanMetadata, let vTag = track.versionTag, !vTag.isEmpty {
                                Text(vTag)
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                            }
                        }

                        HStack(spacing: 5) {
                            Text(useCleanMetadata ? track.displayArtist : track.artist)
                                .font(.system(size: 13))
                                .foregroundStyle(theme.secondaryTextColor)
                                .lineLimit(1)

                            if cfg.showRowSourceBadge {
                                Text("•")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary.opacity(0.55))
                                Text(track.sourceBadge)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 8) {
                        if cfg.showRowOfflineBadge {
                            TrackDownloadBadge(
                                trackID: track.id,
                                downloadState: track.downloadState,
                                accentColor: theme.accentColor,
                                dangerColor: theme.dangerColor
                            )
                        }
                        if cfg.showRowDuration {
                            Text(track.formattedDuration)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, cfg.rowDensity.verticalPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if cfg.showRowMenuButton {
                Menu {
                    TrackRowMenuItems(track: track, onReplaceTrack: onReplaceTrack)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 42, height: 42)
                        .contentShape(Rectangle())
                }
            }
        }
        .contextMenu {
            TrackRowMenuItems(track: track, onReplaceTrack: onReplaceTrack)
        }
    }
}

private struct TrackRowMenuItems: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    let track: Track
    let onReplaceTrack: ((Track) -> Void)?

    var body: some View {
        let artistChoices = container.artistChoices(for: track)
        let fav = container.isFavorite(track.id)
        let fb = container.feedback(for: track.id)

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

        if let onReplaceTrack {
            Button {
                onReplaceTrack(track)
            } label: {
                Label("Заменить трек", systemImage: "arrow.triangle.2.circlepath")
            }
        }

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

        if track.isAvailableOffline && track.canStream {
            Button(role: .destructive) {
                DownloadManager.shared.removeOfflineCopy(for: track)
            } label: {
                Label("Удалить загрузку", systemImage: "trash")
            }
        } else if track.canStream {
            Button {
                DownloadManager.shared.enqueue([track])
            } label: {
                Label("Загрузить", systemImage: "arrow.down.circle")
            }
        }

        Button {
            container.toggleFavorite(track)
        } label: {
            Label(fav ? "Убрать из Избранного" : "В Избранное", systemImage: fav ? "star.slash" : "star")
        }

        Button {
            container.toggleLike(trackID: track.id)
        } label: {
            Label(fb == .liked ? "Убрать «Нравится»" : "Нравится", systemImage: fb == .liked ? "hand.thumbsup.fill" : "hand.thumbsup")
        }

        Button {
            container.toggleDislike(trackID: track.id)
        } label: {
            Label(fb == .disliked ? "Убрать «Не нравится»" : "Не нравится", systemImage: fb == .disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
        }

        Button {
            container.requestShareTrack(track)
        } label: {
            Label("Поделиться файлом", systemImage: "square.and.arrow.up")
        }

        Button {
            container.startWave(mode: .similar, seedTrack: track)
        } label: {
            Label("Создать станцию (Похожее)", systemImage: "dot.radiowaves.left.and.right")
        }

        Button {
            container.inspectingTrack = track
        } label: {
            Label("Свойства и теги", systemImage: "info.circle")
        }

        Divider()

        Button(role: .destructive) {
            container.deleteTrack(track)
        } label: {
            Label("Удалить из медиатеки", systemImage: "trash")
        }
    }
}

private struct TrackDownloadBadge: View {
    let trackID: String
    let downloadState: DownloadState
    let accentColor: Color
    let dangerColor: Color

    var body: some View {
        switch downloadState {
        case .downloaded:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.secondary.opacity(0.85))
        case .queued:
            Image(systemName: "clock")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        case .downloading:
            ActiveDownloadProgressBadge(trackID: trackID, accentColor: accentColor)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(dangerColor)
        case .notDownloaded:
            EmptyView()
        }
    }
}

private struct ActiveDownloadProgressBadge: View {
    @EnvironmentObject private var downloadProgress: DownloadProgressStore

    let trackID: String
    let accentColor: Color

    var body: some View {
        if let progress = downloadProgress.activeProgress[trackID] {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.15), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: CGFloat(progress))
                    .stroke(accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 15, height: 15)
        } else {
            ProgressView()
                .controlSize(.mini)
        }
    }
}
