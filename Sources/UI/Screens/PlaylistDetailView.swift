import SwiftUI

struct PlaylistDetailView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    let playlist: Playlist
    @State private var tracks: [Track] = []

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
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor.opacity(0.65), theme.elevatedColor],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 196, height: 196)
                            .shadow(color: .black.opacity(0.55), radius: 22, y: 12)

                        if let first = tracks.first, (first.relativeArtworkPath != nil || first.artworkRemoteURL != nil) {
                            ArtworkView(track: first, cornerRadius: 14, size: 196)
                        } else {
                            Image(systemName: "music.note.list")
                                .font(.system(size: 56, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }

                    VStack(spacing: 4) {
                        Text(playlist.title)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)

                        Text("\(tracks.count) треков • \(totalDurationText) • Офлайн: \(offlineCount)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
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
                        .buttonStyle(.plain)

                        Button {
                            player.playQueue(tracks.shuffled(), startIndex: 0)
                        } label: {
                            Label("Перемешать", systemImage: "shuffle")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(theme.elevatedColor)
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    if tracks.contains(where: { !$0.isAvailableOffline && $0.canStream }) {
                        Button {
                            downloads.enqueue(tracks)
                            container.showToast("Поставлено в очередь загрузки")
                        } label: {
                            Label("Загрузить весь плейлист офлайн (\(tracks.count - offlineCount))", systemImage: "arrow.down.circle.fill")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(theme.accentColor.opacity(0.16))
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track, trackNumber: idx + 1) {
                        player.playQueue(tracks, startIndex: idx)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(Color.white.opacity(0.08))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
        .onAppear { loadTracks() }
        .onChange(of: container.playlists) { _, _ in
            loadTracks()
        }
        .onChange(of: container.tracks) { _, newAllTracks in
            syncTracksInMemory(from: newAllTracks)
        }
    }

    private func loadTracks() {
        tracks = DatabaseManager.shared.fetchTracks(inPlaylist: playlist.id)
    }

    private func syncTracksInMemory(from allTracks: [Track]) {
        guard !tracks.isEmpty else {
            loadTracks()
            return
        }
        let lookup = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.id, $0) })
        tracks = tracks.compactMap { lookup[$0.id] }
    }
}
