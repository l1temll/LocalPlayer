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
    @State private var missingCount: Int = 0
    @State private var showMissingSheet: Bool = false
    @State private var replacingTrack: Track?

    private var offlineCount: Int {
        tracks.filter(\.isAvailableOffline).count
    }

    private var failedCount: Int {
        tracks.filter { $0.downloadState == .failed }.count
    }

    private var totalIssueCount: Int {
        missingCount + failedCount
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
            AmbientTopGlowBackground(topGlowOpacity: 0.18)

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
                            player.playQueue(tracks, startIndex: 0, playlistID: playlist.id)
                        } label: {
                            Label("Слушать", systemImage: "play.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .liquidGlass(cornerRadius: 12)
                                .foregroundStyle(theme.accentColor)
                        }
                        .buttonStyle(.pressScale)

                        Button {
                            player.playQueue(tracks, startIndex: 0, shuffled: true, playlistID: playlist.id)
                        } label: {
                            Label("Перемешать", systemImage: "shuffle")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .liquidGlass(cornerRadius: 12)
                                .foregroundStyle(theme.accentColor)
                        }
                        .buttonStyle(.pressScale)
                    }

                    if totalIssueCount > 0 {
                        Button {
                            theme.triggerHaptic(.light)
                            showMissingSheet = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.orange)
                                Text("Не загрузилось: \(totalIssueCount) треков")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(theme.secondaryTextColor)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .liquidGlass(cornerRadius: 13)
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
                        TrackRowView(
                            track: track,
                            trackNumber: realIdx + 1,
                            onReplaceTrack: { target in
                                replacingTrack = target
                            }
                        ) {
                            player.playQueue(tracks, startIndex: realIdx, playlistID: playlist.id)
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
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showMissingSheet = true
                    } label: {
                        Label(
                            totalIssueCount > 0 ? "Незагрузившиеся треки (\(totalIssueCount))" : "Незагрузившиеся треки",
                            systemImage: "exclamationmark.triangle"
                        )
                    }

                    if tracks.contains(where: { !$0.isAvailableOffline && $0.canStream }) {
                        Button {
                            downloads.enqueue(tracks)
                            container.showToast("Поставлено в очередь загрузки")
                        } label: {
                            Label("Скачать весь плейлист офлайн", systemImage: "arrow.down.circle")
                        }
                    }

                    if let src = playlist.sourceURL, !src.isEmpty {
                        Button {
                            refreshFromSource()
                        } label: {
                            Label("Обновить из источника", systemImage: "arrow.clockwise")
                        }
                        .disabled(isRefreshing)
                    }
                } label: {
                    if isRefreshing {
                        ProgressView()
                            .tint(theme.accentColor)
                    } else {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(theme.accentColor)
                    }
                }
            }
        }
        .sheet(isPresented: $showMissingSheet) {
            MissingPlaylistTracksView(playlist: playlist) {
                loadTracks()
            }
            .environmentObject(container)
            .environmentObject(downloads)
            .environmentObject(theme)
        }
        .sheet(item: $replacingTrack) { track in
            ManualPlaylistTrackSearchSheet(mode: .replaceTrack(playlists: [playlist], oldTrack: track)) {
                loadTracks()
            }
            .environmentObject(container)
            .environmentObject(theme)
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
            let missing = DatabaseManager.shared.fetchMissingTracks(inPlaylist: pid).count
            await MainActor.run {
                tracks = fetched
                missingCount = missing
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
