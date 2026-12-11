import SwiftUI

struct SmartPlaylistDetailView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    let kind: SmartPlaylistKind

    private var tracks: [Track] {
        container.tracks(for: kind)
    }

    private var offlineCount: Int {
        tracks.filter(\.isAvailableOffline).count
    }

    private var totalDurationText: String {
        let totalSec = tracks.reduce(0.0) { $0 + $1.duration }
        let mins = Int(totalSec) / 60
        if mins >= 60 {
            return "\(mins / 60) ч \(mins % 60) мин"
        }
        return "\(mins) мин"
    }

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            List {
                VStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor.opacity(0.75), theme.elevatedColor],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 190, height: 190)
                            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)

                        if let first = tracks.first, (first.relativeArtworkPath != nil || first.artworkRemoteURL != nil) {
                            ArtworkView(track: first, cornerRadius: 16, size: 190)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Color.black.opacity(0.28))
                                )
                        }

                        Image(systemName: kind.systemImage)
                            .font(.system(size: 52, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 8)
                    }

                    VStack(spacing: 4) {
                        Text(kind.rawValue)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(theme.primaryTextColor)
                            .multilineTextAlignment(.center)

                        Text("\(tracks.count) треков • \(totalDurationText) • Офлайн: \(offlineCount)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.secondaryTextColor)
                    }

                    HStack(spacing: 12) {
                        Button {
                            player.playQueue(tracks, startIndex: 0)
                        } label: {
                            Label("Слушать", systemImage: "play.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(theme.elevatedColor)
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.pressScale)
                        .disabled(tracks.isEmpty)

                        Button {
                            player.playQueue(tracks, startIndex: 0, shuffled: true)
                        } label: {
                            Label("Перемешать", systemImage: "shuffle")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(theme.elevatedColor)
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.pressScale)
                        .disabled(tracks.isEmpty)
                    }

                    if tracks.contains(where: { !$0.isAvailableOffline && $0.canStream }) {
                        Button {
                            downloads.enqueue(tracks)
                            container.showToast("Поставлено в очередь загрузки")
                        } label: {
                            Label("Скачать всё офлайн (\(tracks.count - offlineCount))", systemImage: "arrow.down.circle.fill")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(theme.accentColor.opacity(0.16))
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.pressScale)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                if tracks.isEmpty {
                    VStack(spacing: 8) {
                        Text("Пока пусто")
                            .font(.headline)
                            .foregroundStyle(theme.primaryTextColor)
                        Text(kind.subtitle)
                            .font(.caption)
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                        TrackRowView(track: track, trackNumber: idx + 1) {
                            player.playQueue(tracks, startIndex: idx)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Color.white.opacity(0.08))
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                container.deleteTrack(track)
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }

                            if track.isAvailableOffline && track.canStream {
                                Button {
                                    downloads.removeOfflineCopy(for: track)
                                } label: {
                                    Label("Удалить загрузку", systemImage: "arrow.down.circle.dotted")
                                }
                                .tint(.orange)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationBarTitleDisplayMode(.inline)
        .trackPushedDetail(container)
    }
}
