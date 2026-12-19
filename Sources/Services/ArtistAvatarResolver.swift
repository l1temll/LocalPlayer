import Foundation
import UIKit
import CryptoKit

actor ArtistAvatarCoordinator {
    static let shared = ArtistAvatarCoordinator()

    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var activeNetworkCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let maxConcurrentRequests = 3

    func acquireSlot() async {
        if activeNetworkCount < maxConcurrentRequests {
            activeNetworkCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeNetworkCount = max(0, activeNetworkCount - 1)
        }
    }

    func runDeduplicated(key: String, operation: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task.detached(priority: .utility) {
            await operation()
        }
        inFlight[key] = task
        let result = await task.value
        inFlight.removeValue(forKey: key)
        return result
    }
}

final class ArtistAvatarResolver: Sendable {
    static let shared = ArtistAvatarResolver()

    private let negativeCacheTTL: TimeInterval = 7 * 24 * 3600

    private init() {}

    static func diskFilename(for artistKey: String) -> String {
        let digest = SHA256.hash(data: Data(artistKey.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "artist_\(hex)"
    }

    static func diskRelativePath(for artistKey: String) -> String {
        "\(diskFilename(for: artistKey)).jpg"
    }

    func cachedImage(for artistKey: String) -> UIImage? {
        guard !artistKey.isEmpty else { return nil }
        return StorageManager.shared.cachedArtwork(relativePath: Self.diskRelativePath(for: artistKey))
    }

    func prefetchTopArtists(_ artists: [ArtistGroup]) {
        let top = Array(artists.prefix(15))
        guard !top.isEmpty else { return }
        Task.detached(priority: .utility) { [self] in
            await withTaskGroup(of: Void.self) { group in
                for artist in top {
                    group.addTask {
                        _ = await self.resolveAvatar(for: artist)
                    }
                }
            }
        }
    }

    func registerOfficialProfiles(from remoteTracks: [RemoteTrack]) {
        guard !remoteTracks.isEmpty else { return }
        Task.detached(priority: .utility) {
            let now = Date().timeIntervalSince1970
            var seenKeys = Set<String>()
            for rt in remoteTracks where rt.sourceID == "soundcloud" {
                guard let avatarURL = rt.uploaderAvatarURL else { continue }
                let resolved = ArtistResolver.resolve(remoteTrack: rt)
                let uploaderKey = ArtistResolver.artistKey(for: rt.artist)
                guard !resolved.artistKey.isEmpty,
                      uploaderKey == resolved.artistKey,
                      !ArtistResolver.isReuploaderName(rt.artist, isVerified: rt.uploaderVerified),
                      seenKeys.insert(resolved.artistKey).inserted else {
                    continue
                }
                if let existing = DatabaseManager.shared.fetchArtistProfile(artistKey: resolved.artistKey),
                   let existingURL = existing.avatarURL, !existingURL.isEmpty {
                    continue
                }
                DatabaseManager.shared.upsertArtistProfile(
                    ArtistProfile(
                        artistKey: resolved.artistKey,
                        displayName: resolved.canonicalArtist,
                        avatarURL: avatarURL.absoluteString,
                        scUserID: rt.uploaderUserID,
                        isVerified: rt.uploaderVerified,
                        updatedAt: now
                    )
                )
            }
        }
    }

    func resolveAvatar(for group: ArtistGroup) async -> UIImage? {
        let key = group.artistKey
        guard !key.isEmpty else { return nil }

        if let mem = cachedImage(for: key) {
            return mem
        }

        return await ArtistAvatarCoordinator.shared.runDeduplicated(key: key) { [self] in
            let relPath = Self.diskRelativePath(for: key)
            if let disk = StorageManager.shared.loadArtwork(relativePath: relPath) {
                return disk
            }

            let storedProfile = DatabaseManager.shared.fetchArtistProfile(artistKey: key)
            let isOnline = await MainActor.run {
                NetworkQualityMonitor.shared.mode == .online && NetworkMonitor.shared.isConnected
            }
            var storedAvatarPermanentlyMissing = false

            // If we already have a persisted SoundCloud avatar URL, fetch & cache it
            if let urlStr = storedProfile?.avatarURL,
               let url = URL(string: highResSoundCloudAvatar(urlStr)),
               isOnline {
                let outcome = await downloadAndCacheAvatar(url: url, artistKey: key)
                if let img = outcome.image {
                    return img
                }
                if outcome.isPermanentNotFound {
                    storedAvatarPermanentlyMissing = true
                }
            }

            // Step 1: Check if any track's uploader matches canonical_artist and already carries an avatar URL
            if isOnline,
               let directAvatarURL = findDirectUploaderAvatarURL(in: group) {
                let upgraded = highResSoundCloudAvatar(directAvatarURL.absoluteString)
                DatabaseManager.shared.upsertArtistProfile(
                    ArtistProfile(
                        artistKey: key,
                        displayName: group.name,
                        avatarURL: upgraded,
                        scUserID: storedProfile?.scUserID,
                        isVerified: storedProfile?.isVerified ?? false,
                        updatedAt: Date().timeIntervalSince1970
                    )
                )
                if let u = URL(string: upgraded),
                   let img = await downloadAndCacheAvatar(url: u, artistKey: key).image {
                    return img
                }
            }

            // Step 2: Query SoundCloud /search/users if not recently checked (or stored avatar permanently 404'd)
            let shouldSearchNetwork: Bool = {
                guard isOnline else { return false }
                if storedAvatarPermanentlyMissing { return true }
                guard let profile = storedProfile else { return true }
                if let urlStr = profile.avatarURL, !urlStr.isEmpty { return false }
                let age = Date().timeIntervalSince1970 - profile.updatedAt
                return profile.updatedAt <= 0 || age >= negativeCacheTTL
            }()

            if shouldSearchNetwork {
                switch await searchOfficialSoundCloudProfile(displayName: group.name, targetKey: key) {
                case .found(let matchedUser):
                    if let avatarURL = matchedUser.avatarURL {
                        let upgraded = highResSoundCloudAvatar(avatarURL.absoluteString)
                        DatabaseManager.shared.upsertArtistProfile(
                            ArtistProfile(
                                artistKey: key,
                                displayName: matchedUser.username,
                                avatarURL: upgraded,
                                scUserID: matchedUser.id,
                                isVerified: matchedUser.verified,
                                updatedAt: Date().timeIntervalSince1970
                            )
                        )
                        if let u = URL(string: upgraded),
                           let img = await downloadAndCacheAvatar(url: u, artistKey: key).image {
                            return img
                        }
                    }
                case .notFound:
                    DatabaseManager.shared.upsertArtistProfile(
                        ArtistProfile(
                            artistKey: key,
                            displayName: group.name,
                            avatarURL: nil,
                            scUserID: nil,
                            isVerified: false,
                            updatedAt: Date().timeIntervalSince1970
                        )
                    )
                case .transientError:
                    // Do not write 7-day negative cache on transient errors (timeout, 429, DNS, offline)
                    break
                }
            }

            // Step 3: Fallback to the best track artwork for this artist in the user's library
            return await loadBestTrackArtworkFallback(for: group)
        }
    }

    // MARK: - Helpers

    private enum ProfileSearchResult: Sendable {
        case found(SoundCloudUserProfile)
        case notFound
        case transientError
    }

    private func findDirectUploaderAvatarURL(in group: ArtistGroup) -> URL? {
        for track in group.tracks where track.sourceID == "soundcloud" {
            let uploaderKey = ArtistResolver.artistKey(for: track.artist)
            guard uploaderKey == group.artistKey,
                  !ArtistResolver.isReuploaderName(track.artist),
                  let artStr = track.artworkRemoteURL,
                  artStr.contains("avatars-"),
                  !artStr.contains("default_avatar"),
                  let url = URL(string: artStr) else {
                continue
            }
            return url
        }
        return nil
    }

    private func searchOfficialSoundCloudProfile(displayName: String, targetKey: String) async -> ProfileSearchResult {
        await ArtistAvatarCoordinator.shared.acquireSlot()
        let users: [SoundCloudUserProfile]
        do {
            users = try await ProviderRegistry.shared.soundCloud.searchUsers(query: displayName, limit: 8)
            await ArtistAvatarCoordinator.shared.releaseSlot()
        } catch {
            await ArtistAvatarCoordinator.shared.releaseSlot()
            return .transientError
        }

        let targetPhonetic = translitPhonetic(targetKey)
        var best: (user: SoundCloudUserProfile, rank: Double)?

        for user in users {
            guard !ArtistResolver.isReuploaderName(user.username, isVerified: user.verified),
                  !ArtistResolver.isReuploaderName(user.permalink, isVerified: user.verified) else {
                continue
            }
            guard user.avatarURL != nil else { continue }
            guard user.trackCount > 0 || user.followersCount >= 50 || user.verified else { continue }

            let uKey = ArtistResolver.artistKey(for: user.username)
            let pKey = ArtistResolver.artistKey(for: user.permalink)

            var rank = 0.0
            if uKey == targetKey {
                rank += 1000.0
            } else if pKey == targetKey {
                rank += 800.0
            } else if !targetPhonetic.isEmpty && (translitPhonetic(uKey) == targetPhonetic || translitPhonetic(pKey) == targetPhonetic) {
                rank += 600.0
            } else {
                continue
            }

            if user.verified { rank += 500.0 }
            rank += log10(Double(max(1, user.followersCount))) * 40.0

            if best == nil || rank > best!.rank {
                best = (user, rank)
            }
        }
        if let user = best?.user {
            return .found(user)
        }
        return .notFound
    }

    private func downloadAndCacheAvatar(url: URL, artistKey: String) async -> (image: UIImage?, isPermanentNotFound: Bool) {
        await ArtistAvatarCoordinator.shared.acquireSlot()
        let dataResult: Data?
        var permanentNotFound = false
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            let (data, resp) = try await URLSession.shared.data(for: req)
            await ArtistAvatarCoordinator.shared.releaseSlot()
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                if http.statusCode == 404 || http.statusCode == 410 {
                    permanentNotFound = true
                }
                dataResult = nil
            } else {
                dataResult = data
            }
        } catch {
            await ArtistAvatarCoordinator.shared.releaseSlot()
            return (nil, false)
        }

        guard let data = dataResult, !data.isEmpty else { return (nil, permanentNotFound) }
        let filenameID = Self.diskFilename(for: artistKey)
        if let rel = StorageManager.shared.saveDownsampledArtwork(data: data, trackID: filenameID, maxPixelSize: 400) {
            return (StorageManager.shared.loadArtwork(relativePath: rel), false)
        }
        return (nil, false)
    }

    private func loadBestTrackArtworkFallback(for group: ArtistGroup) async -> UIImage? {
        // Prefer local cached track artwork first, then higher quality remote artwork
        let sortedTracks = group.tracks.sorted { lhs, rhs in
            let lHasLocal = lhs.relativeArtworkPath != nil
            let rHasLocal = rhs.relativeArtworkPath != nil
            if lHasLocal != rHasLocal { return lHasLocal }
            let lIsOfficial = ArtistResolver.artistKey(for: lhs.artist) == group.artistKey
            let rIsOfficial = ArtistResolver.artistKey(for: rhs.artist) == group.artistKey
            if lIsOfficial != rIsOfficial { return lIsOfficial }
            return lhs.dateAdded > rhs.dateAdded
        }

        let isOnline = await MainActor.run {
            NetworkQualityMonitor.shared.mode == .online && NetworkMonitor.shared.isConnected
        }
        for track in sortedTracks.prefix(3) {
            if let rel = track.relativeArtworkPath,
               let img = StorageManager.shared.loadArtwork(relativePath: rel) {
                return img
            }
            if isOnline,
               let remoteStr = track.artworkRemoteURL,
               let url = URL(string: highResSoundCloudAvatar(remoteStr)) {
                if let relPath = await ArtworkDownloadCoordinator.shared.fetchAndCache(trackID: track.id, url: url),
                   let img = StorageManager.shared.loadArtwork(relativePath: relPath) {
                    return img
                }
            }
        }
        return nil
    }

    private func highResSoundCloudAvatar(_ raw: String) -> String {
        var result = raw
        for token in ["-large", "-t50x50", "-small", "-badge", "-mini"] {
            result = result
                .replacingOccurrences(of: "\(token).", with: "-t500x500.")
                .replacingOccurrences(of: "\(token)?", with: "-t500x500?")
        }
        return result
    }

    private func translitPhonetic(_ text: String) -> String {
        let map: [Character: String] = [
            "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e",
            "ж": "zh", "з": "z", "и": "i", "й": "i", "к": "k", "л": "l", "м": "m",
            "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
            "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sh", "ъ": "",
            "ы": "y", "ь": "", "э": "e", "ю": "iu", "я": "ia"
        ]
        var latin = ""
        for ch in text.lowercased() {
            latin.append(map[ch] ?? String(ch))
        }
        return latin
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "kh", with: "h")
            .replacingOccurrences(of: "y", with: "i")
            .replacingOccurrences(of: " ", with: "")
    }
}
