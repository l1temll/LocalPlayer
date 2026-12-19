import Foundation

enum AudioQualityTier: String, CaseIterable, Identifiable, Codable, Sendable {
    case maximum = "Максимум"
    case high = "Высокое"
    case standard = "Экономия"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .maximum: return "Лучший доступный битрейт (HQ / 160–256k+)"
        case .high: return "Сбалансированное (128–192 kbps)"
        case .standard: return "Экономия трафика и памяти (до 96–128 kbps)"
        }
    }

    var targetHLSBitrateBps: Int {
        switch self {
        case .maximum: return 320_000
        case .high: return 192_000
        case .standard: return 96_000
        }
    }

    var preferredPeakBitRate: Double {
        switch self {
        case .maximum: return 0 // 0 = unlimited highest variant
        case .high: return 192_000
        case .standard: return 96_000
        }
    }
}

enum StreamingQualityMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case maximum = "Максимум"
    case high = "Высокое"
    case standard = "Экономия"
    case autoNetwork = "Авто (Wi-Fi Макс / 4G Эконом)"

    var id: String { rawValue }
}

struct AudioQualitySettings: Codable, Equatable, Sendable {
    var downloadQuality: AudioQualityTier = .maximum
    var dependStreamQualityOnSettings: Bool = false
    var streamingMode: StreamingQualityMode = .autoNetwork

    func effectiveStreamingTier(isWiFi: Bool) -> AudioQualityTier {
        guard dependStreamQualityOnSettings else { return .maximum }
        switch streamingMode {
        case .maximum: return .maximum
        case .high: return .high
        case .standard: return .standard
        case .autoNetwork: return isWiFi ? .maximum : .standard
        }
    }
}

enum DownloadState: String, Codable, Sendable {
    case notDownloaded
    case queued
    case downloading
    case downloaded
    case failed
}

enum TrackFeedbackStatus: Int, Codable, Sendable {
    case disliked = -1
    case neutral = 0
    case liked = 1
}

enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one
}

enum ShuffleMode: String, Codable, CaseIterable, Sendable {
    case off
    case standard
    case smart
}

enum SmartPlaylistKind: String, CaseIterable, Identifiable, Sendable {
    case topMonth = "Топ-25 за месяц"
    case neverPlayed = "Ни разу не слушал"
    case recentlyAdded = "Добавлено недавно"
    case liked = "Любимое"
    case soundCloud = "Из SoundCloud"
    case youtubeMusic = "Из YouTube Music"
    case localFiles = "Локальные файлы"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .topMonth: return "Самые прослушиваемые за 30 дней"
        case .neverPlayed: return "Ещё не звучали в плеере"
        case .recentlyAdded: return "Последние 40 добавленных"
        case .liked: return "Добавленные звёздочкой ★"
        case .soundCloud: return "Треки из SoundCloud"
        case .youtubeMusic: return "Треки из YouTube Music"
        case .localFiles: return "Импортированные аудиофайлы"
        }
    }

    var systemImage: String {
        switch self {
        case .topMonth: return "flame.fill"
        case .neverPlayed: return "sparkles"
        case .recentlyAdded: return "clock.fill"
        case .liked: return "star.fill"
        case .soundCloud: return "cloud.fill"
        case .youtubeMusic: return "play.rectangle.fill"
        case .localFiles: return "folder.fill"
        }
    }
}

enum WaveMode: String, CaseIterable, Identifiable, Sendable {
    case myWave = "Моя волна"
    case forgotten = "Забытое"
    case discovery = "Новое для меня"
    case similar = "Похожее"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .myWave: return "Бесконечный микс на основе вкуса"
        case .forgotten: return "Любимое, что давно не звучало"
        case .discovery: return "Мало прослушанное из медиатеки"
        case .similar: return "Похожее на текущий трек"
        }
    }

    var systemImage: String {
        switch self {
        case .myWave: return "waveform.path.ecg"
        case .forgotten: return "clock.arrow.circlepath"
        case .discovery: return "sparkles"
        case .similar: return "dot.radiowaves.left.and.right"
        }
    }
}

struct Track: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var genre: String
    var tags: String
    var sourceID: String               // "local", "soundcloud", "youtube"
    var remoteID: String
    var remoteURL: String?
    var artworkRemoteURL: String?
    var relativeArtworkPath: String?
    var relativeAudioPath: String?     // relative to Application Support/LocalPlayer/Music
    var hlsBookmarkData: Data?         // bookmark for AVAssetDownloadTask .movpkg
    var hlsRelativePath: String? = nil // fallback relative path inside app sandbox home
    var contentHash: String?
    var format: String
    var fileSize: Int64
    var downloadState: DownloadState
    var downloadError: String?
    var dateAdded: TimeInterval
    var isDiscovery: Bool = false
    var canonicalArtist: String? = nil
    var cleanTitle: String? = nil
    var artistKey: String? = nil
    var featuredArtistKeys: [String] = []
    var versionTag: String? = nil
    var loudnessDB: Double? = nil
    var peakLinear: Double? = nil
    var isFavorite: Bool = false
    var favoritedAt: TimeInterval? = nil

    init(
        id: String,
        title: String,
        artist: String,
        album: String,
        duration: Double,
        genre: String,
        tags: String,
        sourceID: String,
        remoteID: String,
        remoteURL: String?,
        artworkRemoteURL: String?,
        relativeArtworkPath: String?,
        relativeAudioPath: String?,
        hlsBookmarkData: Data?,
        hlsRelativePath: String? = nil,
        contentHash: String?,
        format: String,
        fileSize: Int64,
        downloadState: DownloadState,
        downloadError: String?,
        dateAdded: TimeInterval,
        isDiscovery: Bool = false,
        canonicalArtist: String? = nil,
        cleanTitle: String? = nil,
        artistKey: String? = nil,
        featuredArtistKeys: [String] = [],
        versionTag: String? = nil,
        loudnessDB: Double? = nil,
        peakLinear: Double? = nil,
        isFavorite: Bool = false,
        favoritedAt: TimeInterval? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.genre = genre
        self.tags = tags
        self.sourceID = sourceID
        self.remoteID = remoteID
        self.remoteURL = remoteURL
        self.artworkRemoteURL = artworkRemoteURL
        self.relativeArtworkPath = relativeArtworkPath
        self.relativeAudioPath = relativeAudioPath
        self.hlsBookmarkData = hlsBookmarkData
        self.hlsRelativePath = hlsRelativePath
        self.contentHash = contentHash
        self.format = format
        self.fileSize = fileSize
        self.downloadState = downloadState
        self.downloadError = downloadError
        self.dateAdded = dateAdded
        self.isDiscovery = isDiscovery
        self.canonicalArtist = canonicalArtist
        self.cleanTitle = cleanTitle
        self.artistKey = artistKey
        self.featuredArtistKeys = featuredArtistKeys
        self.versionTag = versionTag
        self.loudnessDB = loudnessDB
        self.peakLinear = peakLinear
        self.isFavorite = isFavorite
        self.favoritedAt = favoritedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        genre = try c.decodeIfPresent(String.self, forKey: .genre) ?? ""
        tags = try c.decodeIfPresent(String.self, forKey: .tags) ?? ""
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID) ?? "local"
        remoteID = try c.decodeIfPresent(String.self, forKey: .remoteID) ?? ""
        remoteURL = try c.decodeIfPresent(String.self, forKey: .remoteURL)
        artworkRemoteURL = try c.decodeIfPresent(String.self, forKey: .artworkRemoteURL)
        relativeArtworkPath = try c.decodeIfPresent(String.self, forKey: .relativeArtworkPath)
        relativeAudioPath = try c.decodeIfPresent(String.self, forKey: .relativeAudioPath)
        hlsBookmarkData = try c.decodeIfPresent(Data.self, forKey: .hlsBookmarkData)
        hlsRelativePath = try c.decodeIfPresent(String.self, forKey: .hlsRelativePath)
        contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? ""
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize) ?? 0
        downloadState = try c.decodeIfPresent(DownloadState.self, forKey: .downloadState) ?? .notDownloaded
        downloadError = try c.decodeIfPresent(String.self, forKey: .downloadError)
        dateAdded = try c.decodeIfPresent(TimeInterval.self, forKey: .dateAdded) ?? Date().timeIntervalSince1970
        isDiscovery = try c.decodeIfPresent(Bool.self, forKey: .isDiscovery) ?? false
        canonicalArtist = try c.decodeIfPresent(String.self, forKey: .canonicalArtist)
        cleanTitle = try c.decodeIfPresent(String.self, forKey: .cleanTitle)
        artistKey = try c.decodeIfPresent(String.self, forKey: .artistKey)
        featuredArtistKeys = try c.decodeIfPresent([String].self, forKey: .featuredArtistKeys) ?? []
        versionTag = try c.decodeIfPresent(String.self, forKey: .versionTag)
        loudnessDB = try c.decodeIfPresent(Double.self, forKey: .loudnessDB)
        peakLinear = try c.decodeIfPresent(Double.self, forKey: .peakLinear)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        favoritedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .favoritedAt)
    }

    var isAvailableOffline: Bool {
        downloadState == .downloaded && (relativeAudioPath != nil || hlsBookmarkData != nil || hlsRelativePath != nil)
    }

    var canStream: Bool {
        sourceID != "local"
    }

    var sourceBadge: String {
        switch sourceID {
        case "soundcloud": return "SC"
        case "youtube": return "YT"
        default: return "Локально"
        }
    }

    var formattedDuration: String {
        guard duration.isFinite && duration > 0 else { return "--:--" }
        let total = Int(duration)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    var displayArtist: String {
        if let c = canonicalArtist, !c.isEmpty {
            return c
        }
        return artist
    }

    var displayTitle: String {
        if let c = cleanTitle, !c.isEmpty {
            return c
        }
        return title
    }

    var effectiveArtistKey: String {
        if let k = artistKey?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty {
            return k
        }
        return ArtistResolver.artistKey(for: displayArtist)
    }

    var dedupKey: String {
        ArtistResolver.dedupKey(artistKey: effectiveArtistKey, cleanTitle: displayTitle)
    }
}

struct QueueItem: Identifiable, Hashable, Sendable {
    let id: UUID
    var track: Track
    var isSmartRecommendation: Bool = false

    init(id: UUID = UUID(), track: Track, isSmartRecommendation: Bool = false) {
        self.id = id
        self.track = track
        self.isSmartRecommendation = isSmartRecommendation
    }
}

struct PersistedQueueState: Codable, Sendable {
    let queueIDs: [String]
    let originalQueueIDs: [String]
    let currentIndex: Int
    let currentTime: Double
    let isShuffle: Bool
    let shuffleMode: ShuffleMode?
    let repeatMode: RepeatMode

    init(
        queueIDs: [String],
        originalQueueIDs: [String],
        currentIndex: Int,
        currentTime: Double,
        isShuffle: Bool,
        shuffleMode: ShuffleMode? = nil,
        repeatMode: RepeatMode
    ) {
        self.queueIDs = queueIDs
        self.originalQueueIDs = originalQueueIDs
        self.currentIndex = currentIndex
        self.currentTime = currentTime
        self.isShuffle = isShuffle
        self.shuffleMode = shuffleMode
        self.repeatMode = repeatMode
    }

    var effectiveShuffleMode: ShuffleMode {
        if let shuffleMode { return shuffleMode }
        return isShuffle ? .standard : .off
    }
}

struct Playlist: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var title: String
    var sourceURL: String?
    var artworkPath: String?
    var createdAt: TimeInterval
    var trackCount: Int = 0
    var offlineCount: Int = 0
    var missingCount: Int = 0
}

struct PlaylistMissingTrack: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let playlistID: String
    var originalTitle: String
    var originalArtist: String
    var durationMs: Int
    var sourcePlatform: String
    var reason: String
    var position: Int
    var createdAt: TimeInterval

    var durationSec: Double {
        Double(durationMs) / 1000.0
    }

    var formattedDuration: String {
        let sec = durationSec
        guard sec.isFinite && sec > 0 else { return "--:--" }
        let total = Int(sec.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct ListeningEvent: Identifiable, Codable, Sendable {
    let id: Int64
    let trackID: String
    let startedAt: TimeInterval
    let listenedDuration: Double
    let completionRatio: Double
    let wasSkipped: Bool
}

struct RemoteTrack: Identifiable, Hashable, Sendable {
    let sourceID: String
    let remoteID: String
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let genre: String
    let tags: String
    let remoteURL: URL?
    let artworkURL: URL?
    let publisherArtist: String?
    let uploaderAvatarURL: URL?
    let uploaderUserID: String?
    let uploaderVerified: Bool

    init(
        sourceID: String,
        remoteID: String,
        title: String,
        artist: String,
        album: String,
        duration: Double,
        genre: String,
        tags: String,
        remoteURL: URL?,
        artworkURL: URL?,
        publisherArtist: String? = nil,
        uploaderAvatarURL: URL? = nil,
        uploaderUserID: String? = nil,
        uploaderVerified: Bool = false
    ) {
        self.sourceID = sourceID
        self.remoteID = remoteID
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.genre = genre
        self.tags = tags
        self.remoteURL = remoteURL
        self.artworkURL = artworkURL
        self.publisherArtist = publisherArtist
        self.uploaderAvatarURL = uploaderAvatarURL
        self.uploaderUserID = uploaderUserID
        self.uploaderVerified = uploaderVerified
    }

    var id: String { "\(sourceID):\(remoteID)" }

    func toTrack(isDiscovery: Bool = false) -> Track {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = ArtistResolver.resolve(title: trimmedTitle, uploader: trimmedArtist, publisherArtist: publisherArtist)
        let cleanCanonical = resolved.canonicalArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitleValue = resolved.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtistKey = resolved.artistKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return Track(
            id: UUID().uuidString,
            title: trimmedTitle.isEmpty ? "Без названия" : trimmedTitle,
            artist: trimmedArtist.isEmpty ? "Неизвестный исполнитель" : trimmedArtist,
            album: album.trimmingCharacters(in: .whitespacesAndNewlines),
            duration: duration,
            genre: genre.trimmingCharacters(in: .whitespacesAndNewlines),
            tags: tags,
            sourceID: sourceID,
            remoteID: remoteID,
            remoteURL: remoteURL?.absoluteString,
            artworkRemoteURL: artworkURL?.absoluteString,
            relativeArtworkPath: nil,
            relativeAudioPath: nil,
            hlsBookmarkData: nil,
            hlsRelativePath: nil,
            contentHash: nil,
            format: "",
            fileSize: 0,
            downloadState: .notDownloaded,
            downloadError: nil,
            dateAdded: Date().timeIntervalSince1970,
            isDiscovery: isDiscovery,
            canonicalArtist: cleanCanonical.isEmpty ? nil : cleanCanonical,
            cleanTitle: cleanTitleValue.isEmpty ? nil : cleanTitleValue,
            artistKey: cleanArtistKey.isEmpty ? nil : cleanArtistKey,
            featuredArtistKeys: resolved.featuredArtistKeys,
            versionTag: resolved.versionTag
        )
    }
}

struct RemoteSearchPage: Sendable {
    let tracks: [RemoteTrack]
    let nextCursor: String?
}

struct RemotePlaylist: Sendable {
    let sourceID: String
    let title: String
    let sourceURL: URL
    let artworkURL: URL?
    let tracks: [RemoteTrack]
}

enum PlaybackAssetKind: Sendable {
    case localFile(URL)
    case localHLSBookmark(Data)
    case remoteDirect(url: URL, headers: [String: String], format: String)
    case remoteHLS(url: URL, headers: [String: String], format: String)
}

struct PlaybackAsset: Sendable {
    let kind: PlaybackAssetKind
    let bitrateKbps: Int?

    init(kind: PlaybackAssetKind, bitrateKbps: Int? = nil) {
        self.kind = kind
        self.bitrateKbps = bitrateKbps
    }
}

enum LyricsSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case lrclib = "LRCLIB"
    case genius = "Genius"

    var id: String { rawValue }
}

struct LyricLine: Identifiable, Hashable, Sendable {
    let id: Int
    let timeSec: Double?
    let text: String
}

struct TrackLyrics: Sendable {
    let trackID: String
    let source: LyricsSource
    let plainText: String
    let lrcText: String?
    let lines: [LyricLine]

    var isSynced: Bool {
        lines.contains { $0.timeSec != nil }
    }
}

struct LibraryBackupPayload: Codable, Sendable {
    let exportedAt: TimeInterval
    let tracks: [Track]
    let playlists: [PlaylistBackup]
    let feedback: [String: Int]
    let feedbackBySourcePair: [String: Int]?
    let listeningEvents: [ListeningEventBackup]?
    let followedArtists: [FollowedArtistBackup]?
    let artistProfiles: [ArtistProfileBackup]?
    let missingTracks: [MissingTrackBackup]?

    init(
        exportedAt: TimeInterval,
        tracks: [Track],
        playlists: [PlaylistBackup],
        feedback: [String: Int],
        feedbackBySourcePair: [String: Int]?,
        listeningEvents: [ListeningEventBackup]? = nil,
        followedArtists: [FollowedArtistBackup]? = nil,
        artistProfiles: [ArtistProfileBackup]? = nil,
        missingTracks: [MissingTrackBackup]? = nil
    ) {
        self.exportedAt = exportedAt
        self.tracks = tracks
        self.playlists = playlists
        self.feedback = feedback
        self.feedbackBySourcePair = feedbackBySourcePair
        self.listeningEvents = listeningEvents
        self.followedArtists = followedArtists
        self.artistProfiles = artistProfiles
        self.missingTracks = missingTracks
    }

    struct PlaylistBackup: Codable, Sendable {
        let title: String
        let sourceURL: String?
        let trackSourcePairs: [String]
        let createdAt: TimeInterval?
        let artworkPath: String?

        init(
            title: String,
            sourceURL: String?,
            trackSourcePairs: [String],
            createdAt: TimeInterval? = nil,
            artworkPath: String? = nil
        ) {
            self.title = title
            self.sourceURL = sourceURL
            self.trackSourcePairs = trackSourcePairs
            self.createdAt = createdAt
            self.artworkPath = artworkPath
        }
    }

    struct ListeningEventBackup: Codable, Sendable {
        let trackSourcePair: String
        let startedAt: TimeInterval
        let listenedDuration: Double
        let completionRatio: Double
        let wasSkipped: Bool
    }

    struct FollowedArtistBackup: Codable, Sendable {
        let artistKey: String
        let displayName: String
        let followedAt: TimeInterval
    }

    struct ArtistProfileBackup: Codable, Sendable {
        let artistKey: String
        let displayName: String
        let avatarURL: String?
        let scUserID: String?
        let isVerified: Bool
        let updatedAt: TimeInterval
    }

    struct MissingTrackBackup: Codable, Sendable {
        let playlistTitle: String
        let playlistSourceURL: String?
        let originalTitle: String
        let originalArtist: String
        let durationMs: Int
        let sourcePlatform: String
        let reason: String
        let position: Int
        let createdAt: TimeInterval
    }
}
