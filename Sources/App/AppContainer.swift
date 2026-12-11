import Foundation
import SwiftUI
import Combine

struct ArtistGroup: Identifiable, Hashable {
    var id: String { name.lowercased() }
    let name: String
    let tracks: [Track]
    var representativeTrack: Track? { tracks.first }
}

struct AlbumGroup: Identifiable, Hashable {
    var id: String { "\(artist.lowercased())::\(title.lowercased())" }
    let title: String
    let artist: String
    let tracks: [Track]
    var representativeTrack: Track? { tracks.first }
}

@MainActor
final class AppContainer: ObservableObject {
    @Published var tracks: [Track] = []
    @Published var playlists: [Playlist] = []
    @Published var recentlyPlayed: [Track] = []
    @Published var feedbackMap: [String: TrackFeedbackStatus] = [:]

    @Published private(set) var offlineTracksCount: Int = 0
    @Published private(set) var pendingDownloadsCount: Int = 0
    @Published private(set) var likedTracks: [Track] = []
    @Published private(set) var downloadedTracks: [Track] = []
    @Published private(set) var groupedArtists: [ArtistGroup] = []
    @Published private(set) var groupedAlbums: [AlbumGroup] = []
    @Published private(set) var cachedTopMonthIDs: [String] = []
    @Published private(set) var cachedPlayedTrackIDs: Set<String> = []

    @Published var selectedTab: AppTabID = .listen
    @Published var isShowingNowPlaying: Bool = false
    @Published var isShowingImportSheet: Bool = false
    @Published var pendingImportURL: String = ""
    @Published var isShowingCustomization: Bool = false
    @Published var inspectingTrack: Track?
    @Published var addToPlaylistTrack: Track?
    @Published var toastMessage: String?

    var suppressTabSwipeUntil: Date = .distantPast
    private var pushedDetailIDs: Set<UUID> = []

    var isShowingPushedDetail: Bool {
        !pushedDetailIDs.isEmpty
    }

    func registerPushedDetail(_ id: UUID) {
        pushedDetailIDs.insert(id)
    }

    func unregisterPushedDetail(_ id: UUID) {
        pushedDetailIDs.remove(id)
    }

    func suppressTabSwipeBriefly(duration: TimeInterval = 0.35) {
        let candidate = Date().addingTimeInterval(duration)
        if candidate > suppressTabSwipeUntil {
            suppressTabSwipeUntil = candidate
        }
    }

    let player = AudioPlayerManager.shared
    let downloads = DownloadManager.shared
    let network = NetworkMonitor.shared
    let theme = ThemeManager.shared

    private var toastTask: Task<Void, Never>?
    private var playlistDebounceTask: Task<Void, Never>?
    private var groupingDebounceTask: Task<Void, Never>?

    init() {
        reloadLibrary()

        downloads.onTrackUpdated = { [weak self] trackID in
            self?.updateSingleTrackInMemory(id: trackID)
        }
        downloads.onBatchLibraryChanged = { [weak self] in
            self?.reloadLibrary()
        }
        player.onHistoryUpdated = { [weak self] in
            self?.refreshRecent()
        }
        player.onLibraryDiscoveredTracks = { [weak self] in
            self?.reloadLibrary()
        }

        Task { [weak self] in
            guard let self = self else { return }
            let liveIDs = await self.downloads.reconcileActiveBackgroundTasks()
            let repaired = await Task.detached(priority: .utility) {
                DatabaseManager.shared.verifyOfflineIntegrity(activeDownloadTrackIDs: liveIDs)
            }.value
            if repaired > 0 {
                self.reloadLibrary()
                self.showToast("Восстановлено статусов офлайн: \(repaired)")
            }
            await self.network.waitForInitialPath()
            self.downloads.pumpQueue()
        }
    }

    private func rebuildDerivedCaches(includeGroups: Bool) {
        var offline: [Track] = []
        var liked: [Track] = []
        var pending = 0
        for t in tracks {
            if t.isAvailableOffline {
                offline.append(t)
            }
            if t.downloadState == .queued || t.downloadState == .downloading {
                pending += 1
            }
            if feedbackMap[t.id] == .liked {
                liked.append(t)
            }
        }
        downloadedTracks = offline
        offlineTracksCount = offline.count
        pendingDownloadsCount = pending
        likedTracks = liked

        guard includeGroups else { return }

        let byArtist = Dictionary(grouping: tracks) { track -> String in
            let trimmed = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Неизвестный артист" : trimmed
        }
        groupedArtists = byArtist.map { ArtistGroup(name: $0.key, tracks: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let withAlbums = tracks.filter { !$0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let byAlbum = Dictionary(grouping: withAlbums) { "\($0.artist)|||\($0.album)" }
        groupedAlbums = byAlbum.compactMap { (_, items) -> AlbumGroup? in
            guard let first = items.first else { return nil }
            return AlbumGroup(title: first.album, artist: first.artist, tracks: items)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func reloadLibrary() {
        tracks = DatabaseManager.shared.fetchAllTracks()
        playlists = DatabaseManager.shared.fetchPlaylists()
        feedbackMap = DatabaseManager.shared.fetchAllFeedback()
        recentlyPlayed = DatabaseManager.shared.fetchRecentlyPlayedTracks(limit: 14)
        rebuildDerivedCaches(includeGroups: true)
        refreshSmartPlaylistCachesAsync()
    }

    private func refreshSmartPlaylistCachesAsync() {
        let since = Date().timeIntervalSince1970 - (30.0 * 24.0 * 3600.0)
        Task.detached(priority: .utility) { [weak self] in
            let topIDs = DatabaseManager.shared.fetchTopTrackIDs(since: since, limit: 25)
            let playedIDs = DatabaseManager.shared.fetchPlayedTrackIDs()
            await MainActor.run { [weak self] in
                self?.cachedTopMonthIDs = topIDs
                self?.cachedPlayedTrackIDs = playedIDs
            }
        }
    }

    func updateSingleTrackInMemory(id: String) {
        guard let updated = DatabaseManager.shared.fetchTrack(id: id) else { return }
        if let idx = tracks.firstIndex(where: { $0.id == id }) {
            tracks[idx] = updated
        }
        if let rIdx = recentlyPlayed.firstIndex(where: { $0.id == id }) {
            recentlyPlayed[rIdx] = updated
        }
        rebuildDerivedCaches(includeGroups: false)

        playlistDebounceTask?.cancel()
        playlistDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            let freshPlaylists = await Task.detached(priority: .utility) {
                DatabaseManager.shared.fetchPlaylists()
            }.value
            await MainActor.run {
                self.playlists = freshPlaylists
            }
        }

        groupingDebounceTask?.cancel()
        groupingDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.rebuildDerivedCaches(includeGroups: true)
            }
        }
    }

    func refreshRecent() {
        Task.detached(priority: .utility) { [weak self] in
            let recent = DatabaseManager.shared.fetchRecentlyPlayedTracks(limit: 14)
            let since = Date().timeIntervalSince1970 - (30.0 * 24.0 * 3600.0)
            let topIDs = DatabaseManager.shared.fetchTopTrackIDs(since: since, limit: 25)
            let playedIDs = DatabaseManager.shared.fetchPlayedTrackIDs()
            await MainActor.run { [weak self] in
                self?.recentlyPlayed = recent
                self?.cachedTopMonthIDs = topIDs
                self?.cachedPlayedTrackIDs = playedIDs
            }
        }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(theme.springAnimation) {
            toastMessage = message
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(self.theme.springAnimation) {
                    self.toastMessage = nil
                }
            }
        }
    }

    func feedback(for trackID: String) -> TrackFeedbackStatus {
        feedbackMap[trackID] ?? .neutral
    }

    func toggleLike(trackID: String) {
        theme.triggerHaptic(.light)
        let current = feedback(for: trackID)
        let next: TrackFeedbackStatus = (current == .liked) ? .neutral : .liked
        DatabaseManager.shared.setFeedback(trackID: trackID, status: next)
        feedbackMap[trackID] = next
        likedTracks = tracks.filter { feedbackMap[$0.id] == .liked }
        showToast(next == .liked ? "Добавлено в избранное" : "Убрано из избранного")
    }

    func toggleDislike(trackID: String) {
        theme.triggerHaptic(.light)
        let current = feedback(for: trackID)
        let next: TrackFeedbackStatus = (current == .disliked) ? .neutral : .disliked
        DatabaseManager.shared.setFeedback(trackID: trackID, status: next)
        feedbackMap[trackID] = next
        likedTracks = tracks.filter { feedbackMap[$0.id] == .liked }
        if next == .disliked && player.currentTrack?.id == trackID {
            player.nextTrack(userInitiated: true)
        }
    }

    func startWave(mode: WaveMode, seedTrack: Track? = nil) {
        let offlineOnly = !network.isConnected
        let waveQueue = RecommendationEngine.shared.buildQueue(
            mode: mode,
            allTracks: tracks,
            seedTrack: seedTrack ?? player.currentTrack,
            offlineOnly: offlineOnly,
            limit: 60
        )
        guard !waveQueue.isEmpty else {
            showToast(offlineOnly ? "Нет скачанных треков для офлайн-волны" : "Сначала добавьте треки в медиатеку")
            return
        }
        player.playQueue(waveQueue, startIndex: 0, waveMode: mode)
        showToast("Запущена «\(mode.rawValue)»")
    }

    func playRandomAll() {
        let pool = network.isConnected ? tracks : downloadedTracks
        guard !pool.isEmpty else {
            showToast("Нет доступных треков")
            return
        }
        player.playQueue(pool, startIndex: 0, shuffled: true)
    }

    func updateTrackMetadata(trackID: String, title: String, artist: String, album: String, genre: String) {
        DatabaseManager.shared.updateTrackMetadata(
            trackID: trackID,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            artist: artist.trimmingCharacters(in: .whitespacesAndNewlines),
            album: album.trimmingCharacters(in: .whitespacesAndNewlines),
            genre: genre.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        updateSingleTrackInMemory(id: trackID)
        rebuildDerivedCaches(includeGroups: true)
        player.refreshTrackMetadata(trackID: trackID)
        showToast("Свойства трека сохранены")
    }

    func addTrack(_ track: Track, toPlaylist playlist: Playlist) {
        DatabaseManager.shared.addTrackToPlaylist(playlistID: playlist.id, trackID: track.id)
        reloadLibrary()
        showToast("Добавлено в «\(playlist.title)»")
    }

    struct PlaylistImportSummary: Sendable {
        let playlist: Playlist
        let tracks: [Track]
        let unmatchedTracks: [SpotifyTrackStub]
    }

    func importPlaylist(
        from urlString: String,
        autoDownload: Bool,
        playImmediately: Bool,
        spotifySource: SpotifyMatchSource = .soundcloud,
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws -> PlaylistImportSummary {
        let cleaned = urlString.trimmingCharacters(in: .whitespacesAndNewlines)

        if ProviderRegistry.isYouTubeURL(cleaned) {
            throw ProviderError.providerDisabled("YouTube отключён, используйте SoundCloud или Spotify")
        }

        let remotePlaylist: RemotePlaylist
        var unmatchedTracks: [SpotifyTrackStub] = []
        var customToast: String?

        if SpotifyImportService.shared.canHandle(urlString: cleaned) {
            let spotifyRes = try await SpotifyImportService.shared.resolveAndMatchPlaylist(
                from: cleaned,
                preferredSource: spotifySource,
                onProgress: { done, total, msg in
                    onProgress?(done, total, msg)
                }
            )
            remotePlaylist = spotifyRes.playlist
            unmatchedTracks = spotifyRes.unmatchedTracks
            if spotifyRes.usedEmbedFallback && spotifyRes.isPotentiallyTruncated {
                customToast = "Embed-лимит (100): найдено \(spotifyRes.matchedCount) из \(spotifyRes.totalCount). Для 400+ добавь Spotify ключи в Настройках"
            } else if !unmatchedTracks.isEmpty {
                customToast = "Импортировано: \(spotifyRes.matchedCount) • Не найдено в SoundCloud: \(unmatchedTracks.count)"
            } else {
                customToast = "Spotify: импортировано \(spotifyRes.matchedCount) из \(spotifyRes.totalCount)"
            }
        } else {
            guard let url = URL(string: cleaned),
                  let provider = ProviderRegistry.shared.provider(for: url) else {
                throw ProviderError.invalidURL
            }
            remotePlaylist = try await provider.resolvePlaylist(url: url)
        }

        guard !remotePlaylist.tracks.isEmpty else {
            throw ProviderError.parseFailed("В плейлисте не найдено треков")
        }

        let (playlist, storedTracks) = await Task.detached(priority: .utility) { () -> (Playlist, [Track]) in
            let newTracks = remotePlaylist.tracks.map { $0.toTrack() }
            let stored = DatabaseManager.shared.batchUpsertTracks(newTracks)
            let sourceURLString = remotePlaylist.sourceURL.absoluteString
            let pl: Playlist
            if var existing = DatabaseManager.shared.fetchPlaylist(bySourceURL: sourceURLString) {
                if !remotePlaylist.title.isEmpty && existing.title != remotePlaylist.title {
                    DatabaseManager.shared.updatePlaylistTitle(id: existing.id, title: remotePlaylist.title)
                    existing.title = remotePlaylist.title
                }
                pl = existing
            } else {
                pl = DatabaseManager.shared.createPlaylist(
                    title: remotePlaylist.title,
                    sourceURL: sourceURLString
                )
            }
            DatabaseManager.shared.setPlaylistTracks(playlistID: pl.id, trackIDs: stored.map(\.id))
            return (pl, stored)
        }.value

        reloadLibrary()

        if playImmediately, !storedTracks.isEmpty {
            player.playQueue(storedTracks, startIndex: 0)
        }
        if autoDownload {
            downloads.enqueue(storedTracks)
        }
        showToast(customToast ?? "Импортировано: \(storedTracks.count) треков")
        return PlaylistImportSummary(playlist: playlist, tracks: storedTracks, unmatchedTracks: unmatchedTracks)
    }

    @discardableResult
    func refreshPlaylist(_ playlist: Playlist) async throws -> Int {
        guard let sourceStr = playlist.sourceURL, !sourceStr.isEmpty else {
            throw ProviderError.invalidURL
        }
        if ProviderRegistry.isYouTubeURL(sourceStr) {
            throw ProviderError.providerDisabled("YouTube отключён, используйте SoundCloud или Spotify")
        }

        let existingTracks = await Task.detached(priority: .utility) {
            DatabaseManager.shared.fetchTracks(inPlaylist: playlist.id)
        }.value
        let existingPairSet = Set(existingTracks.map { "\($0.sourceID)::\($0.remoteID)" })
        let hadOffline = existingTracks.contains { $0.isAvailableOffline }

        let remotePlaylist: RemotePlaylist
        if SpotifyImportService.shared.canHandle(urlString: sourceStr) {
            let res = try await SpotifyImportService.shared.resolveAndMatchPlaylist(
                from: sourceStr,
                preferredSource: .soundcloud,
                onProgress: { _, _, _ in }
            )
            remotePlaylist = res.playlist
        } else {
            guard let url = URL(string: sourceStr),
                  let provider = ProviderRegistry.shared.provider(for: url) else {
                throw ProviderError.invalidURL
            }
            remotePlaylist = try await provider.resolvePlaylist(url: url)
        }

        guard !remotePlaylist.tracks.isEmpty else {
            throw ProviderError.parseFailed("Не удалось получить треки при обновлении")
        }

        let storedTracks = await Task.detached(priority: .utility) { () -> [Track] in
            let stored = DatabaseManager.shared.batchUpsertTracks(remotePlaylist.tracks.map { $0.toTrack() })
            if !remotePlaylist.title.isEmpty && remotePlaylist.title != playlist.title {
                DatabaseManager.shared.updatePlaylistTitle(id: playlist.id, title: remotePlaylist.title)
            }
            DatabaseManager.shared.setPlaylistTracks(playlistID: playlist.id, trackIDs: stored.map(\.id))
            return stored
        }.value

        let newlyAdded = storedTracks.filter { !existingPairSet.contains("\($0.sourceID)::\($0.remoteID)") }
        reloadLibrary()

        if hadOffline && !newlyAdded.isEmpty {
            downloads.enqueue(newlyAdded)
        }

        if newlyAdded.isEmpty {
            showToast("Плейлист уже актуален")
        } else {
            showToast("Добавлено новых треков: \(newlyAdded.count)")
        }
        return newlyAdded.count
    }

    func migrateLegacyYouTubeTracksToSoundCloud() async -> (migrated: Int, skippedDownloaded: Int, failed: Int) {
        let result = await Task.detached(priority: .utility) { () -> (Int, Int, Int) in
            let ytTracks = DatabaseManager.shared.fetchAllTracks().filter { $0.sourceID == "youtube" }
            let downloaded = ytTracks.filter { $0.isAvailableOffline }
            let toMigrate = ytTracks.filter { !$0.isAvailableOffline }

            var migrated = 0
            var failed = 0

            await withTaskGroup(of: (Track, RemoteTrack?).self) { group in
                var nextIdx = 0
                let concurrency = 3
                let initial = min(concurrency, toMigrate.count)
                for _ in 0..<initial {
                    let t = toMigrate[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        let match = await SoundCloudTrackMatcher.shared.findBestMatch(
                            title: t.title,
                            artist: t.artist,
                            durationSec: t.duration
                        )
                        return (t, match)
                    }
                }
                while let (oldTrack, scMatch) = await group.next() {
                    if let scMatch {
                        DatabaseManager.shared.migrateYouTubeTrackToSoundCloud(oldTrackID: oldTrack.id, replacement: scMatch)
                        migrated += 1
                    } else {
                        failed += 1
                    }
                    if nextIdx < toMigrate.count {
                        let nextT = toMigrate[nextIdx]
                        nextIdx += 1
                        group.addTask {
                            let match = await SoundCloudTrackMatcher.shared.findBestMatch(
                                title: nextT.title,
                                artist: nextT.artist,
                                durationSec: nextT.duration
                            )
                            return (nextT, match)
                        }
                    }
                }
            }
            return (migrated, downloaded.count, failed)
        }.value

        reloadLibrary()
        return result
    }

    func removeTrack(_ track: Track, fromPlaylist playlist: Playlist) {
        DatabaseManager.shared.removeTrackFromPlaylist(playlistID: playlist.id, trackID: track.id)
        reloadLibrary()
        showToast("Убрано из «\(playlist.title)»")
    }

    func tracks(for smartKind: SmartPlaylistKind) -> [Track] {
        switch smartKind {
        case .topMonth:
            let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
            return cachedTopMonthIDs.compactMap { byID[$0] }
        case .neverPlayed:
            return tracks.filter { !cachedPlayedTrackIDs.contains($0.id) }
        case .recentlyAdded:
            return Array(tracks.prefix(40))
        case .liked:
            return likedTracks
        case .soundCloud:
            return tracks.filter { $0.sourceID == "soundcloud" }
        case .youtubeMusic:
            return tracks.filter { $0.sourceID == "youtube" }
        case .localFiles:
            return tracks.filter { $0.sourceID == "local" }
        }
    }

    func saveRemoteTrack(_ remote: RemoteTrack, playImmediately: Bool = false, download: Bool = false) -> Track {
        let stored = DatabaseManager.shared.upsertTrack(remote.toTrack())
        reloadLibrary()
        if playImmediately {
            player.playQueue([stored], startIndex: 0)
        }
        if download {
            downloads.enqueue([stored])
        }
        return stored
    }

    func importLocalFiles(_ urls: [URL], intoPlaylistID playlistID: String? = nil) async {
        let summary = await LocalImportService.shared.importURLs(urls, intoPlaylistID: playlistID)
        reloadLibrary()
        var parts: [String] = []
        if summary.importedCount > 0 { parts.append("добавлено: \(summary.importedCount)") }
        if summary.restoredCount > 0 { parts.append("восстановлено: \(summary.restoredCount)") }
        if summary.duplicateCount > 0 { parts.append("дублей: \(summary.duplicateCount)") }
        if summary.failedCount > 0 { parts.append("ошибок: \(summary.failedCount)") }
        showToast(parts.isEmpty ? "Аудиофайлы не найдены" : "Импорт — " + parts.joined(separator: ", "))
    }

    @discardableResult
    func createPlaylist(title: String) -> Playlist {
        let pl = DatabaseManager.shared.createPlaylist(title: title)
        reloadLibrary()
        return pl
    }

    func deletePlaylist(_ playlist: Playlist) {
        DatabaseManager.shared.deletePlaylist(id: playlist.id)
        reloadLibrary()
    }

    func deleteTrack(_ track: Track) {
        downloads.cancelDownload(trackID: track.id)
        player.removeTrack(id: track.id)
        DatabaseManager.shared.deleteTrack(id: track.id)
        reloadLibrary()
    }
}

private struct PushedDetailTrackerModifier: ViewModifier {
    let container: AppContainer
    @State private var detailID = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear {
                container.registerPushedDetail(detailID)
            }
            .onDisappear {
                container.unregisterPushedDetail(detailID)
            }
    }
}

extension View {
    func trackPushedDetail(_ container: AppContainer) -> some View {
        modifier(PushedDetailTrackerModifier(container: container))
    }
}
