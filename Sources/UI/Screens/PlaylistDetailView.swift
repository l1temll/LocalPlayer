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
    @State private var offlineCount: Int = 0
    @State private var failedCount: Int = 0
    @State private var totalDurationText: String = "0 мин"
    @State private var queueableCount: Int = 0
    @State private var syncTask: Task<Void, Never>?
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var hasLoadedOnce: Bool = false
    @State private var showMissingSheet: Bool = false
    @State private var replacingTrack: Track?

    private var livePlaylist: Playlist {
        container.playlists.first(where: { $0.id == playlist.id }) ?? playlist
    }

    private var totalIssueCount: Int {
        missingCount + failedCount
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
                        Text(livePlaylist.title)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(theme.primaryTextColor)
                            .multilineTextAlignment(.center)

                        Text("\(tracks.count) треков • \(totalDurationText) • Офлайн: \(offlineCount)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.secondaryTextColor)
                    }

                    HStack(spacing: 12) {
                        Button {
                            player.playQueue(tracks, startIndex: 0, playlistID: livePlaylist.id)
                        } label: {
                            Label("Слушать", systemImage: "play.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .lplayCalmSurface(cornerRadius: 12)
                                .foregroundStyle(theme.accentColor)
                        }
                        .buttonStyle(.pressScale)

                        Button {
                            player.playQueue(tracks, startIndex: 0, shuffled: true, playlistID: livePlaylist.id)
                        } label: {
                            Label("Перемешать", systemImage: "shuffle")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .lplayCalmSurface(cornerRadius: 12)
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
                            .lplayCalmSurface(cornerRadius: 13)
                        }
                        .buttonStyle(.pressScale)
                    }

                    if queueableCount > 0 {
                        Button {
                            downloads.enqueue(tracks)
                            container.showToast("Поставлено в очередь загрузки")
                        } label: {
                            Label("Загрузить весь плейлист офлайн (\(queueableCount))", systemImage: "arrow.down.circle.fill")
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
                            player.playQueue(tracks, startIndex: realIdx, playlistID: livePlaylist.id)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Color.white.opacity(0.08))
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                container.deleteTrack(track)
                                withAnimation(theme.springAnimation) {
                                    optimisticallyRemoveTrack(id: track.id)
                                }
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }

                            Button {
                                container.removeTrack(track, fromPlaylist: livePlaylist)
                                withAnimation(theme.springAnimation) {
                                    optimisticallyRemoveTrack(id: track.id)
                                }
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

                    if queueableCount > 0 {
                        Button {
                            downloads.enqueue(tracks)
                            container.showToast("Поставлено в очередь загрузки")
                        } label: {
                            Label("Скачать весь плейлист офлайн", systemImage: "arrow.down.circle")
                        }
                    }

                    if let src = livePlaylist.sourceURL, !src.isEmpty {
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
            MissingPlaylistTracksView(playlist: livePlaylist) {
                loadTracks()
            }
            .environmentObject(container)
            .environmentObject(downloads)
            .environmentObject(theme)
        }
        .sheet(item: $replacingTrack) { track in
            ManualPlaylistTrackSearchSheet(mode: .replaceTrack(playlists: [livePlaylist], oldTrack: track)) {
                loadTracks()
            }
            .environmentObject(container)
            .environmentObject(theme)
        }
        .onAppear { loadTracks() }
        .onDisappear {
            syncTask?.cancel()
            searchDebounceTask?.cancel()
        }
        .onChange(of: searchQuery) { _, newValue in
            scheduleSearchFilter(query: newValue)
        }
        .onChange(of: container.playlists) { _, _ in
            loadTracks()
        }
        .onChange(of: container.tracks) { _, newAllTracks in
            syncTracksInMemory(from: newAllTracks)
        }
    }

    nonisolated private static func computeMetrics(for list: [Track]) -> (
        offlineCount: Int,
        failedCount: Int,
        totalDurationText: String,
        queueableCount: Int,
        indexByID: [String: Int]
    ) {
        var offline = 0
        var failed = 0
        var totalSec = 0.0
        var queueable = 0
        var map: [String: Int] = [:]
        map.reserveCapacity(list.count)

        for (i, t) in list.enumerated() {
            map[t.id] = i
            if t.isAvailableOffline {
                offline += 1
            } else if t.canStream && (t.downloadState == .notDownloaded || t.downloadState == .failed) {
                queueable += 1
            }
            if t.downloadState == .failed {
                failed += 1
            }
            totalSec += t.duration
        }

        let mins = Int(totalSec) / 60
        let durText = mins >= 60 ? "\(mins / 60) ч \(mins % 60) мин" : "\(mins) мин"
        return (offline, failed, durText, queueable, map)
    }

    nonisolated private static func filterTracks(_ list: [Track], query: String) -> [Track] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return list }
        return list.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.artist.localizedCaseInsensitiveContains(q) ||
            $0.album.localizedCaseInsensitiveContains(q)
        }
    }

    private func optimisticallyRemoveTrack(id: String) {
        let updated = tracks.filter { $0.id != id }
        let metrics = Self.computeMetrics(for: updated)
        tracks = updated
        offlineCount = metrics.offlineCount
        failedCount = metrics.failedCount
        totalDurationText = metrics.totalDurationText
        queueableCount = metrics.queueableCount
        indexByID = metrics.indexByID
        filteredTracks = Self.filterTracks(updated, query: searchQuery)
    }

    private func loadTracks() {
        syncTask?.cancel()
        let pid = livePlaylist.id
        let query = searchQuery
        syncTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            let fetched = DatabaseManager.shared.fetchTracks(inPlaylist: pid)
            guard !Task.isCancelled else { return }
            let missing = DatabaseManager.shared.fetchMissingTracks(inPlaylist: pid).count
            let metrics = Self.computeMetrics(for: fetched)
            let filtered = Self.filterTracks(fetched, query: query)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                tracks = fetched
                missingCount = missing
                offlineCount = metrics.offlineCount
                failedCount = metrics.failedCount
                totalDurationText = metrics.totalDurationText
                queueableCount = metrics.queueableCount
                indexByID = metrics.indexByID
                filteredTracks = filtered
                hasLoadedOnce = true
            }
        }
    }

    private func syncTracksInMemory(from allTracks: [Track]) {
        let currentTracks = tracks
        guard !currentTracks.isEmpty else {
            if !hasLoadedOnce {
                loadTracks()
            }
            return
        }
        syncTask?.cancel()
        let query = searchQuery
        syncTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            let lookup = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.id, $0) })
            let updated = currentTracks.compactMap { lookup[$0.id] }
            let metrics = Self.computeMetrics(for: updated)
            let filtered = Self.filterTracks(updated, query: query)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                tracks = updated
                offlineCount = metrics.offlineCount
                failedCount = metrics.failedCount
                totalDurationText = metrics.totalDurationText
                queueableCount = metrics.queueableCount
                indexByID = metrics.indexByID
                filteredTracks = filtered
            }
        }
    }

    private func scheduleSearchFilter(query: String) {
        searchDebounceTask?.cancel()
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            filteredTracks = tracks
            return
        }
        searchDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            filteredTracks = Self.filterTracks(tracks, query: query)
        }
    }

    private func refreshFromSource() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let target = livePlaylist
        Task {
            do {
                _ = try await container.refreshPlaylist(target)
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
