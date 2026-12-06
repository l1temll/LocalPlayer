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

        var publicCopy = config
        publicCopy.youtubeCookie = nil
        publicCopy.youtubePoToken = nil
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
}
