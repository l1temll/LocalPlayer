import SwiftUI

struct PlaylistDetailView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    let playlist: Playlist
    @State private var tracks: [Track] = []
    @State private var indexByID: [String: Int] = [:]
    @State private var searchQuery: String = ""
    @State private var filteredTracks: [Track] = []
    @State private var isRefreshing: Bool = false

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
                        .buttonStyle(.pressScale)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                let displayTracks = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? tracks : filteredTracks
                if displayTracks.isEmpty && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(spacing: 8) {
                        Text("Ничего не найдено")
                            .font(.headline)
                            .foregroundStyle(theme.primaryTextColor)
                        Text("Попробуйте изменить запрос")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(Array(displayTracks.enumerated()), id: \.element.id) { idx, track in
                        let realIdx = indexByID[track.id] ?? idx
                        TrackRowView(track: track, trackNumber: realIdx + 1) {
                            player.playQueue(tracks, startIndex: realIdx)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Color.white.opacity(0.08))
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                container.deleteTrack(track)
                                loadTracks()
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }

                            Button {
                                container.removeTrack(track, fromPlaylist: playlist)
                                loadTracks()
                            } label: {
                                Label("Убрать из плейлиста", systemImage: "minus.circle")
                            }
                            .tint(.orange)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchQuery, prompt: "Поиск в плейлисте")
        .trackPushedDetail(container)
        .toolbar {
            if let src = playlist.sourceURL, !src.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refreshFromSource()
                    } label: {
                        if isRefreshing {
                            ProgressView()
                                .tint(theme.accentColor)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(theme.accentColor)
                        }
                    }
                    .disabled(isRefreshing)
                }
            }
        }
        .onAppear { loadTracks() }
        .onChange(of: searchQuery) { _, newValue in
            applySearchFilter(query: newValue)
        }
        .onChange(of: container.playlists) { _, _ in
            loadTracks()
        }
        .onChange(of: container.tracks) { _, newAllTracks in
            syncTracksInMemory(from: newAllTracks)
        }
    }

    private func rebuildIndexMap() {
        var map: [String: Int] = [:]
        map.reserveCapacity(tracks.count)
        for (i, t) in tracks.enumerated() {
            map[t.id] = i
        }
        indexByID = map
    }

    private func loadTracks() {
        let pid = playlist.id
        Task.detached(priority: .utility) {
            let fetched = DatabaseManager.shared.fetchTracks(inPlaylist: pid)
            await MainActor.run {
                tracks = fetched
                rebuildIndexMap()
                applySearchFilter(query: searchQuery)
            }
        }
    }

    private func syncTracksInMemory(from allTracks: [Track]) {
        guard !tracks.isEmpty else {
            loadTracks()
            return
        }
        let lookup = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.id, $0) })
        tracks = tracks.compactMap { lookup[$0.id] }
        rebuildIndexMap()
        applySearchFilter(query: searchQuery)
    }

    private func applySearchFilter(query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            filteredTracks = tracks
            return
        }
        filteredTracks = tracks.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.artist.localizedCaseInsensitiveContains(q) ||
            $0.album.localizedCaseInsensitiveContains(q)
        }
    }

    private func refreshFromSource() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            do {
                _ = try await container.refreshPlaylist(playlist)
                await MainActor.run {
                    isRefreshing = false
                    loadTracks()
                }
            } catch {
                await MainActor.run {
                    isRefreshing = false
                    container.showToast("Ошибка обновления: \(error.localizedDescription)")
                }
            }
        }
    }
}
