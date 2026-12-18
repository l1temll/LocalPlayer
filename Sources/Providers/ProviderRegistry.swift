import Foundation
import os

struct RemoteExtractorConfig: Codable, Sendable {
    var soundCloudClientID: String?
    var youtubeIOSClientVersion: String?
    var youtubeAndroidVRVersion: String?
    var youtubeTVClientVersion: String?
    var youtubeWebRemixVersion: String?
    var youtubeIOSUserAgent: String?
    var youtubeVisitorData: String?
    var youtubePoToken: String?
    var youtubeCookie: String?
    var youtubeRegion: String?
    var spotifyClientID: String?
    var spotifyClientSecret: String?
    var spotifySpDc: String?
}

final class ProviderRegistry: Sendable {
    static let shared = ProviderRegistry()

    let soundCloud = SoundCloudProvider()
    let youtubeMusic = YouTubeMusicProvider()

    var allProviders: [any RemoteMediaProvider] {
        [soundCloud, youtubeMusic]
    }

    private let configLock = OSAllocatedUnfairLock(initialState: RemoteExtractorConfig())
    private let qualityLock = OSAllocatedUnfairLock(initialState: AudioQualitySettings())
    private static let defaultsKey = "lp_remote_extractor_config"
    private static let qualityDefaultsKey = "lp_audio_quality_settings_v1"
    private static let cookieKeychainAccount = "youtube_cookie"
    private static let poTokenKeychainAccount = "youtube_po_token"
    private static let spotifyClientIDAccount = "spotify_client_id"
    private static let spotifyClientSecretAccount = "spotify_client_secret"
    private static let spotifySpDcAccount = "spotify_sp_dc"

    private static let scCleanRegexes: [NSRegularExpression] = [
        #"\((?:official|audio|video|music\s*video|lyric\s*video|explicit|remaster[^)]*|feat\.?[^)]*|ft\.?[^)]*)\)"#,
        #"\[(?:official|audio|video|explicit|lyrics|feat\.?[^\]]*|ft\.?[^\]]*)\]"#,
        #"\s*-\s*Topic$"#,
        #"\s*VEVO$"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let ytCleanRegexes: [NSRegularExpression] = [
        #"\((?:official|audio|video|music\s*video|lyric\s*video|explicit|remaster[^)]*|feat\.?[^)]*|ft\.?[^)]*|prod\.?[^)]*)\)"#,
        #"\[(?:official|audio|video|explicit|lyrics|feat\.?[^\]]*|ft\.?[^\]]*|prod\.?[^\]]*)\]"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let whitespaceCollapseRegex = try? NSRegularExpression(pattern: #"\s+"#, options: [])

    var remoteConfig: RemoteExtractorConfig {
        configLock.withLock { $0 }
    }

    var audioQualitySettings: AudioQualitySettings {
        qualityLock.withLock { $0 }
    }

    private init() {
        loadCachedRemoteConfig()
        loadCachedAudioQualitySettings()
    }

    func updateAudioQualitySettings(_ settings: AudioQualitySettings) {
        qualityLock.withLock { $0 = settings }
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.qualityDefaultsKey)
        }
    }

    private func loadCachedAudioQualitySettings() {
        if let data = UserDefaults.standard.data(forKey: Self.qualityDefaultsKey),
           let decoded = try? JSONDecoder().decode(AudioQualitySettings.self, from: data) {
            qualityLock.withLock { $0 = decoded }
        }
    }

    func provider(for id: String) -> (any RemoteMediaProvider)? {
        allProviders.first { $0.id == id }
    }

    func provider(for url: URL) -> (any RemoteMediaProvider)? {
        allProviders.first { $0.canHandle(url: url) }
    }

    func updateLocalYouTubeOverrides(region: String?, cookie: String?, poToken: String?) {
        let updated = configLock.withLock { state -> RemoteExtractorConfig in
            if let r = region {
                let trimmed = r.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                state.youtubeRegion = trimmed.isEmpty ? nil : trimmed
            }
            if let c = cookie {
                let trimmed = c.trimmingCharacters(in: .whitespacesAndNewlines)
                state.youtubeCookie = trimmed.isEmpty ? nil : trimmed
            }
            if let p = poToken {
                let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                state.youtubePoToken = trimmed.isEmpty ? nil : trimmed
            }
            return state
        }
        persistConfig(updated)
    }

    func updateLocalSpotifyOverrides(clientID: String?, clientSecret: String?, spDc: String?) {
        let updated = configLock.withLock { state -> RemoteExtractorConfig in
            if let cid = clientID {
                let t = cid.trimmingCharacters(in: .whitespacesAndNewlines)
                state.spotifyClientID = t.isEmpty ? nil : t
            }
            if let sec = clientSecret {
                let t = sec.trimmingCharacters(in: .whitespacesAndNewlines)
                state.spotifyClientSecret = t.isEmpty ? nil : t
            }
            if let sp = spDc {
                let t = sp.trimmingCharacters(in: .whitespacesAndNewlines)
                state.spotifySpDc = t.isEmpty ? nil : t
            }
            return state
        }
        persistConfig(updated)
    }

    private func persistConfig(_ config: RemoteExtractorConfig) {
        if let cookie = config.youtubeCookie, !cookie.isEmpty {
            KeychainHelper.save(cookie, account: Self.cookieKeychainAccount)
        } else {
            KeychainHelper.delete(account: Self.cookieKeychainAccount)
        }
        if let poToken = config.youtubePoToken, !poToken.isEmpty {
            KeychainHelper.save(poToken, account: Self.poTokenKeychainAccount)
        } else {
            KeychainHelper.delete(account: Self.poTokenKeychainAccount)
        }
        if let cid = config.spotifyClientID, !cid.isEmpty {
            KeychainHelper.save(cid, account: Self.spotifyClientIDAccount)
        } else {
            KeychainHelper.delete(account: Self.spotifyClientIDAccount)
        }
        if let sec = config.spotifyClientSecret, !sec.isEmpty {
            KeychainHelper.save(sec, account: Self.spotifyClientSecretAccount)
        } else {
            KeychainHelper.delete(account: Self.spotifyClientSecretAccount)
        }
        if let sp = config.spotifySpDc, !sp.isEmpty {
            KeychainHelper.save(sp, account: Self.spotifySpDcAccount)
        } else {
            KeychainHelper.delete(account: Self.spotifySpDcAccount)
        }

        var publicCopy = config
        publicCopy.youtubeCookie = nil
        publicCopy.youtubePoToken = nil
        publicCopy.spotifyClientID = nil
        publicCopy.spotifyClientSecret = nil
        publicCopy.spotifySpDc = nil
        if let data = try? JSONEncoder().encode(publicCopy) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    private func loadCachedRemoteConfig() {
        var loaded = RemoteExtractorConfig()
        var needsMigrationScrub = false

        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(RemoteExtractorConfig.self, from: data) {
            loaded = decoded
            if let legacyCookie = decoded.youtubeCookie, !legacyCookie.isEmpty {
                if KeychainHelper.load(account: Self.cookieKeychainAccount) == nil {
                    KeychainHelper.save(legacyCookie, account: Self.cookieKeychainAccount)
                }
                needsMigrationScrub = true
            }
            if let legacyPo = decoded.youtubePoToken, !legacyPo.isEmpty {
                if KeychainHelper.load(account: Self.poTokenKeychainAccount) == nil {
                    KeychainHelper.save(legacyPo, account: Self.poTokenKeychainAccount)
                }
                needsMigrationScrub = true
            }
        }

        loaded.youtubeCookie = KeychainHelper.load(account: Self.cookieKeychainAccount)
        loaded.youtubePoToken = KeychainHelper.load(account: Self.poTokenKeychainAccount)
        loaded.spotifyClientID = KeychainHelper.load(account: Self.spotifyClientIDAccount)
        loaded.spotifyClientSecret = KeychainHelper.load(account: Self.spotifyClientSecretAccount)
        loaded.spotifySpDc = KeychainHelper.load(account: Self.spotifySpDcAccount)

        configLock.withLock { state in
            state = loaded
        }

        if needsMigrationScrub {
            persistConfig(loaded)
        }
    }

    func refreshRemoteConfig(from urlString: String) async throws -> RemoteExtractorConfig {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ProviderError.invalidURL
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ProviderError.httpStatus(http.statusCode, "Не удалось загрузить конфиг")
        }
        let decoded = try JSONDecoder().decode(RemoteExtractorConfig.self, from: data)

        let merged = configLock.withLock { state -> RemoteExtractorConfig in
            var next = decoded
            if next.youtubeRegion == nil { next.youtubeRegion = state.youtubeRegion }
            if next.youtubeCookie == nil { next.youtubeCookie = state.youtubeCookie }
            if next.youtubePoToken == nil { next.youtubePoToken = state.youtubePoToken }
            if next.spotifyClientID == nil { next.spotifyClientID = state.spotifyClientID }
            if next.spotifyClientSecret == nil { next.spotifyClientSecret = state.spotifyClientSecret }
            if next.spotifySpDc == nil { next.spotifySpDc = state.spotifySpDc }
            state = next
            return next
        }

        persistConfig(merged)

        if let scID = merged.soundCloudClientID, !scID.isEmpty {
            await soundCloud.overrideClientID(scID)
        }
        await youtubeMusic.resetSessionCaches()
        return merged
    }

    /// Automatic fallback when a YouTube track is blocked by BotGuard HTTP 403.
    func resolveSoundCloudFallbackAsset(for track: Track, preferredQuality: AudioQualityTier) async -> PlaybackAsset? {
        func clean(_ raw: String) -> String {
            var s = raw
            for rx in Self.scCleanRegexes {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            }
            if let ws = Self.whitespaceCollapseRegex {
                s = ws.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
            }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func norm(_ raw: String) -> String {
            raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func tokens(_ raw: String) -> Set<String> {
            Set(norm(raw).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 })
        }

        var cleanTitle = clean(track.title)
        var cleanArtist = clean(track.artist)
        if cleanArtist.lowercased() == "youtube" || cleanArtist.isEmpty {
            for sep in [" — ", " – ", " - "] {
                if let r = cleanTitle.range(of: sep) {
                    cleanArtist = String(cleanTitle[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    cleanTitle = String(cleanTitle[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }

        let queries = [
            "\(cleanArtist) \(cleanTitle)".trimmingCharacters(in: .whitespacesAndNewlines),
            cleanTitle
        ].filter { !$0.isEmpty }

        var candidates: [RemoteTrack] = []
        for q in queries {
            if let page = try? await soundCloud.searchPage(query: q, cursor: nil), !page.tracks.isEmpty {
                candidates.append(contentsOf: page.tracks.prefix(15))
                if candidates.count >= 12 { break }
            }
        }
        guard !candidates.isEmpty else { return nil }

        let targetTitleToks = tokens(cleanTitle)
        let targetArtistToks = tokens(cleanArtist)
        let rawTitleLower = track.title.lowercased()
        let noiseWords = ["slowed", "reverb", "nightcore", "speed up", "sped up", "8d", "karaoke", "cover", "remix", "bass boosted"]

        var bestCandidate: RemoteTrack?
        var bestScore = -10.0

        for cand in candidates {
            let candTitleToks = tokens(clean(cand.title))
            let candArtistToks = tokens(clean(cand.artist))
            guard !targetTitleToks.isEmpty, !candTitleToks.isEmpty else { continue }

            let titleHits = targetTitleToks.intersection(candTitleToks).count
            let titleRecall = Double(titleHits) / Double(targetTitleToks.count)
            var score = titleRecall * 0.55

            if !targetArtistToks.isEmpty {
                let allCandToks = candArtistToks.union(candTitleToks)
                let artistHits = targetArtistToks.intersection(allCandToks).count
                score += 0.25 * (Double(artistHits) / Double(targetArtistToks.count))
            }

            if track.duration > 15 && cand.duration > 15 {
                let diff = abs(cand.duration - track.duration)
                if diff <= 5 { score += 0.25 }
                else if diff <= 12 { score += 0.10 }
                else if diff > 35 { score -= 0.45 }
            }

            let candLower = cand.title.lowercased()
            for nw in noiseWords where candLower.contains(nw) && !rawTitleLower.contains(nw) {
                score -= 0.50
                break
            }

            if score > bestScore {
                bestScore = score
                bestCandidate = cand
            }
        }

        guard bestScore >= 0.38, let match = bestCandidate else { return nil }
        return try? await soundCloud.resolvePlaybackAsset(
            trackID: match.remoteID,
            remoteURL: match.remoteURL,
            preferredQuality: preferredQuality
        )
    }

    /// Resolves an alternative playable stream when a SoundCloud track uses DRM (`encrypted-hls`), Opus-only, or fails in AVPlayer:
    /// 1) tries another unencrypted SoundCloud upload of the same song, 2) falls back to YouTube Music M4A.
    func resolveAlternativePlaybackAsset(for track: Track, preferredQuality: AudioQualityTier) async -> (asset: PlaybackAsset, sourceLabel: String)? {
        // 1. Try another unencrypted SoundCloud upload of the same song
        let scAlternatives = await SoundCloudTrackMatcher.shared.findBestPlayableAlternatives(
            title: track.title,
            artist: track.artist,
            durationSec: track.duration,
            excludingRemoteID: track.remoteID
        )
        for cand in scAlternatives.prefix(3) {
            if let asset = try? await soundCloud.resolvePlaybackAsset(
                trackID: cand.remoteID,
                remoteURL: cand.remoteURL,
                preferredQuality: preferredQuality
            ) {
                return (asset, "SC")
            }
        }

        // 2. Fallback to YouTube Music (which probes M4A stream URL before returning)
        if let ytAsset = await resolveYouTubeFallbackAsset(for: track, preferredQuality: preferredQuality) {
            return (ytAsset, "YT")
        }
        return nil
    }

    private func resolveYouTubeFallbackAsset(for track: Track, preferredQuality: AudioQualityTier) async -> PlaybackAsset? {
        func clean(_ raw: String) -> String {
            var s = raw
            for rx in Self.ytCleanRegexes {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            }
            if let ws = Self.whitespaceCollapseRegex {
                s = ws.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
            }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func norm(_ raw: String) -> String {
            raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func tokens(_ raw: String) -> Set<String> {
            Set(norm(raw).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 })
        }

        var cleanTitle = clean(track.title)
        var cleanArtist = clean(track.artist)
        for sep in [" — ", " – ", " - "] {
            if let r = cleanTitle.range(of: sep) {
                let left = String(cleanTitle[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(cleanTitle[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    if cleanArtist.isEmpty || cleanArtist.lowercased().contains("soundcloud") {
                        cleanArtist = left
                    }
                    cleanTitle = right
                    break
                }
            }
        }
        guard !cleanTitle.isEmpty else { return nil }

        let query = cleanArtist.isEmpty ? cleanTitle : "\(cleanArtist) \(cleanTitle)"
        guard let page = try? await youtubeMusic.searchPage(query: query, cursor: nil), !page.tracks.isEmpty else {
            return nil
        }

        let targetTitleToks = tokens(cleanTitle)
        let targetArtistToks = tokens(cleanArtist)
        let rawTitleLower = norm(track.title)
        let junkWords = ["slowed", "reverb", "nightcore", "speed up", "sped up", "8d", "karaoke", "cover", "кавер", "remix", "bass boosted", "type beat"]

        var bestCandidate: RemoteTrack?
        var bestScore = 0.45

        for cand in page.tracks.prefix(12) {
            let candLower = norm(cand.title)
            var isJunk = false
            for jw in junkWords where candLower.contains(jw) && !rawTitleLower.contains(jw) {
                isJunk = true
                break
            }
            if isJunk { continue }

            if track.duration > 15 && cand.duration > 15 && abs(cand.duration - track.duration) > 35 {
                continue
            }

            let candTitleToks = tokens(clean(cand.title))
            let candArtistToks = tokens(clean(cand.artist))
            guard !targetTitleToks.isEmpty, !candTitleToks.isEmpty else { continue }

            let titleRecall = Double(targetTitleToks.intersection(candTitleToks).count) / Double(targetTitleToks.count)
            guard titleRecall >= 0.50 else { continue }
            var score = titleRecall * 0.52

            if !targetArtistToks.isEmpty {
                let pool = candArtistToks.union(candTitleToks)
                let artistHit = Double(targetArtistToks.intersection(pool).count) / Double(targetArtistToks.count)
                score += artistHit * 0.28
            }

            if track.duration > 15 && cand.duration > 15 {
                let diff = abs(cand.duration - track.duration)
                if diff <= 5 { score += 0.25 }
                else if diff <= 15 { score += 0.10 }
            }

            if score > bestScore {
                bestScore = score
                bestCandidate = cand
            }
        }

        guard let match = bestCandidate else { return nil }
        return try? await youtubeMusic.resolvePlaybackAsset(
            trackID: match.remoteID,
            remoteURL: match.remoteURL,
            preferredQuality: preferredQuality
        )
    }
}
