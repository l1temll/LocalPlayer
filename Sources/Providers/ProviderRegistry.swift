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

    var allProviders: [any RemoteMediaProvider] {
        [soundCloud]
    }

    static func isYouTubeURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let url = URL(string: lower), let host = url.host else {
            return lower.contains("youtube.com/") || lower.contains("youtu.be/") || lower.contains("music.youtube.com/")
        }
        return host.contains("youtube.com") || host == "youtu.be" || host.hasSuffix(".youtu.be")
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
        return merged
    }

    /// Automatic fallback for legacy YouTube tracks when streaming/migrating via SoundCloud.
    func resolveSoundCloudFallbackAsset(for track: Track, preferredQuality: AudioQualityTier) async -> PlaybackAsset? {
        guard let match = await SoundCloudTrackMatcher.shared.findBestMatch(
            title: track.title,
            artist: track.artist,
            durationSec: track.duration
        ) else {
            return nil
        }
        return try? await soundCloud.resolvePlaybackAsset(
            trackID: match.remoteID,
            remoteURL: match.remoteURL,
            preferredQuality: preferredQuality
        )
    }
}
