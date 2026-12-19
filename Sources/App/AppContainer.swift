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
    @Published private(set) var offlineSourcePairs: Set<String> = []
    @Published private(set) var pendingDownloadsCount: Int = 0
    @Published private(set) var favoriteTracks: [Track] = []
    @Published private(set) var favoriteTrackIDs: Set<String> = []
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

    private var storageMetricsOfflineKey: (count: Int, totalFileSize: Int64) = (-1, -1)
    private var storageMetricsLastRefresh: Date = .distantPast
    private var storageMetricsTask: Task<Void, Never>?

    @Published var selectedTab: AppTabID = .listen
    @Published var isShowingNowPlaying: Bool = false
    @Published var isShowingImportSheet: Bool = false
    @Published var pendingImportURL: String = ""
    @Published var isShowingCustomization: Bool = false
    @Published var inspectingTrack: Track?
    @Published var addToPlaylistTrack: Track?
    @Published var shareSheetItem: ShareSheetItem?
    @Published var shareFallbackURL: URL?
    @Published var showShareFallbackAlert: Bool = false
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
    let networkQuality = NetworkQualityMonitor.shared
    let theme = ThemeManager.shared

    private var toastTask: Task<Void, Never>?
    private var reloadDebounceTask: Task<Void, Never>?
    private var playlistDebounceTask: Task<Void, Never>?
    private var groupingDebounceTask: Task<Void, Never>?
    private var derivedBucketsTask: Task<Void, Never>?
    private var pendingGroupingNeedsFullReload = false
    private var artistNameByKey: [String: String] = [:]
    private var artistChoicesCache: [String: [ArtistChoice]] = [:]
    private let dbWriteQueue = DispatchQueue(label: "dev.localplayer.app.dbwrite", qos: .utility)
    private var didPrefetchTopAvatars = false

    deinit {
        storageMetricsTask?.cancel()
        toastTask?.cancel()
        reloadDebounceTask?.cancel()
        playlistDebounceTask?.cancel()
        groupingDebounceTask?.cancel()
        derivedBucketsTask?.cancel()
    }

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
        player.onShowToast = { [weak self] msg in
            self?.showToast(msg)
        }

        Task { [weak self] in
            guard let self = self else { return }
            let backfilled = await Task.detached(priority: .utility) {
                DatabaseManager.shared.backfillArtistResolutionIfNeeded()
            }.value
            let liveIDs = await self.downloads.reconcileActiveBackgroundTasks()
            let repaired = await Task.detached(priority: .utility) {
                DatabaseManager.shared.verifyOfflineIntegrity(activeDownloadTrackIDs: liveIDs)
            }.value
            if backfilled > 0 || repaired > 0 {
                self.reloadLibrary(immediate: true)
            }
            if repaired > 0 {
                self.showToast("Восстановлено статусов офлайн: \(repaired)")
            }
            await self.network.waitForInitialPath()
            self.downloads.pumpQueue()
            LoudnessAnalyzer.shared.startBackgroundQueueAnalysisIfNeeded { [weak self] tid, ldb, peak in
                Task { @MainActor [weak self] in
                    self?.applyAnalyzedLoudnessInMemory(trackID: tid, loudnessDB: ldb, peakLinear: peak)
                }
            }
            guard !self.didPrefetchTopAvatars, !self.favoriteArtists.isEmpty else { return }
            self.didPrefetchTopAvatars = true
            ArtistAvatarResolver.shared.prefetchTopArtists(self.favoriteArtists)
        }
    }

    private struct DerivedLibraryCaches: Sendable {
        let offline: [Track]
        let offlineSourcePairs: Set<String>
        let favorites: [Track]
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
        let smartCounts: [SmartPlaylistKind: Int]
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
        var offlinePairs = Set<String>()
        var favorites: [Track] = []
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
                offlinePairs.insert("\(t.sourceID)::\(t.remoteID)")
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
            if t.isFavorite {
                favorites.append(t)
            }
        }
        favorites.sort { ($0.favoritedAt ?? $0.dateAdded) > ($1.favoritedAt ?? $1.dateAdded) }

        guard includeGroups else {
            return DerivedLibraryCaches(
                offline: offline,
                offlineSourcePairs: offlinePairs,
                favorites: favorites,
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
            offlineSourcePairs: offlinePairs,
            favorites: favorites,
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
        if downloadedTracks != derived.offline { downloadedTracks = derived.offline }
        if offlineTracksCount != derived.offline.count { offlineTracksCount = derived.offline.count }
        if offlineSourcePairs != derived.offlineSourcePairs { offlineSourcePairs = derived.offlineSourcePairs }
        if pendingDownloadsCount != derived.pending { pendingDownloadsCount = derived.pending }
        if favoriteTracks != derived.favorites {
            favoriteTracks = derived.favorites
            favoriteTrackIDs = Set(derived.favorites.map(\.id))
        }
        if downloadActiveTracks != derived.activeDownloads { downloadActiveTracks = derived.activeDownloads }
        if downloadQueuedTracks != derived.queuedDownloads { downloadQueuedTracks = derived.queuedDownloads }
        if downloadFailedTracks != derived.failedDownloads { downloadFailedTracks = derived.failedDownloads }
        if downloadLegacyHLSCount != derived.legacyHLSCount { downloadLegacyHLSCount = derived.legacyHLSCount }
        if downloadHasRemovableOffline != derived.hasRemovableOffline { downloadHasRemovableOffline = derived.hasRemovableOffline }
        if hasStreamableNotOfflineTracks != derived.hasStreamableNotOffline { hasStreamableNotOfflineTracks = derived.hasStreamableNotOffline }
    }

    private func scheduleDerivedBucketsRefresh() {
        derivedBucketsTask?.cancel()
        let tracksSnapshot = tracks
        let feedbackSnapshot = feedbackMap
        let topMonthSnapshot = cachedTopMonthIDs
        let playedSnapshot = cachedPlayedTrackIDs

        derivedBucketsTask = Task { [weak self] in
            let computed = await Task.detached(priority: .utility) { () -> (DerivedLibraryCaches, [SmartPlaylistKind: Int]) in
                let derived = Self.buildDerivedCaches(from: tracksSnapshot, feedbackMap: feedbackSnapshot, includeGroups: false)
                let counts = Self.computeSmartPlaylistCounts(
                    tracks: tracksSnapshot,
                    likedCount: derived.favorites.count,
                    topMonthIDs: topMonthSnapshot,
                    playedTrackIDs: playedSnapshot
                )
                return (derived, counts)
            }.value
            guard !Task.isCancelled, let self = self else { return }
            self.applyDerivedDownloadBuckets(computed.0)
            if self.smartPlaylistCounts != computed.1 {
                self.smartPlaylistCounts = computed.1
            }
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
                let reuploaders = DatabaseManager.shared.fetchReuploaderUploaderKeys()
                let profiles = DatabaseManager.shared.fetchArtistProfiles()
                let playStats = DatabaseManager.shared.fetchTrackPlayStatsMap()
                let playedIDs = Set(playStats.keys)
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
                let smartCounts = Self.computeSmartPlaylistCounts(
                    tracks: fetchedTracks,
                    likedCount: derived.favorites.count,
                    topMonthIDs: topIDs,
                    playedTrackIDs: playedIDs
                )
                return LibrarySnapshot(
                    tracks: fetchedTracks,
                    playlists: fetchedPlaylists,
                    feedbackMap: fetchedFeedback,
                    recentlyPlayed: fetchedRecent,
                    topMonthIDs: topIDs,
                    playedTrackIDs: playedIDs,
                    derived: derived,
                    smartCounts: smartCounts
                )
            }.value
            guard !Task.isCancelled, let self = self else { return }
            if self.tracks != snapshot.tracks { self.tracks = snapshot.tracks }
            let playlistsChanged = self.playlists != snapshot.playlists
            if playlistsChanged {
                self.playlists = snapshot.playlists
                PlaylistCollageCache.invalidateAll()
            }
            if self.feedbackMap != snapshot.feedbackMap { self.feedbackMap = snapshot.feedbackMap }
            if self.recentlyPlayed != snapshot.recentlyPlayed { self.recentlyPlayed = snapshot.recentlyPlayed }
            if self.cachedTopMonthIDs != snapshot.topMonthIDs { self.cachedTopMonthIDs = snapshot.topMonthIDs }
            if self.cachedPlayedTrackIDs != snapshot.playedTrackIDs { self.cachedPlayedTrackIDs = snapshot.playedTrackIDs }
            self.applyDerivedDownloadBuckets(snapshot.derived)
            if let artists = snapshot.derived.artists, self.groupedArtists != artists {
                self.groupedArtists = artists
                self.artistNameByKey = Dictionary(artists.map { ($0.artistKey, $0.name) }, uniquingKeysWith: { first, _ in first })
                self.artistChoicesCache.removeAll()
            }
            if let favorites = snapshot.derived.favoriteArtists {
                if self.favoriteArtists != favorites {
                    self.favoriteArtists = favorites
                }
                if !self.didPrefetchTopAvatars && !favorites.isEmpty && self.network.isConnected {
                    self.didPrefetchTopAvatars = true
                    ArtistAvatarResolver.shared.prefetchTopArtists(favorites)
                }
            }
            if let albums = snapshot.derived.albums, self.groupedAlbums != albums {
                self.groupedAlbums = albums
            }
            if self.smartPlaylistCounts != snapshot.smartCounts {
                self.smartPlaylistCounts = snapshot.smartCounts
            }
        }
    }

    func updateSingleTrackInMemory(id: String) {
        Task.detached(priority: .utility) { [weak self] in
            guard let updated = DatabaseManager.shared.fetchTrack(id: id) else { return }
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                guard let prev = self.tracks.first(where: { $0.id == id }) else {
                    self.reloadLibrary()
                    return
                }
                let metadataChanged = prev.title != updated.title
                    || prev.artist != updated.artist
                    || prev.album != updated.album
                    || prev.genre != updated.genre
                    || prev.canonicalArtist != updated.canonicalArtist
                    || prev.cleanTitle != updated.cleanTitle
                    || prev.artistKey != updated.artistKey
                    || prev.featuredArtistKeys != updated.featuredArtistKeys
                    || prev.isDiscovery != updated.isDiscovery

                if let idx = self.tracks.firstIndex(where: { $0.id == id }) {
                    if self.tracks[idx] != updated {
                        self.tracks[idx] = updated
                    }
                }
                if let rIdx = self.recentlyPlayed.firstIndex(where: { $0.id == id }) {
                    if self.recentlyPlayed[rIdx] != updated {
                        self.recentlyPlayed[rIdx] = updated
                    }
                }

                if metadataChanged {
                    self.pendingGroupingNeedsFullReload = true
                    self.artistChoicesCache = self.artistChoicesCache.filter { !$0.key.hasPrefix("\(id)|") }
                }
                self.scheduleDerivedBucketsRefresh()

                if self.playlistDebounceTask == nil {
                    self.playlistDebounceTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        guard let self = self else { return }
                        self.playlistDebounceTask = nil
                        guard !Task.isCancelled else { return }
                        let freshPlaylists = await Task.detached(priority: .utility) {
                            DatabaseManager.shared.fetchPlaylists()
                        }.value
                        guard !Task.isCancelled, self.playlists != freshPlaylists else { return }
                        self.playlists = freshPlaylists
                    }
                }

                if self.groupingDebounceTask == nil {
                    self.groupingDebounceTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        guard let self = self else { return }
                        self.groupingDebounceTask = nil
                        guard !Task.isCancelled, self.pendingGroupingNeedsFullReload else { return }
                        self.pendingGroupingNeedsFullReload = false
                        self.reloadLibrary(immediate: true)
                    }
                }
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
                guard let self = self else { return }
                if self.recentlyPlayed != recent { self.recentlyPlayed = recent }
                if self.cachedTopMonthIDs != topIDs { self.cachedTopMonthIDs = topIDs }
                if self.cachedPlayedTrackIDs != playedIDs { self.cachedPlayedTrackIDs = playedIDs }
                self.scheduleDerivedBucketsRefresh()
            }
        }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(theme.springAnimation) {
            toastMessage = message
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self else { return }
            withAnimation(self.theme.springAnimation) {
                self.toastMessage = nil
            }
        }
    }

    func feedback(for trackID: String) -> TrackFeedbackStatus {
        feedbackMap[trackID] ?? .neutral
    }

    func isFavorite(_ trackID: String) -> Bool {
        favoriteTrackIDs.contains(trackID)
    }

    func toggleFavorite(trackID: String) {
        if let found = tracks.first(where: { $0.id == trackID })
            ?? recentlyPlayed.first(where: { $0.id == trackID })
            ?? favoriteTracks.first(where: { $0.id == trackID })
            ?? player.queueItems.first(where: { $0.track.id == trackID })?.track {
            toggleFavorite(found)
            return
        }
        theme.triggerHaptic(.light)
        let next = !isFavorite(trackID)
        let now = Date().timeIntervalSince1970
        if next {
            favoriteTrackIDs.insert(trackID)
        } else {
            favoriteTrackIDs.remove(trackID)
            favoriteTracks.removeAll { $0.id == trackID }
        }
        smartPlaylistCounts[.liked] = favoriteTrackIDs.count
        showToast(next ? "Добавлено в Избранное" : "Убрано из Избранного")

        let autoDownloadEnabled = next && UserDefaults.standard.bool(forKey: "lp_auto_download_liked")
        dbWriteQueue.async { [weak self] in
            DatabaseManager.shared.setFavorite(trackID: trackID, isFavorite: next, favoritedAt: now)
            let dbTrack: Track? = autoDownloadEnabled ? DatabaseManager.shared.fetchTrack(id: trackID) : nil
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if let dbTrack, dbTrack.canStream && !dbTrack.isAvailableOffline {
                    self.downloads.enqueue([dbTrack])
                }
                self.reloadLibrary()
            }
        }
    }

    func toggleFavorite(_ track: Track) {
        theme.triggerHaptic(.light)
        let trackID = track.id
        let next = !isFavorite(trackID)
        let now = Date().timeIntervalSince1970

        var updatedTrack = track
        updatedTrack.isFavorite = next
        updatedTrack.favoritedAt = next ? now : nil
        if next {
            updatedTrack.isDiscovery = false
        }

        if let idx = tracks.firstIndex(where: { $0.id == trackID }) {
            tracks[idx].isFavorite = next
            tracks[idx].favoritedAt = updatedTrack.favoritedAt
            if next { tracks[idx].isDiscovery = false }
        }
        if let rIdx = recentlyPlayed.firstIndex(where: { $0.id == trackID }) {
            recentlyPlayed[rIdx].isFavorite = next
            recentlyPlayed[rIdx].favoritedAt = updatedTrack.favoritedAt
            if next { recentlyPlayed[rIdx].isDiscovery = false }
        }
        if let dIdx = downloadedTracks.firstIndex(where: { $0.id == trackID }) {
            downloadedTracks[dIdx].isFavorite = next
            downloadedTracks[dIdx].favoritedAt = updatedTrack.favoritedAt
            if next { downloadedTracks[dIdx].isDiscovery = false }
        }

        if next {
            favoriteTrackIDs.insert(trackID)
            favoriteTracks.removeAll { $0.id == trackID }
            favoriteTracks.insert(updatedTrack, at: 0)
        } else {
            favoriteTrackIDs.remove(trackID)
            favoriteTracks.removeAll { $0.id == trackID }
        }
        smartPlaylistCounts[.liked] = favoriteTrackIDs.count
        showToast(next ? "Добавлено в Избранное" : "Убрано из Избранного")

        let shouldAutoDownload = next
            && UserDefaults.standard.bool(forKey: "lp_auto_download_liked")
            && updatedTrack.canStream
            && !updatedTrack.isAvailableOffline

        let trackToPersist = updatedTrack
        dbWriteQueue.async { [weak self] in
            let persistedTrack: Track
            if let existing = DatabaseManager.shared.fetchTrack(id: trackID) {
                persistedTrack = existing
            } else {
                persistedTrack = DatabaseManager.shared.upsertTrack(trackToPersist)
            }
            let targetID = persistedTrack.id
            DatabaseManager.shared.setFavorite(trackID: targetID, isFavorite: next, favoritedAt: now)
            if targetID != trackID || shouldAutoDownload {
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if shouldAutoDownload && persistedTrack.canStream && !persistedTrack.isAvailableOffline {
                        self.downloads.enqueue([persistedTrack])
                    }
                    if targetID != trackID {
                        self.reloadLibrary()
                    }
                }
            }
        }
    }

    func toggleLike(trackID: String) {
        theme.triggerHaptic(.light)
        let current = feedback(for: trackID)
        let next: TrackFeedbackStatus = (current == .liked) ? .neutral : .liked
        feedbackMap[trackID] = next

        var matchedTrack: Track?
        if let idx = tracks.firstIndex(where: { $0.id == trackID }) {
            if next == .liked {
                tracks[idx].isDiscovery = false
            }
            matchedTrack = tracks[idx]
        } else {
            matchedTrack = recentlyPlayed.first(where: { $0.id == trackID })
                ?? favoriteTracks.first(where: { $0.id == trackID })
                ?? player.queueItems.first(where: { $0.track.id == trackID })?.track
        }

        showToast(next == .liked ? "Отмечено «Нравится»" : "Оценка снята")

        if next == .liked, let matchedTrack {
            player.notifyTrackLiked(matchedTrack)
        }

        let trackToPersist: Track? = matchedTrack.map {
            var copy = $0
            if next == .liked { copy.isDiscovery = false }
            return copy
        }
        dbWriteQueue.async { [weak self] in
            let targetID: String
            if DatabaseManager.shared.fetchTrack(id: trackID) != nil {
                targetID = trackID
            } else if let toPersist = trackToPersist {
                let stored = DatabaseManager.shared.upsertTrack(toPersist)
                targetID = stored.id
            } else {
                targetID = trackID
            }
            DatabaseManager.shared.setFeedback(trackID: targetID, status: next)
            if targetID != trackID {
                Task { @MainActor [weak self] in
                    self?.feedbackMap[targetID] = next
                    self?.reloadLibrary()
                }
            }
        }
    }

    func toggleDislike(trackID: String) {
        theme.triggerHaptic(.light)
        let current = feedback(for: trackID)
        let next: TrackFeedbackStatus = (current == .disliked) ? .neutral : .disliked
        feedbackMap[trackID] = next

        let matchedTrack = tracks.first(where: { $0.id == trackID })
            ?? recentlyPlayed.first(where: { $0.id == trackID })
            ?? favoriteTracks.first(where: { $0.id == trackID })
            ?? player.queueItems.first(where: { $0.track.id == trackID })?.track

        if next == .disliked {
            if let matchedTrack {
                player.notifyTrackDisliked(matchedTrack)
            }
            if player.currentTrack?.id == trackID {
                player.nextTrack(userInitiated: true)
            }
            showToast("Меньше такого")
        } else {
            showToast("Оценка снята")
        }
        dbWriteQueue.async { [weak self] in
            let targetID: String
            if DatabaseManager.shared.fetchTrack(id: trackID) != nil {
                targetID = trackID
            } else if let toPersist = matchedTrack {
                let stored = DatabaseManager.shared.upsertTrack(toPersist)
                targetID = stored.id
            } else {
                targetID = trackID
            }
            DatabaseManager.shared.setFeedback(trackID: targetID, status: next)
            if targetID != trackID {
                Task { @MainActor [weak self] in
                    self?.feedbackMap[targetID] = next
                    self?.reloadLibrary()
                }
            }
        }
    }

    func requestShareTrack(_ track: Track) {
        theme.triggerHaptic(.light)
        Task { [weak self] in
            let result = await TrackShareService.shared.prepareShareItem(for: track)
            guard let self else { return }
            switch result {
            case .file(let url):
                self.shareSheetItem = ShareSheetItem(activityItems: [url])
            case .notDownloaded(let fallbackURL):
                self.showToast("Сначала скачайте трек для отправки файлом")
                if let fallbackURL {
                    self.shareFallbackURL = fallbackURL
                    self.showShareFallbackAlert = true
                }
            }
        }
    }

    func applyArtworkPath(trackID: String, relativePath: String) {
        if let idx = tracks.firstIndex(where: { $0.id == trackID }),
           tracks[idx].relativeArtworkPath != relativePath {
            tracks[idx].relativeArtworkPath = relativePath
        }
        if let idx = downloadedTracks.firstIndex(where: { $0.id == trackID }),
           downloadedTracks[idx].relativeArtworkPath != relativePath {
            downloadedTracks[idx].relativeArtworkPath = relativePath
        }
        if let idx = favoriteTracks.firstIndex(where: { $0.id == trackID }),
           favoriteTracks[idx].relativeArtworkPath != relativePath {
            favoriteTracks[idx].relativeArtworkPath = relativePath
        }
        if let idx = recentlyPlayed.firstIndex(where: { $0.id == trackID }),
           recentlyPlayed[idx].relativeArtworkPath != relativePath {
            recentlyPlayed[idx].relativeArtworkPath = relativePath
        }
        if player.queueItems.contains(where: { $0.track.id == trackID }) {
            player.refreshTrackMetadata(trackID: trackID)
        }
    }

    func setArtistFollowed(_ artistName: String, followed: Bool) {
        let trimmed = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = ArtistResolver.artistKey(for: trimmed)
        if !key.isEmpty {
            if followed {
                if !favoriteArtists.contains(where: { $0.artistKey == key }) {
                    let group = groupedArtists.first(where: { $0.artistKey == key })
                        ?? ArtistGroup(artistKey: key, name: trimmed, tracks: [], playScore: 6.0)
                    favoriteArtists.insert(group, at: 0)
                }
            } else {
                favoriteArtists.removeAll { $0.artistKey == key }
            }
        }
        dbWriteQueue.async { [weak self] in
            DatabaseManager.shared.setArtistFollowed(trimmed, followed: followed)
            Task { @MainActor [weak self] in
                self?.reloadLibrary()
            }
        }
    }

    private func applyAnalyzedLoudnessInMemory(trackID: String, loudnessDB: Double, peakLinear: Double) {
        if let idx = tracks.firstIndex(where: { $0.id == trackID }) {
            tracks[idx].loudnessDB = loudnessDB
            tracks[idx].peakLinear = peakLinear
        }
        if let idx = downloadedTracks.firstIndex(where: { $0.id == trackID }) {
            downloadedTracks[idx].loudnessDB = loudnessDB
            downloadedTracks[idx].peakLinear = peakLinear
        }
        if let idx = favoriteTracks.firstIndex(where: { $0.id == trackID }) {
            favoriteTracks[idx].loudnessDB = loudnessDB
            favoriteTracks[idx].peakLinear = peakLinear
        }
        if let idx = recentlyPlayed.firstIndex(where: { $0.id == trackID }) {
            recentlyPlayed[idx].loudnessDB = loudnessDB
            recentlyPlayed[idx].peakLinear = peakLinear
        }
    }

    func startWave(mode: WaveMode, seedTrack: Track? = nil, moreDiscovery: Bool = false) {
        let offlineOnly = (networkQuality.mode == .offlineOnly)
        let allTracksSnapshot = tracks
        let effectiveSeed = seedTrack ?? player.currentTrack
        Task.detached(priority: .utility) { [weak self] in
            let poolForQueue: [Track]
            if offlineOnly {
                poolForQueue = allTracksSnapshot.filter {
                    $0.isAvailableOffline && StorageManager.shared.verifyAudioExistsOnDisk(for: $0)
                }
            } else {
                poolForQueue = allTracksSnapshot
            }
            let waveQueue = RecommendationEngine.shared.buildQueue(
                mode: mode,
                allTracks: poolForQueue,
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
                if offlineOnly && mode == .myWave {
                    self.showToast("Нет сети / EDGE — играем офлайн-треки")
                } else {
                    self.showToast(moreDiscovery && mode == .myWave ? "Запущена «Моя волна» (больше нового)" : "Запущена «\(mode.rawValue)»")
                }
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
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTitle = trimmedTitle.isEmpty ? "Без названия" : trimmedTitle
        let safeArtist = trimmedArtist.isEmpty ? "Неизвестный исполнитель" : trimmedArtist
        let trimmedAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGenre = genre.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = ArtistResolver.resolve(title: safeTitle, uploader: safeArtist, publisherArtist: nil)

        func applyOptimistic(_ track: inout Track) {
            track.title = safeTitle
            track.artist = safeArtist
            track.album = trimmedAlbum
            track.genre = trimmedGenre
            track.canonicalArtist = resolved.canonicalArtist
            track.cleanTitle = resolved.cleanTitle
            track.artistKey = resolved.artistKey
            track.featuredArtistKeys = resolved.featuredArtistKeys
            track.versionTag = resolved.versionTag
        }

        if let idx = tracks.firstIndex(where: { $0.id == trackID }) {
            applyOptimistic(&tracks[idx])
        }
        if let rIdx = recentlyPlayed.firstIndex(where: { $0.id == trackID }) {
            applyOptimistic(&recentlyPlayed[rIdx])
        }
        if let lIdx = favoriteTracks.firstIndex(where: { $0.id == trackID }) {
            applyOptimistic(&favoriteTracks[lIdx])
        }
        if let dIdx = downloadedTracks.firstIndex(where: { $0.id == trackID }) {
            applyOptimistic(&downloadedTracks[dIdx])
        }
        artistChoicesCache = artistChoicesCache.filter { !$0.key.hasPrefix("\(trackID)|") }
        showToast("Свойства трека сохранены")

        dbWriteQueue.async { [weak self] in
            DatabaseManager.shared.updateTrackMetadata(
                trackID: trackID,
                title: safeTitle,
                artist: safeArtist,
                album: trimmedAlbum,
                genre: trimmedGenre
            )
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.player.refreshTrackMetadata(trackID: trackID)
                self.reloadLibrary(immediate: true)
            }
        }
    }

    func addTrack(_ track: Track, toPlaylist playlist: Playlist) {
        player.markTrackAddedToPlaylist(trackID: track.id)
        showToast("Добавлено в «\(playlist.title)»")
        let playlistID = playlist.id
        dbWriteQueue.async { [weak self] in
            var nonDiscoveryTrack = track
            nonDiscoveryTrack.isDiscovery = false
            let stored = DatabaseManager.shared.upsertTrack(nonDiscoveryTrack)
            DatabaseManager.shared.addTrackToPlaylist(playlistID: playlistID, trackID: stored.id)
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if stored.id != track.id {
                    self.player.markTrackAddedToPlaylist(trackID: stored.id)
                }
                PlaylistCollageCache.invalidate(playlistID: playlistID)
                self.reloadLibrary()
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
            let youtubeCount = existingTracks.reduce(0) { $0 + ($1.sourceID == "youtube" ? 1 : 0) }
            let preferredSource: SpotifyMatchSource = (youtubeCount > existingTracks.count / 2) ? .youtube : .soundcloud
            let res = try await SpotifyImportService.shared.resolveAndMatchPlaylist(
                from: sourceStr,
                preferredSource: preferredSource,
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

        var seenNewPairs = Set<String>()
        let newlyAdded = storedTracks.filter { track in
            let pair = "\(track.sourceID)::\(track.remoteID)"
            guard !existingPairSet.contains(pair) else { return false }
            return seenNewPairs.insert(pair).inserted
        }
        PlaylistCollageCache.invalidate(playlistID: playlist.id)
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
        showToast("Убрано из «\(playlist.title)»")
        let playlistID = playlist.id
        let trackID = track.id
        dbWriteQueue.async { [weak self] in
            DatabaseManager.shared.removeTrackFromPlaylist(playlistID: playlistID, trackID: trackID)
            Task { @MainActor [weak self] in
                PlaylistCollageCache.invalidate(playlistID: playlistID)
                self?.reloadLibrary()
            }
        }
    }

    func removeMissingTrack(_ missing: PlaylistMissingTrack) {
        let mid = missing.id
        dbWriteQueue.async { [weak self] in
            DatabaseManager.shared.deleteMissingTrack(id: mid)
            Task { @MainActor [weak self] in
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
        PlaylistCollageCache.invalidate(playlistID: playlist.id)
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
        for pl in playlists {
            PlaylistCollageCache.invalidate(playlistID: pl.id)
        }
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
        var choices: [ArtistChoice] = []
        var seen = Set<String>()

        if let storedKey = track.artistKey, !storedKey.isEmpty {
            let fallbackPrimary: String
            if let storedCanonical = track.canonicalArtist, !storedCanonical.isEmpty {
                fallbackPrimary = storedCanonical
            } else {
                fallbackPrimary = track.displayArtist
            }
            if seen.insert(storedKey).inserted {
                let groupName = artistNameByKey[storedKey] ?? fallbackPrimary
                choices.append(ArtistChoice(key: storedKey, name: groupName))
            }
            for fKey in track.featuredArtistKeys where !fKey.isEmpty && seen.insert(fKey).inserted {
                let groupName = artistNameByKey[fKey] ?? fKey
                choices.append(ArtistChoice(key: fKey, name: groupName))
            }
            return choices
        }

        let cacheKey = "\(track.id)|\(track.title)|\(track.artist)"
        if let cached = artistChoicesCache[cacheKey] {
            return cached
        }

        let resolved = ArtistResolver.resolve(track: track)
        let primaryKey = track.effectiveArtistKey.isEmpty ? resolved.artistKey : track.effectiveArtistKey
        let primaryName = track.displayArtist
        if !primaryKey.isEmpty && seen.insert(primaryKey).inserted {
            let groupName = artistNameByKey[primaryKey] ?? (primaryName.isEmpty ? resolved.canonicalArtist : primaryName)
            choices.append(ArtistChoice(key: primaryKey, name: groupName))
        }

        for (idx, fKey) in resolved.featuredArtistKeys.enumerated() where !fKey.isEmpty && seen.insert(fKey).inserted {
            let fallbackName = resolved.featuredArtists.indices.contains(idx) ? resolved.featuredArtists[idx] : fKey
            let groupName = artistNameByKey[fKey] ?? fallbackName
            choices.append(ArtistChoice(key: fKey, name: groupName))
        }

        for fKey in track.featuredArtistKeys where !fKey.isEmpty && seen.insert(fKey).inserted {
            let groupName = artistNameByKey[fKey] ?? fKey
            choices.append(ArtistChoice(key: fKey, name: groupName))
        }

        if artistChoicesCache.count > 500 {
            artistChoicesCache.removeAll(keepingCapacity: true)
        }
        artistChoicesCache[cacheKey] = choices
        return choices
    }

    func artistChoices(for remote: RemoteTrack) -> [ArtistChoice] {
        let resolved = ArtistResolver.resolve(remoteTrack: remote)
        var choices: [ArtistChoice] = []
        var seen = Set<String>()

        if !resolved.artistKey.isEmpty && seen.insert(resolved.artistKey).inserted {
            let name = artistNameByKey[resolved.artistKey] ?? resolved.canonicalArtist
            choices.append(ArtistChoice(key: resolved.artistKey, name: name))
        }
        for (idx, fKey) in resolved.featuredArtistKeys.enumerated() where !fKey.isEmpty && seen.insert(fKey).inserted {
            let fallbackName = resolved.featuredArtists.indices.contains(idx) ? resolved.featuredArtists[idx] : fKey
            let name = artistNameByKey[fKey] ?? fallbackName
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
        let totalFileSize = downloadedTracks.reduce(Int64(0)) { $0 + $1.fileSize }
        let currentOfflineKey = (count: offlineTracksCount, totalFileSize: totalFileSize)
        if !force,
           hasCachedStorageMetrics,
           storageMetricsOfflineKey.count == currentOfflineKey.count,
           storageMetricsOfflineKey.totalFileSize == currentOfflineKey.totalFileSize,
           now.timeIntervalSince(storageMetricsLastRefresh) < 12.0 {
            return
        }
        let removableTracksSnapshot = downloadedTracks.filter { $0.isAvailableOffline && $0.sourceID != "local" }
        storageMetricsTask?.cancel()
        storageMetricsTask = Task { [weak self] in
            let metrics = await Task.detached(priority: .utility) { () -> (Int64, Int64, Int64, Int64) in
                let dirMusic = StorageManager.shared.totalMusicBytes()
                let hlsMusic = DatabaseManager.shared.totalHLSBytes()
                let art = StorageManager.shared.totalArtworkBytes()
                let free = StorageManager.shared.availableDeviceBytes()
                let streamBytes = removableTracksSnapshot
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

    nonisolated private static func computeSmartPlaylistCounts(
        tracks: [Track],
        likedCount: Int,
        topMonthIDs: [String],
        playedTrackIDs: Set<String>
    ) -> [SmartPlaylistKind: Int] {
        var topMonthCount = 0
        if !topMonthIDs.isEmpty {
            let trackIDSet = Set(tracks.map(\.id))
            for id in topMonthIDs where trackIDSet.contains(id) {
                topMonthCount += 1
            }
        }

        var neverPlayedCount = 0
        var soundCloudCount = 0
        var youtubeCount = 0
        var localCount = 0
        for track in tracks {
            if !playedTrackIDs.contains(track.id) { neverPlayedCount += 1 }
            switch track.sourceID {
            case "soundcloud": soundCloudCount += 1
            case "youtube": youtubeCount += 1
            case "local": localCount += 1
            default: break
            }
        }

        return [
            .topMonth: topMonthCount,
            .neverPlayed: neverPlayedCount,
            .recentlyAdded: min(tracks.count, 40),
            .liked: likedCount,
            .soundCloud: soundCloudCount,
            .youtubeMusic: youtubeCount,
            .localFiles: localCount
        ]
    }

    func tracks(for smartKind: SmartPlaylistKind) -> [Track] {
        switch smartKind {
        case .topMonth:
            let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return cachedTopMonthIDs.compactMap { byID[$0] }
        case .neverPlayed:
            return tracks.filter { !cachedPlayedTrackIDs.contains($0.id) }
        case .recentlyAdded:
            return Array(tracks.prefix(40))
        case .liked:
            return favoriteTracks
        case .soundCloud:
            return tracks.filter { $0.sourceID == "soundcloud" }
        case .youtubeMusic:
            return tracks.filter { $0.sourceID == "youtube" }
        case .localFiles:
            return tracks.filter { $0.sourceID == "local" }
        }
    }

    func saveRemoteTrack(_ remote: RemoteTrack, playImmediately: Bool = false, download: Bool = false) -> Track {
        let existing = tracks.first { $0.sourceID == remote.sourceID && $0.remoteID == remote.remoteID }
        let candidate = existing ?? remote.toTrack()
        if existing == nil {
            tracks.insert(candidate, at: 0)
        }

        if playImmediately {
            player.playQueue([candidate], startIndex: 0)
        }

        dbWriteQueue.async { [weak self] in
            ArtistAvatarResolver.shared.registerOfficialProfiles(from: [remote])
            let stored = DatabaseManager.shared.upsertTrack(candidate)
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.reloadLibrary()
                if download {
                    self.downloads.enqueue([stored])
                }
            }
        }
        return candidate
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
        let playlist = Playlist(
            id: UUID().uuidString,
            title: title.isEmpty ? "Новый плейлист" : title,
            sourceURL: nil,
            artworkPath: nil,
            createdAt: Date().timeIntervalSince1970
        )
        playlists.insert(playlist, at: 0)
        dbWriteQueue.async { [weak self] in
            DatabaseManager.shared.insertPlaylist(playlist)
            Task { @MainActor [weak self] in
                self?.reloadLibrary()
            }
        }
        return playlist
    }

    func deletePlaylist(_ playlist: Playlist) {
        playlists.removeAll { $0.id == playlist.id }
        PlaylistCollageCache.invalidate(playlistID: playlist.id)
        let playlistID = playlist.id
        dbWriteQueue.async { [weak self] in
            DatabaseManager.shared.deletePlaylist(id: playlistID)
            Task { @MainActor [weak self] in
                self?.reloadLibrary()
            }
        }
    }

    func deleteTrack(_ track: Track) {
        downloads.cancelDownload(trackID: track.id)
        player.removeTrack(id: track.id)

        let tid = track.id
        tracks.removeAll { $0.id == tid }
        recentlyPlayed.removeAll { $0.id == tid }
        favoriteTracks.removeAll { $0.id == tid }
        favoriteTrackIDs.remove(tid)
        downloadedTracks.removeAll { $0.id == tid }
        downloadActiveTracks.removeAll { $0.id == tid }
        downloadQueuedTracks.removeAll { $0.id == tid }
        downloadFailedTracks.removeAll { $0.id == tid }
        cachedTopMonthIDs.removeAll { $0 == tid }
        cachedPlayedTrackIDs.remove(tid)
        feedbackMap.removeValue(forKey: tid)
        offlineSourcePairs.remove("\(track.sourceID)::\(track.remoteID)")
        let affectedKeys = Set([track.effectiveArtistKey] + track.featuredArtistKeys).filter { !$0.isEmpty }
        for key in affectedKeys {
            let stillUsed = tracks.contains { $0.effectiveArtistKey == key || $0.featuredArtistKeys.contains(key) }
            if !stillUsed {
                artistNameByKey.removeValue(forKey: key)
            }
        }
        artistChoicesCache = artistChoicesCache.filter { !$0.key.hasPrefix("\(tid)|") }
        PlaylistCollageCache.invalidateAll()
        scheduleDerivedBucketsRefresh()

        dbWriteQueue.async { [weak self] in
            DatabaseManager.shared.deleteTrack(id: tid)
            Task { @MainActor [weak self] in
                self?.reloadLibrary()
            }
        }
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
