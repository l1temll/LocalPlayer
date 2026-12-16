import Foundation
import SwiftUI
import Combine

struct ArtistGroup: Identifiable, Hashable, Sendable {
    var id: String { artistKey }
    let artistKey: String
    let name: String
    let tracks: [Track]
    let playScore: Double
    let isVerified: Bool
    var representativeTrack: Track? { tracks.first }

    init(
        artistKey: String,
        name: String,
        tracks: [Track],
        playScore: Double = 0,
        isVerified: Bool = false
    ) {
        self.artistKey = artistKey
        self.name = name
        self.tracks = tracks
        self.playScore = playScore
        self.isVerified = isVerified
    }
}

struct AlbumGroup: Identifiable, Hashable, Sendable {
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
    @Published private(set) var favoriteArtists: [ArtistGroup] = []
    @Published private(set) var groupedAlbums: [AlbumGroup] = []
    @Published private(set) var cachedTopMonthIDs: [String] = []
    @Published private(set) var cachedPlayedTrackIDs: Set<String> = []
    @Published private(set) var smartPlaylistCounts: [SmartPlaylistKind: Int] = [:]
    @Published private(set) var hasStreamableNotOfflineTracks: Bool = false
    @Published private(set) var downloadActiveTracks: [Track] = []
    @Published private(set) var downloadQueuedTracks: [Track] = []
    @Published private(set) var downloadFailedTracks: [Track] = []
    @Published private(set) var downloadLegacyHLSCount: Int = 0
    @Published private(set) var downloadHasRemovableOffline: Bool = false
    @Published private(set) var cachedUsedMusicBytes: Int64 = 0
    @Published private(set) var cachedUsedArtworkBytes: Int64 = 0
    @Published private(set) var cachedFreeDeviceBytes: Int64 = 0
    @Published private(set) var cachedRemovableOfflineBytes: Int64 = 0
    @Published private(set) var hasCachedStorageMetrics: Bool = false

    private var storageMetricsOfflineKey: Int = -1
    private var storageMetricsLastRefresh: Date = .distantPast
    private var storageMetricsTask: Task<Void, Never>?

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
    private var reloadDebounceTask: Task<Void, Never>?
    private var playlistDebounceTask: Task<Void, Never>?
    private var groupingDebounceTask: Task<Void, Never>?
    private var didPrefetchTopAvatars = false

    init() {
        reloadLibrary(immediate: true)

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
            let backfilled = await Task.detached(priority: .utility) {
                DatabaseManager.shared.backfillArtistResolutionIfNeeded()
            }.value
            if backfilled > 0 {
                self.reloadLibrary(immediate: true)
            }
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
            await MainActor.run { [weak self] in
                guard let self = self, !self.didPrefetchTopAvatars, !self.favoriteArtists.isEmpty else { return }
                self.didPrefetchTopAvatars = true
                ArtistAvatarResolver.shared.prefetchTopArtists(self.favoriteArtists)
            }
        }
    }

    private struct DerivedLibraryCaches: Sendable {
        let offline: [Track]
        let liked: [Track]
        let pending: Int
        let activeDownloads: [Track]
        let queuedDownloads: [Track]
        let failedDownloads: [Track]
        let legacyHLSCount: Int
        let hasRemovableOffline: Bool
        let hasStreamableNotOffline: Bool
        let artists: [ArtistGroup]?
        let favoriteArtists: [ArtistGroup]?
        let albums: [AlbumGroup]?
    }

    private struct LibrarySnapshot: Sendable {
        let tracks: [Track]
        let playlists: [Playlist]
        let feedbackMap: [String: TrackFeedbackStatus]
        let recentlyPlayed: [Track]
        let topMonthIDs: [String]
        let playedTrackIDs: Set<String>
        let derived: DerivedLibraryCaches
    }

    nonisolated private static func buildDerivedCaches(
        from tracks: [Track],
        feedbackMap: [String: TrackFeedbackStatus],
        includeGroups: Bool,
        reuploaderKeys: Set<String> = [],
        artistProfiles: [String: ArtistProfile] = [:],
        playStats: [String: (plays: Int, completions: Int)] = [:],
        followedArtists: Set<String> = []
    ) -> DerivedLibraryCaches {
        var offline: [Track] = []
        var liked: [Track] = []
        var activeDownloads: [Track] = []
        var queuedDownloads: [Track] = []
        var failedDownloads: [Track] = []
        var legacyHLSCount = 0
        var hasRemovableOffline = false
        var hasStreamableNotOffline = false
        var pending = 0
        for t in tracks {
            if t.isAvailableOffline {
                offline.append(t)
                if t.sourceID != "local" {
                    hasRemovableOffline = true
                }
            } else if t.canStream {
                hasStreamableNotOffline = true
            }
            if (t.hlsBookmarkData != nil || t.hlsRelativePath != nil) && t.relativeAudioPath == nil {
                legacyHLSCount += 1
            }
            switch t.downloadState {
            case .downloading:
                activeDownloads.append(t)
                pending += 1
            case .queued:
                queuedDownloads.append(t)
                pending += 1
            case .failed:
                failedDownloads.append(t)
            case .downloaded, .notDownloaded:
                break
            }
            if feedbackMap[t.id] == .liked {
                liked.append(t)
            }
        }

        guard includeGroups else {
            return DerivedLibraryCaches(
                offline: offline,
                liked: liked,
                pending: pending,
                activeDownloads: activeDownloads,
                queuedDownloads: queuedDownloads,
                failedDownloads: failedDownloads,
                legacyHLSCount: legacyHLSCount,
                hasRemovableOffline: hasRemovableOffline,
                hasStreamableNotOffline: hasStreamableNotOffline,
                artists: nil,
                favoriteArtists: nil,
                albums: nil
            )
        }

        let excludedPlaceholders: Set<String> = [
            "", "неизвестный артист", "неизвестный исполнитель", "unknown artist", "soundcloud", "youtube", "youtube music"
        ]

        var tracksByArtistKey: [String: [Track]] = [:]
        var seenTrackIDsByKey: [String: Set<String>] = [:]
        var displayNameCounts: [String: [String: Int]] = [:]

        for track in tracks {
            let pKey = track.effectiveArtistKey
            if !pKey.isEmpty,
               !excludedPlaceholders.contains(pKey),
               !reuploaderKeys.contains(pKey) {
                if seenTrackIDsByKey[pKey, default: []].insert(track.id).inserted {
                    tracksByArtistKey[pKey, default: []].append(track)
                }
                let rawDisplay = track.displayArtist.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawDisplay.isEmpty {
                    displayNameCounts[pKey, default: [:]][rawDisplay, default: 0] += 1
                }
            }

            for fKey in track.featuredArtistKeys where !fKey.isEmpty && !excludedPlaceholders.contains(fKey) && !reuploaderKeys.contains(fKey) {
                if seenTrackIDsByKey[fKey, default: []].insert(track.id).inserted {
                    tracksByArtistKey[fKey, default: []].append(track)
                }
            }
        }

        var allArtists: [ArtistGroup] = []
        allArtists.reserveCapacity(tracksByArtistKey.count)

        for (key, groupTracks) in tracksByArtistKey {
            let profile = artistProfiles[key]
            let bestDisplayName: String
            if let pName = profile?.displayName.trimmingCharacters(in: .whitespacesAndNewlines), !pName.isEmpty {
                bestDisplayName = pName
            } else if let freqName = displayNameCounts[key]?.max(by: { $0.value < $1.value })?.key {
                bestDisplayName = freqName
            } else {
                bestDisplayName = key
            }

            var playScore = 0.0
            for t in groupTracks {
                let stats = playStats[t.id]
                playScore += Double(stats?.completions ?? 0) * 3.0
                playScore += Double(stats?.plays ?? 0) * 1.2
                if feedbackMap[t.id] == .liked {
                    playScore += 2.5
                }
                if !t.isDiscovery {
                    playScore += 0.8
                }
            }
            if followedArtists.contains(key) {
                playScore += 6.0
            }

            allArtists.append(
                ArtistGroup(
                    artistKey: key,
                    name: bestDisplayName,
                    tracks: groupTracks,
                    playScore: playScore,
                    isVerified: profile?.isVerified ?? false
                )
            )
        }

        let artistsSortedAlphabetical = allArtists.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        let favoritesSorted = Array(
            allArtists
                .filter { $0.tracks.contains { !$0.isDiscovery || feedbackMap[$0.id] == .liked } }
                .sorted {
                    if abs($0.playScore - $1.playScore) > 0.01 {
                        return $0.playScore > $1.playScore
                    }
                    if $0.tracks.count != $1.tracks.count {
                        return $0.tracks.count > $1.tracks.count
                    }
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                .prefix(18)
        )

        let withAlbums = tracks.filter { !$0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let byAlbum = Dictionary(grouping: withAlbums) { "\($0.displayArtist)|||\($0.album)" }
        let albums = byAlbum.compactMap { (_, items) -> AlbumGroup? in
            guard let first = items.first else { return nil }
            return AlbumGroup(title: first.album, artist: first.displayArtist, tracks: items)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        return DerivedLibraryCaches(
            offline: offline,
            liked: liked,
            pending: pending,
            activeDownloads: activeDownloads,
            queuedDownloads: queuedDownloads,
            failedDownloads: failedDownloads,
            legacyHLSCount: legacyHLSCount,
            hasRemovableOffline: hasRemovableOffline,
            hasStreamableNotOffline: hasStreamableNotOffline,
            artists: artistsSortedAlphabetical,
            favoriteArtists: favoritesSorted,
            albums: albums
        )
    }

    private func applyDerivedDownloadBuckets(_ derived: DerivedLibraryCaches) {
        downloadedTracks = derived.offline
        offlineTracksCount = derived.offline.count
        pendingDownloadsCount = derived.pending
        likedTracks = derived.liked
        downloadActiveTracks = derived.activeDownloads
        downloadQueuedTracks = derived.queuedDownloads
        downloadFailedTracks = derived.failedDownloads
        downloadLegacyHLSCount = derived.legacyHLSCount
        downloadHasRemovableOffline = derived.hasRemovableOffline
        hasStreamableNotOfflineTracks = derived.hasStreamableNotOffline
    }

    private func rebuildDerivedCaches(includeGroups: Bool) {
        let derived = Self.buildDerivedCaches(from: tracks, feedbackMap: feedbackMap, includeGroups: false)
        applyDerivedDownloadBuckets(derived)
        rebuildSmartPlaylistCounts()
        if includeGroups {
            reloadLibrary(immediate: true)
        }
    }

    func reloadLibrary(immediate: Bool = false) {
        reloadDebounceTask?.cancel()
        reloadDebounceTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            guard !Task.isCancelled else { return }
            let since = Date().timeIntervalSince1970 - (30.0 * 24.0 * 3600.0)
            let snapshot = await Task.detached(priority: .utility) { () -> LibrarySnapshot in
                let fetchedTracks = DatabaseManager.shared.fetchAllTracks()
                let fetchedPlaylists = DatabaseManager.shared.fetchPlaylists()
                let fetchedFeedback = DatabaseManager.shared.fetchAllFeedback()
                let fetchedRecent = DatabaseManager.shared.fetchRecentlyPlayedTracks(limit: 14)
                let topIDs = DatabaseManager.shared.fetchTopTrackIDs(since: since, limit: 25)
                let playedIDs = DatabaseManager.shared.fetchPlayedTrackIDs()
                let reuploaders = DatabaseManager.shared.fetchReuploaderUploaderKeys()
                let profiles = DatabaseManager.shared.fetchArtistProfiles()
                let playStats = DatabaseManager.shared.fetchTrackPlayStatsMap()
                let followed = DatabaseManager.shared.fetchFollowedArtists()
                let derived = Self.buildDerivedCaches(
                    from: fetchedTracks,
                    feedbackMap: fetchedFeedback,
                    includeGroups: true,
                    reuploaderKeys: reuploaders,
                    artistProfiles: profiles,
                    playStats: playStats,
                    followedArtists: followed
                )
                return LibrarySnapshot(
                    tracks: fetchedTracks,
                    playlists: fetchedPlaylists,
                    feedbackMap: fetchedFeedback,
                    recentlyPlayed: fetchedRecent,
                    topMonthIDs: topIDs,
                    playedTrackIDs: playedIDs,
                    derived: derived
                )
            }.value
            guard !Task.isCancelled, let self = self else { return }
            self.tracks = snapshot.tracks
            self.playlists = snapshot.playlists
            self.feedbackMap = snapshot.feedbackMap
            self.recentlyPlayed = snapshot.recentlyPlayed
            self.cachedTopMonthIDs = snapshot.topMonthIDs
            self.cachedPlayedTrackIDs = snapshot.playedTrackIDs
            self.downloadedTracks = snapshot.derived.offline
            self.offlineTracksCount = snapshot.derived.offline.count
            self.pendingDownloadsCount = snapshot.derived.pending
            self.likedTracks = snapshot.derived.liked
            self.downloadActiveTracks = snapshot.derived.activeDownloads
            self.downloadQueuedTracks = snapshot.derived.queuedDownloads
            self.downloadFailedTracks = snapshot.derived.failedDownloads
            self.downloadLegacyHLSCount = snapshot.derived.legacyHLSCount
            self.downloadHasRemovableOffline = snapshot.derived.hasRemovableOffline
            self.hasStreamableNotOfflineTracks = snapshot.derived.hasStreamableNotOffline
            if let artists = snapshot.derived.artists {
                self.groupedArtists = artists
            }
            if let favorites = snapshot.derived.favoriteArtists {
                self.favoriteArtists = favorites
                if !self.didPrefetchTopAvatars && !favorites.isEmpty && self.network.isConnected {
                    self.didPrefetchTopAvatars = true
                    ArtistAvatarResolver.shared.prefetchTopArtists(favorites)
                }
            }
            if let albums = snapshot.derived.albums {
                self.groupedAlbums = albums
            }
            self.rebuildSmartPlaylistCounts()
            if !self.hasCachedStorageMetrics || self.storageMetricsOfflineKey != self.offlineTracksCount {
                self.refreshStorageMetrics(force: false)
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
                self?.rebuildSmartPlaylistCounts()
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
        feedbackMap[trackID] = next
        if next == .liked, let idx = tracks.firstIndex(where: { $0.id == trackID }) {
            tracks[idx].isDiscovery = false
        }
        likedTracks = tracks.filter { feedbackMap[$0.id] == .liked }
        rebuildSmartPlaylistCounts()
        showToast(next == .liked ? "Добавлено в избранное" : "Убрано из избранного")

        let matchedTrack = tracks.first(where: { $0.id == trackID })
            ?? recentlyPlayed.first(where: { $0.id == trackID })
            ?? player.queueItems.first(where: { $0.track.id == trackID })?.track

        if next == .liked, let matchedTrack {
            player.notifyTrackLiked(matchedTrack)
            if UserDefaults.standard.bool(forKey: "lp_auto_download_liked"),
               matchedTrack.canStream && !matchedTrack.isAvailableOffline {
                downloads.enqueue([matchedTrack])
            }
        }

        let shouldAutoDownload = (next == .liked)
            && (matchedTrack == nil)
            && UserDefaults.standard.bool(forKey: "lp_auto_download_liked")

        Task.detached(priority: .utility) { [weak self] in
            DatabaseManager.shared.setFeedback(trackID: trackID, status: next)
            if shouldAutoDownload, let dbTrack = DatabaseManager.shared.fetchTrack(id: trackID),
               dbTrack.canStream && !dbTrack.isAvailableOffline {
                await MainActor.run { [weak self] in
                    self?.player.notifyTrackLiked(dbTrack)
                    self?.downloads.enqueue([dbTrack])
                }
            }
        }
    }

    func toggleDislike(trackID: String) {
        theme.triggerHaptic(.light)
        let current = feedback(for: trackID)
        let next: TrackFeedbackStatus = (current == .disliked) ? .neutral : .disliked
        feedbackMap[trackID] = next
        likedTracks = tracks.filter { feedbackMap[$0.id] == .liked }
        if next == .disliked {
            if let matchedTrack = tracks.first(where: { $0.id == trackID })
                ?? player.queueItems.first(where: { $0.track.id == trackID })?.track {
                player.notifyTrackDisliked(matchedTrack)
            }
            if player.currentTrack?.id == trackID {
                player.nextTrack(userInitiated: true)
            }
        }
        Task.detached(priority: .utility) {
            DatabaseManager.shared.setFeedback(trackID: trackID, status: next)
        }
    }

    func startWave(mode: WaveMode, seedTrack: Track? = nil, moreDiscovery: Bool = false) {
        let offlineOnly = !network.isConnected
        let allTracksSnapshot = tracks
        let effectiveSeed = seedTrack ?? player.currentTrack
        Task.detached(priority: .utility) { [weak self] in
            let waveQueue = RecommendationEngine.shared.buildQueue(
                mode: mode,
                allTracks: allTracksSnapshot,
                seedTrack: effectiveSeed,
                offlineOnly: offlineOnly,
                limit: 60,
                moreDiscovery: moreDiscovery
            )
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                guard !waveQueue.isEmpty else {
                    self.showToast(offlineOnly ? "Нет скачанных треков для офлайн-волны" : "Сначала добавьте треки в медиатеку")
                    return
                }
                self.player.playQueue(waveQueue, startIndex: 0, waveMode: mode, moreDiscovery: moreDiscovery)
                self.showToast(moreDiscovery && mode == .myWave ? "Запущена «Моя волна» (больше нового)" : "Запущена «\(mode.rawValue)»")
            }
        }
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
        player.markTrackAddedToPlaylist(trackID: track.id)
        showToast("Добавлено в «\(playlist.title)»")
        Task.detached(priority: .utility) { [weak self] in
            var nonDiscoveryTrack = track
            nonDiscoveryTrack.isDiscovery = false
            DatabaseManager.shared.upsertTrack(nonDiscoveryTrack)
            DatabaseManager.shared.addTrackToPlaylist(playlistID: playlist.id, trackID: track.id)
            await MainActor.run { [weak self] in
                self?.reloadLibrary()
            }
        }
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
                customToast = "Импортировано: \(spotifyRes.matchedCount) • Не найдено: \(unmatchedTracks.count)"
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

        let missingToPersist = unmatchedTracks
        let (playlist, storedTracks) = await Task.detached(priority: .utility) { () -> (Playlist, [Track]) in
            ArtistAvatarResolver.shared.registerOfficialProfiles(from: remotePlaylist.tracks)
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

            let nowTs = Date().timeIntervalSince1970
            let missingRecords = missingToPersist.map { stub in
                PlaylistMissingTrack(
                    id: UUID().uuidString,
                    playlistID: pl.id,
                    originalTitle: stub.title,
                    originalArtist: stub.artist,
                    durationMs: max(0, Int((stub.durationSec * 1000.0).rounded())),
                    sourcePlatform: "Spotify",
                    reason: "Не найдено точное совпадение",
                    position: stub.position,
                    createdAt: nowTs
                )
            }
            DatabaseManager.shared.setPlaylistMissingTracks(playlistID: pl.id, items: missingRecords)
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

        let existingTracks = await Task.detached(priority: .utility) {
            DatabaseManager.shared.fetchTracks(inPlaylist: playlist.id)
        }.value
        let existingPairSet = Set(existingTracks.map { "\($0.sourceID)::\($0.remoteID)" })
        let hadOffline = existingTracks.contains { $0.isAvailableOffline }

        let remotePlaylist: RemotePlaylist
        var unmatchedRefresh: [SpotifyTrackStub] = []
        if SpotifyImportService.shared.canHandle(urlString: sourceStr) {
            let res = try await SpotifyImportService.shared.resolveAndMatchPlaylist(
                from: sourceStr,
                preferredSource: .soundcloud,
                onProgress: { _, _, _ in }
            )
            remotePlaylist = res.playlist
            unmatchedRefresh = res.unmatchedTracks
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

        let refreshMissing = unmatchedRefresh
        let storedTracks = await Task.detached(priority: .utility) { () -> [Track] in
            ArtistAvatarResolver.shared.registerOfficialProfiles(from: remotePlaylist.tracks)
            let stored = DatabaseManager.shared.batchUpsertTracks(remotePlaylist.tracks.map { $0.toTrack() })
            if !remotePlaylist.title.isEmpty && remotePlaylist.title != playlist.title {
                DatabaseManager.shared.updatePlaylistTitle(id: playlist.id, title: remotePlaylist.title)
            }
            DatabaseManager.shared.setPlaylistTracks(playlistID: playlist.id, trackIDs: stored.map(\.id))
            if SpotifyImportService.shared.canHandle(urlString: sourceStr) {
                let nowTs = Date().timeIntervalSince1970
                let missingRecords = refreshMissing.map { stub in
                    PlaylistMissingTrack(
                        id: UUID().uuidString,
                        playlistID: playlist.id,
                        originalTitle: stub.title,
                        originalArtist: stub.artist,
                        durationMs: max(0, Int((stub.durationSec * 1000.0).rounded())),
                        sourcePlatform: "Spotify",
                        reason: "Не найдено точное совпадение",
                        position: stub.position,
                        createdAt: nowTs
                    )
                }
                DatabaseManager.shared.setPlaylistMissingTracks(playlistID: playlist.id, items: missingRecords)
            }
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

    func removeTrack(_ track: Track, fromPlaylist playlist: Playlist) {
        DatabaseManager.shared.removeTrackFromPlaylist(playlistID: playlist.id, trackID: track.id)
        reloadLibrary()
        showToast("Убрано из «\(playlist.title)»")
    }

    func removeMissingTrack(_ missing: PlaylistMissingTrack) {
        let mid = missing.id
        Task.detached(priority: .utility) { [weak self] in
            DatabaseManager.shared.deleteMissingTrack(id: mid)
            await MainActor.run { [weak self] in
                self?.reloadLibrary()
            }
        }
    }

    func addMissingTrack(
        _ missing: PlaylistMissingTrack,
        toPlaylist playlist: Playlist,
        remote: RemoteTrack? = nil,
        localTrack: Track? = nil
    ) async -> Track? {
        let shouldAutoDownload = playlist.offlineCount > 0 || playlist.trackCount > 0 && playlist.offlineCount == playlist.trackCount
        let savedTrack: Track? = await Task.detached(priority: .utility) { () -> Track? in
            let stored: Track?
            if let remote {
                ArtistAvatarResolver.shared.registerOfficialProfiles(from: [remote])
                stored = DatabaseManager.shared.upsertTrack(remote.toTrack(isDiscovery: false))
            } else if let localTrack {
                var copy = localTrack
                copy.isDiscovery = false
                stored = DatabaseManager.shared.upsertTrack(copy)
            } else {
                stored = nil
            }
            guard let finalTrack = stored else { return nil }
            DatabaseManager.shared.insertTrackIntoPlaylist(
                playlistID: playlist.id,
                trackID: finalTrack.id,
                atPosition: missing.position
            )
            DatabaseManager.shared.deleteMissingTrack(id: missing.id)
            return finalTrack
        }.value

        guard let track = savedTrack else { return nil }
        reloadLibrary()
        if shouldAutoDownload && track.canStream && !track.isAvailableOffline {
            downloads.enqueue([track])
        }
        showToast("Добавлено в «\(playlist.title)»")
        return track
    }

    func replaceTrack(
        _ oldTrack: Track,
        inPlaylists playlists: [Playlist],
        remote: RemoteTrack? = nil,
        localTrack: Track? = nil
    ) async -> Track? {
        guard !playlists.isEmpty else { return nil }
        let shouldAutoDownload = oldTrack.isAvailableOffline || playlists.contains(where: { $0.offlineCount > 0 })
        let savedTrack: Track? = await Task.detached(priority: .utility) { () -> Track? in
            let stored: Track?
            if let remote {
                ArtistAvatarResolver.shared.registerOfficialProfiles(from: [remote])
                stored = DatabaseManager.shared.upsertTrack(remote.toTrack(isDiscovery: false))
            } else if let localTrack {
                var copy = localTrack
                copy.isDiscovery = false
                stored = DatabaseManager.shared.upsertTrack(copy)
            } else {
                stored = nil
            }
            guard let finalTrack = stored else { return nil }
            for pl in playlists {
                DatabaseManager.shared.replaceTrackInPlaylist(
                    playlistID: pl.id,
                    oldTrackID: oldTrack.id,
                    newTrackID: finalTrack.id
                )
            }
            return finalTrack
        }.value

        guard let newTrack = savedTrack else { return nil }
        player.replaceTrackInLiveQueue(oldTrackID: oldTrack.id, with: newTrack)
        reloadLibrary()
        if shouldAutoDownload && newTrack.canStream && !newTrack.isAvailableOffline {
            downloads.enqueue([newTrack])
        }
        showToast(playlists.count == 1 ? "Трек заменён в «\(playlists[0].title)»" : "Трек заменён в \(playlists.count) плейлистах")
        return newTrack
    }

    // MARK: - Artist Resolution for Cross-App Navigation

    struct ArtistChoice: Identifiable, Hashable, Sendable {
        var id: String { key }
        let key: String
        let name: String
    }

    func artistChoices(for track: Track) -> [ArtistChoice] {
        let resolved = ArtistResolver.resolve(track: track)
        var choices: [ArtistChoice] = []
        var seen = Set<String>()

        let primaryKey = track.effectiveArtistKey.isEmpty ? resolved.artistKey : track.effectiveArtistKey
        let primaryName = track.displayArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primaryKey.isEmpty && seen.insert(primaryKey).inserted {
            let groupName = groupedArtists.first(where: { $0.artistKey == primaryKey })?.name ?? (primaryName.isEmpty ? resolved.canonicalArtist : primaryName)
            choices.append(ArtistChoice(key: primaryKey, name: groupName))
        }

        for (idx, fKey) in resolved.featuredArtistKeys.enumerated() where !fKey.isEmpty && seen.insert(fKey).inserted {
            let fallbackName = resolved.featuredArtists.indices.contains(idx) ? resolved.featuredArtists[idx] : fKey
            let groupName = groupedArtists.first(where: { $0.artistKey == fKey })?.name ?? fallbackName
            choices.append(ArtistChoice(key: fKey, name: groupName))
        }

        for fKey in track.featuredArtistKeys where !fKey.isEmpty && seen.insert(fKey).inserted {
            let groupName = groupedArtists.first(where: { $0.artistKey == fKey })?.name ?? fKey
            choices.append(ArtistChoice(key: fKey, name: groupName))
        }

        return choices
    }

    func artistChoices(for remote: RemoteTrack) -> [ArtistChoice] {
        let resolved = ArtistResolver.resolve(remoteTrack: remote)
        var choices: [ArtistChoice] = []
        var seen = Set<String>()

        if !resolved.artistKey.isEmpty && seen.insert(resolved.artistKey).inserted {
            let name = groupedArtists.first(where: { $0.artistKey == resolved.artistKey })?.name ?? resolved.canonicalArtist
            choices.append(ArtistChoice(key: resolved.artistKey, name: name))
        }
        for (idx, fKey) in resolved.featuredArtistKeys.enumerated() where !fKey.isEmpty && seen.insert(fKey).inserted {
            let fallbackName = resolved.featuredArtists.indices.contains(idx) ? resolved.featuredArtists[idx] : fKey
            let name = groupedArtists.first(where: { $0.artistKey == fKey })?.name ?? fallbackName
            choices.append(ArtistChoice(key: fKey, name: name))
        }
        return choices
    }

    func resolveArtistGroup(key: String, displayName: String) -> ArtistGroup {
        let normalizedKey = key.isEmpty ? ArtistResolver.artistKey(for: displayName) : key
        if let existing = groupedArtists.first(where: { $0.artistKey == normalizedKey }) {
            return existing
        }
        return ArtistGroup(
            artistKey: normalizedKey,
            name: displayName.isEmpty ? normalizedKey : displayName,
            tracks: [],
            playScore: 0,
            isVerified: false
        )
    }

    func refreshStorageMetrics(force: Bool = false) {
        let now = Date()
        let currentOfflineKey = offlineTracksCount
        if !force,
           hasCachedStorageMetrics,
           storageMetricsOfflineKey == currentOfflineKey,
           now.timeIntervalSince(storageMetricsLastRefresh) < 12.0 {
            return
        }
        storageMetricsTask?.cancel()
        storageMetricsTask = Task { [weak self] in
            let metrics = await Task.detached(priority: .utility) { () -> (Int64, Int64, Int64, Int64) in
                let dirMusic = StorageManager.shared.totalMusicBytes()
                let hlsMusic = DatabaseManager.shared.totalHLSBytes()
                let art = StorageManager.shared.totalArtworkBytes()
                let free = StorageManager.shared.availableDeviceBytes()
                let streamBytes = DatabaseManager.shared.fetchAllTracks()
                    .filter { $0.isAvailableOffline && $0.sourceID != "local" }
                    .reduce(Int64(0)) { $0 + DownloadManager.diskBytesForTrack($1) }
                return (dirMusic + hlsMusic, art, free, streamBytes)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.cachedUsedMusicBytes = metrics.0
            self.cachedUsedArtworkBytes = metrics.1
            self.cachedFreeDeviceBytes = metrics.2
            self.cachedRemovableOfflineBytes = metrics.3
            self.storageMetricsOfflineKey = currentOfflineKey
            self.storageMetricsLastRefresh = Date()
            self.hasCachedStorageMetrics = true
        }
    }

    func smartPlaylistCount(for smartKind: SmartPlaylistKind) -> Int {
        smartPlaylistCounts[smartKind] ?? 0
    }

    private func rebuildSmartPlaylistCounts() {
        var topMonthCount = 0
        if !cachedTopMonthIDs.isEmpty {
            let trackIDSet = Set(tracks.map(\.id))
            for id in cachedTopMonthIDs where trackIDSet.contains(id) {
                topMonthCount += 1
            }
        }

        var neverPlayedCount = 0
        var soundCloudCount = 0
        var youtubeCount = 0
        var localCount = 0
        for track in tracks {
            if !cachedPlayedTrackIDs.contains(track.id) { neverPlayedCount += 1 }
            switch track.sourceID {
            case "soundcloud": soundCloudCount += 1
            case "youtube": youtubeCount += 1
            case "local": localCount += 1
            default: break
            }
        }

        smartPlaylistCounts = [
            .topMonth: topMonthCount,
            .neverPlayed: neverPlayedCount,
            .recentlyAdded: min(tracks.count, 40),
            .liked: likedTracks.count,
            .soundCloud: soundCloudCount,
            .youtubeMusic: youtubeCount,
            .localFiles: localCount
        ]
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
        ArtistAvatarResolver.shared.registerOfficialProfiles(from: [remote])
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
