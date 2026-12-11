import Foundation

struct SoundCloudArtistProfile: Sendable {
    let userID: Int
    let username: String
    let avatarURL: URL?
    let bannerURL: URL?
    let followersCount: Int
    let city: String?
    let countryCode: String?
    let description: String?
    let permalinkURL: URL?
}

struct SoundCloudArtistDetails: Sendable {
    let profile: SoundCloudArtistProfile
    let topTracks: [RemoteTrack]
}

private actor SoundCloudArtistCache {
    private var cache: [String: SoundCloudArtistDetails] = [:]

    func get(key: String) -> SoundCloudArtistDetails? {
        cache[key]
    }

    func set(_ details: SoundCloudArtistDetails, for key: String) {
        cache[key] = details
    }
}

final class SoundCloudArtistService: Sendable {
    static let shared = SoundCloudArtistService()

    private let cache = SoundCloudArtistCache()

    private init() {}

    func cachedDetails(for artistName: String) async -> SoundCloudArtistDetails? {
        let key = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return await cache.get(key: key)
    }

    func fetchArtistDetails(artistName: String, sampleSoundCloudTrackRemoteID: String?) async -> SoundCloudArtistDetails? {
        let cacheKey = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let cached = await cache.get(key: cacheKey) {
            return cached
        }

        return await Task.detached(priority: .utility) { [self] () -> SoundCloudArtistDetails? in
            let sc = ProviderRegistry.shared.soundCloud

            var userJSON: [String: Any]?
            if let remoteID = sampleSoundCloudTrackRemoteID,
               !remoteID.isEmpty,
               let userID = await sc.fetchTrackOwnerUserID(trackRemoteID: remoteID) {
                userJSON = await sc.fetchUserProfileJSON(userID: userID)
            }

            if userJSON == nil {
                userJSON = await sc.searchBestUserJSON(artistName: artistName)
                if let uid = userJSON?["id"] as? Int,
                   let full = await sc.fetchUserProfileJSON(userID: uid) {
                    userJSON = full
                }
            }

            guard let rawUser = userJSON, let userID = rawUser["id"] as? Int else {
                return nil
            }

            let topTracks = await sc.fetchUserTopOrRecentTracks(userID: userID)
            let profile = parseProfile(rawUser, userID: userID, fallbackName: artistName)
            let details = SoundCloudArtistDetails(profile: profile, topTracks: topTracks)
            await cache.set(details, for: cacheKey)
            return details
        }.value
    }

    private func parseProfile(_ json: [String: Any], userID: Int, fallbackName: String) -> SoundCloudArtistProfile {
        let username = ((json["username"] as? String) ?? fallbackName).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawAvatar = json["avatar_url"] as? String
        let avatarURL = rawAvatar.flatMap { URL(string: $0.replacingOccurrences(of: "-large.", with: "-t500x500.")) }

        var bannerURL: URL?
        if let visualsObj = json["visuals"] as? [String: Any],
           let visualsArr = visualsObj["visuals"] as? [[String: Any]],
           let firstVisual = visualsArr.first,
           let visualStr = firstVisual["visual_url"] as? String {
            bannerURL = URL(string: visualStr)
        }

        let followers = (json["followers_count"] as? Int) ?? 0
        let city = (json["city"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let country = (json["country_code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = (json["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let permalink = (json["permalink_url"] as? String).flatMap { URL(string: $0) }

        return SoundCloudArtistProfile(
            userID: userID,
            username: username.isEmpty ? fallbackName : username,
            avatarURL: avatarURL,
            bannerURL: bannerURL,
            followersCount: followers,
            city: (city?.isEmpty == false) ? city : nil,
            countryCode: (country?.isEmpty == false) ? country : nil,
            description: (desc?.isEmpty == false) ? desc : nil,
            permalinkURL: permalink
        )
    }
}
