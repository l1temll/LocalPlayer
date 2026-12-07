import Foundation

enum SpotifyMatchSource: String, CaseIterable, Identifiable, Sendable {
    case auto = "Авто (SC + YT)"
    case soundcloud = "SoundCloud"
    case youtube = "YouTube Music"

    var id: String { rawValue }
}

struct SpotifyTrackStub: Sendable {
    let title: String
    let artist: String
    let durationSec: Double
}

struct SpotifyPlaylistStub: Sendable {
    let title: String
    let sourceURL: URL
    let artworkURL: URL?
    let tracks: [SpotifyTrackStub]
    let usedEmbedFallback: Bool
    let isPotentiallyTruncated: Bool
}

struct SpotifyImportResult: Sendable {
    let playlist: RemotePlaylist
    let totalCount: Int
    let matchedCount: Int
    let usedEmbedFallback: Bool
    let isPotentiallyTruncated: Bool
}

private actor SpotifyPathfinderHashStore {
    static let shared = SpotifyPathfinderHashStore()

    private let defaultsKey = "lp_spotify_playlist_hash_v1"
    private let defaultHash = "9d10e82a075b6d371a5a8161fc8b1b802ca55971d52bb79d127a0251a432c57e"
    private var cachedHash: String?
    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    func currentHash() -> String {
        if let cachedHash, !cachedHash.isEmpty {
            return cachedHash
        }
        if let stored = UserDefaults.standard.string(forKey: defaultsKey), stored.count == 64 {
            cachedHash = stored
            return stored
        }
        cachedHash = defaultHash
        return defaultHash
    }

    func refreshHashFromWebPlayer(playlistID: String) async -> String? {
        guard let pageURL = URL(string: "https://open.spotify.com/playlist/\(playlistID)") else { return nil }
        var pageReq = URLRequest(url: pageURL)
        pageReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        pageReq.timeoutInterval = 15

        guard let (pageData, _) = try? await URLSession.shared.data(for: pageReq),
              let html = String(data: pageData, encoding: .utf8) else {
            return nil
        }

        let jsPattern = #"https://open\.spotifycdn\.com/cdn/build/web-player/web-player\.[A-Za-z0-9_-]+\.js"#
        guard let jsRegex = try? NSRegularExpression(pattern: jsPattern),
              let jsMatch = jsRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let jsRange = Range(jsMatch.range(at: 0), in: html),
              let jsURL = URL(string: String(html[jsRange])) else {
            return nil
        }

        var jsReq = URLRequest(url: jsURL)
        jsReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        jsReq.timeoutInterval = 25

        guard let (jsData, _) = try? await URLSession.shared.data(for: jsReq),
              let js = String(data: jsData, encoding: .utf8) else {
            return nil
        }

        let hashPattern = #""(?:fetchPlaylistContents|fetchPlaylist)","query","([a-f0-9]{64})""#
        guard let hashRegex = try? NSRegularExpression(pattern: hashPattern),
              let hashMatch = hashRegex.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
              hashMatch.numberOfRanges > 1,
              let hashRange = Range(hashMatch.range(at: 1), in: js) else {
            return nil
        }

        let newHash = String(js[hashRange])
        cachedHash = newHash
        UserDefaults.standard.set(newHash, forKey: defaultsKey)
        return newHash
    }
}

final class SpotifyImportService: Sendable {
    static let shared = SpotifyImportService()

    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    private let maxSpotifyTracks = 2000

    private init() {}

    func canHandle(urlString: String) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("spotify:playlist:") || trimmed.hasPrefix("spotify:album:") || trimmed.hasPrefix("spotify:track:") {
            return true
        }
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return canHandle(url: url)
    }

    func canHandle(url: URL) -> Bool {
        if url.scheme?.lowercased() == "spotify" { return true }
        guard let host = url.host?.lowercased() else { return false }
        return host == "open.spotify.com" ||
            host == "play.spotify.com" ||
            host == "spotify.link" ||
            host == "spoti.fi" ||
            host.hasSuffix(".spotify.com") ||
            host == "spotify.app.link"
    }

    func resolveAndMatchPlaylist(
        from rawInput: String,
        preferredSource: SpotifyMatchSource = .auto,
        onProgress: @escaping @Sendable (Int, Int, String) -> Void
    ) async throws -> SpotifyImportResult {
        onProgress(0, 0, "Получаем список треков из Spotify...")
        let stub = try await fetchSpotifyMetadata(from: rawInput)
        let total = stub.tracks.count
        guard total > 0 else {
            throw ProviderError.parseFailed("В плейлисте Spotify не найдено треков. Убедись, что он открытый (Public).")
        }

        let embedPrefix = stub.usedEmbedFallback && stub.isPotentiallyTruncated
            ? "Embed-лимит (~100). "
            : ""
        onProgress(0, total, "\(embedPrefix)Получено: \(total) • Подбор: 0 / \(total)...")

        var indexedResults = Array<RemoteTrack?>(repeating: nil, count: total)
        var completed = 0
        var matched = 0
        let batchSize = 6

        var start = 0
        while start < total {
            try Task.checkCancellation()
            let end = min(start + batchSize, total)
            let slice = Array(start..<end)

            await withTaskGroup(of: (Int, RemoteTrack?).self) { group in
                for idx in slice {
                    let item = stub.tracks[idx]
                    group.addTask {
                        let match = await self.findBestMatchWithRetry(for: item, source: preferredSource)
                        return (idx, match)
                    }
                }
                for await (idx, track) in group {
                    indexedResults[idx] = track
                    completed += 1
                    if track != nil { matched += 1 }
                    let snapDone = completed
                    let snapMatched = matched
                    onProgress(snapDone, total, "\(embedPrefix)Получено: \(total) • Найдено: \(snapMatched) / \(snapDone)...")
                }
            }
            start = end
        }

        let matchedTracks = indexedResults.compactMap { $0 }
        guard !matchedTracks.isEmpty else {
            throw ProviderError.parseFailed("Не удалось найти совпадения для треков из плейлиста Spotify")
        }

        let playlist = RemotePlaylist(
            sourceID: "spotify",
            title: stub.title,
            sourceURL: stub.sourceURL,
            artworkURL: stub.artworkURL,
            tracks: matchedTracks
        )
        return SpotifyImportResult(
            playlist: playlist,
            totalCount: total,
            matchedCount: matchedTracks.count,
            usedEmbedFallback: stub.usedEmbedFallback,
            isPotentiallyTruncated: stub.isPotentiallyTruncated
        )
    }

    // MARK: - Full Spotify Metadata Extraction (Web API / sp_dc / Embed)

    func fetchSpotifyMetadata(from rawInput: String) async throws -> SpotifyPlaylistStub {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedURL = try normalizeSpotifyURIOrURL(trimmed)
        let expandedURL = try await expandShortLinkIfNeeded(normalizedURL)

        guard let (entityType, entityID) = extractTypeAndID(from: expandedURL) else {
            throw ProviderError.invalidURL
        }

        let cfg = ProviderRegistry.shared.remoteConfig

        // 1. Official Spotify Web API via Client Credentials (unlimited pagination up to 2000 tracks)
        if let clientID = cfg.spotifyClientID, !clientID.isEmpty,
           let clientSecret = cfg.spotifyClientSecret, !clientSecret.isEmpty,
           let token = await fetchClientCredentialsToken(clientID: clientID, clientSecret: clientSecret),
           let apiStub = try? await fetchViaSpotifyWebAPI(entityType: entityType, entityID: entityID, sourceURL: expandedURL, token: token) {
            return apiStub
        }

        // 2. Spotify Web Access Token via sp_dc cookie (unlimited pagination up to 2000 tracks)
        if let spDc = cfg.spotifySpDc, !spDc.isEmpty,
           let token = await fetchWebAccessToken(spDcCookie: spDc),
           let apiStub = try? await fetchViaSpotifyWebAPI(entityType: entityType, entityID: entityID, sourceURL: expandedURL, token: token) {
            return apiStub
        }

        // 3. Embed HTML + Pathfinder v2 full pagination (works up to 2000 tracks without API key/cookie)
        let embedResult = try await fetchViaEmbed(entityType: entityType, entityID: entityID, sourceURL: expandedURL)
        if entityType == "playlist",
           let anonToken = embedResult.anonymousToken,
           !anonToken.isEmpty {
            if let pathfinderStub = await fetchPlaylistViaPathfinder(
                entityID: entityID,
                embedStub: embedResult.stub,
                anonymousToken: anonToken
            ), !pathfinderStub.tracks.isEmpty {
                return pathfinderStub
            }
            if embedResult.stub.tracks.count >= 90 || embedResult.isExcessive,
               let fullAPI = try? await fetchViaSpotifyWebAPI(entityType: entityType, entityID: entityID, sourceURL: expandedURL, token: anonToken),
               fullAPI.tracks.count > embedResult.stub.tracks.count {
                return fullAPI
            }
        }
        return embedResult.stub
    }

    private func fetchPlaylistViaPathfinder(
        entityID: String,
        embedStub: SpotifyPlaylistStub,
        anonymousToken: String
    ) async -> SpotifyPlaylistStub? {
        var currentHash = await SpotifyPathfinderHashStore.shared.currentHash()
        var refreshedHash = false
        var tracks: [SpotifyTrackStub] = []
        var offset = 0
        var expectedTotal = Int.max

        while tracks.count < maxSpotifyTracks && offset < expectedTotal {
            if Task.isCancelled { return nil }

            let result = await queryPathfinderPlaylistPage(
                entityID: entityID,
                offset: offset,
                limit: 100,
                sha256Hash: currentHash,
                token: anonymousToken
            )

            switch result {
            case .success(let totalCount, let pageTracks, let rawItemCount):
                if let totalCount, totalCount > 0 {
                    expectedTotal = min(totalCount, maxSpotifyTracks)
                }
                tracks.append(contentsOf: pageTracks)
                if rawItemCount == 0 || rawItemCount < 100 {
                    offset = expectedTotal
                } else {
                    offset += rawItemCount
                }

            case .persistedQueryNotFound:
                if !refreshedHash,
                   let fresh = await SpotifyPathfinderHashStore.shared.refreshHashFromWebPlayer(playlistID: entityID) {
                    refreshedHash = true
                    currentHash = fresh
                    continue
                }
                return nil

            case .failed:
                return tracks.isEmpty ? nil : SpotifyPlaylistStub(
                    title: embedStub.title,
                    sourceURL: embedStub.sourceURL,
                    artworkURL: embedStub.artworkURL,
                    tracks: Array(tracks.prefix(maxSpotifyTracks)),
                    usedEmbedFallback: false,
                    isPotentiallyTruncated: tracks.count < expectedTotal
                )
            }
        }

        guard !tracks.isEmpty else { return nil }
        return SpotifyPlaylistStub(
            title: embedStub.title,
            sourceURL: embedStub.sourceURL,
            artworkURL: embedStub.artworkURL,
            tracks: Array(tracks.prefix(maxSpotifyTracks)),
            usedEmbedFallback: false,
            isPotentiallyTruncated: false
        )
    }

    private enum PathfinderPageResult {
        case success(totalCount: Int?, tracks: [SpotifyTrackStub], rawItemCount: Int)
        case persistedQueryNotFound
        case failed
    }

    private func queryPathfinderPlaylistPage(
        entityID: String,
        offset: Int,
        limit: Int,
        sha256Hash: String,
        token: String
    ) async -> PathfinderPageResult {
        guard let url = URL(string: "https://api-partner.spotify.com/pathfinder/v2/query") else {
            return .failed
        }
        let payload: [String: Any] = [
            "variables": [
                "uri": "spotify:playlist:\(entityID)",
                "offset": offset,
                "limit": limit,
                "enableWatchFeedEntrypoint": false
            ],
            "operationName": "fetchPlaylistContents",
            "extensions": [
                "persistedQuery": [
                    "version": 1,
                    "sha256Hash": sha256Hash
                ]
            ]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
            return .failed
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else {
            return .failed
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errors = json["errors"] as? [[String: Any]],
               errors.contains(where: { ($0["message"] as? String)?.localizedCaseInsensitiveContains("PersistedQueryNotFound") == true }) {
                return .persistedQueryNotFound
            }
            guard (200...299).contains(http.statusCode),
                  let dataObj = json["data"] as? [String: Any],
                  let playlistV2 = dataObj["playlistV2"] as? [String: Any],
                  let content = playlistV2["content"] as? [String: Any] else {
                return .failed
            }

            let totalCount = content["totalCount"] as? Int
            let items = (content["items"] as? [[String: Any]]) ?? []
            let parsed = items.compactMap { parsePathfinderPlaylistItem($0) }
            return .success(totalCount: totalCount, tracks: parsed, rawItemCount: items.count)
        }
        return .failed
    }

    private func parsePathfinderPlaylistItem(_ entry: [String: Any]) -> SpotifyTrackStub? {
        guard let itemV2 = entry["itemV2"] as? [String: Any],
              let data = itemV2["data"] as? [String: Any] else {
            return nil
        }

        let typename = (data["__typename"] as? String) ?? (itemV2["__typename"] as? String) ?? ""
        if typename.contains("LocalTrack") {
            guard let rawName = data["name"] as? String, !rawName.isEmpty else { return nil }
            let rawArtist = cleanSpotifySubtitle((data["artistName"] as? String) ?? "")
            let durMs = ((data["localTrackDuration"] as? [String: Any])?["totalMilliseconds"] as? Double)
                ?? Double(((data["localTrackDuration"] as? [String: Any])?["totalMilliseconds"] as? Int) ?? 0)
            let cleanedName = stripDomainTagFromLocalTrack(rawName)
            if rawArtist.isEmpty {
                for sep in [" — ", " – ", " - "] {
                    if let range = cleanedName.range(of: sep) {
                        let artistPart = String(cleanedName[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                        let titlePart = String(cleanedName[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !artistPart.isEmpty && !titlePart.isEmpty {
                            return SpotifyTrackStub(title: titlePart, artist: artistPart, durationSec: durMs / 1000.0)
                        }
                    }
                }
            }
            return SpotifyTrackStub(title: cleanedName, artist: rawArtist, durationSec: durMs / 1000.0)
        }

        guard let tTitle = data["name"] as? String, !tTitle.isEmpty else { return nil }
        let artistItems = ((data["artists"] as? [String: Any])?["items"] as? [[String: Any]]) ?? []
        let artists = artistItems
            .compactMap { ($0["profile"] as? [String: Any])?["name"] as? String }
            .joined(separator: ", ")
        let durMs = ((data["trackDuration"] as? [String: Any])?["totalMilliseconds"] as? Double)
            ?? Double(((data["trackDuration"] as? [String: Any])?["totalMilliseconds"] as? Int) ?? 0)
        return SpotifyTrackStub(title: tTitle, artist: artists, durationSec: durMs / 1000.0)
    }

    private func stripDomainTagFromLocalTrack(_ text: String) -> String {
        let pattern = #"\s*\((?:www\.|[a-z0-9-]+\.(?:ru|com|net|org|me|su|cc))[^)]*\)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func fetchClientCredentialsToken(clientID: String, clientSecret: String) async -> String? {
        guard let url = URL(string: "https://accounts.spotify.com/api/token"),
              let credsData = "\(clientID):\(clientSecret)".data(using: .utf8) else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Basic \(credsData.base64EncodedString())", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = "grant_type=client_credentials".data(using: .utf8)
        req.timeoutInterval = 15

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String, !token.isEmpty else {
            return nil
        }
        return token
    }

    private func fetchWebAccessToken(spDcCookie: String) async -> String? {
        guard let url = URL(string: "https://open.spotify.com/get_access_token?reason=transport&productType=web_player") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("sp_dc=\(spDcCookie)", forHTTPHeaderField: "Cookie")
        req.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
        req.timeoutInterval = 15

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["accessToken"] as? String, !token.isEmpty else {
            return nil
        }
        return token
    }

    private func fetchViaSpotifyWebAPI(
        entityType: String,
        entityID: String,
        sourceURL: URL,
        token: String
    ) async throws -> SpotifyPlaylistStub {
        func apiGet(_ urlString: String) async throws -> [String: Any] {
            guard let url = URL(string: urlString) else { throw ProviderError.invalidURL }
            var req = URLRequest(url: url)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw ProviderError.httpStatus(http.statusCode, "Spotify API HTTP \(http.statusCode)")
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ProviderError.parseFailed("Пустой ответ Spotify API")
            }
            return json
        }

        if entityType == "track" {
            let json = try await apiGet("https://api.spotify.com/v1/tracks/\(entityID)")
            let title = (json["name"] as? String) ?? "Spotify Track"
            let artists = (json["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
            let durMs = (json["duration_ms"] as? Double) ?? Double((json["duration_ms"] as? Int) ?? 0)
            let albumImages = ((json["album"] as? [String: Any])?["images"] as? [[String: Any]]) ?? []
            let artURL = (albumImages.first?["url"] as? String).flatMap { URL(string: $0) }
            return SpotifyPlaylistStub(
                title: title,
                sourceURL: sourceURL,
                artworkURL: artURL,
                tracks: [SpotifyTrackStub(title: title, artist: artists, durationSec: durMs / 1000.0)],
                usedEmbedFallback: false,
                isPotentiallyTruncated: false
            )
        }

        if entityType == "album" {
            let meta = try await apiGet("https://api.spotify.com/v1/albums/\(entityID)")
            let title = (meta["name"] as? String) ?? "Spotify Album"
            let images = (meta["images"] as? [[String: Any]]) ?? []
            let artURL = (images.first?["url"] as? String).flatMap { URL(string: $0) }

            var tracks: [SpotifyTrackStub] = []
            var offset = 0
            while tracks.count < maxSpotifyTracks {
                let page = try await apiGet("https://api.spotify.com/v1/albums/\(entityID)/tracks?limit=50&offset=\(offset)")
                let items = (page["items"] as? [[String: Any]]) ?? []
                if items.isEmpty { break }
                for item in items {
                    guard let tTitle = item["name"] as? String, !tTitle.isEmpty else { continue }
                    let artists = (item["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
                    let durMs = (item["duration_ms"] as? Double) ?? Double((item["duration_ms"] as? Int) ?? 0)
                    tracks.append(SpotifyTrackStub(title: tTitle, artist: artists, durationSec: durMs / 1000.0))
                }
                if page["next"] == nil || (page["next"] is NSNull) { break }
                offset += 50
            }
            return SpotifyPlaylistStub(
                title: title,
                sourceURL: sourceURL,
                artworkURL: artURL,
                tracks: tracks,
                usedEmbedFallback: false,
                isPotentiallyTruncated: false
            )
        }

        // Playlist pagination: limit=100, offset = 0, 100, 200... up to 2000
        let meta = try await apiGet("https://api.spotify.com/v1/playlists/\(entityID)?fields=name,images")
        let title = (meta["name"] as? String) ?? "Spotify Плейлист"
        let images = (meta["images"] as? [[String: Any]]) ?? []
        let artURL = (images.first?["url"] as? String).flatMap { URL(string: $0) }

        var tracks: [SpotifyTrackStub] = []
        var offset = 0
        var useItemsEndpoint = false
        while tracks.count < maxSpotifyTracks {
            try Task.checkCancellation()
            let page: [String: Any]
            if useItemsEndpoint {
                page = try await apiGet("https://api.spotify.com/v1/playlists/\(entityID)/items?limit=100&offset=\(offset)")
            } else {
                do {
                    page = try await apiGet("https://api.spotify.com/v1/playlists/\(entityID)/tracks?limit=100&offset=\(offset)&fields=items(track(name,duration_ms,artists(name),is_local)),next,total")
                } catch {
                    useItemsEndpoint = true
                    page = try await apiGet("https://api.spotify.com/v1/playlists/\(entityID)/items?limit=100&offset=\(offset)")
                }
            }
            let items = (page["items"] as? [[String: Any]]) ?? []
            if items.isEmpty { break }
            for entry in items {
                guard let track = (entry["track"] as? [String: Any]) ?? (entry["item"] as? [String: Any]),
                      let tTitle = track["name"] as? String, !tTitle.isEmpty else { continue }
                let artists = (track["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
                let durMs = (track["duration_ms"] as? Double) ?? Double((track["duration_ms"] as? Int) ?? 0)
                tracks.append(SpotifyTrackStub(title: tTitle, artist: artists, durationSec: durMs / 1000.0))
            }
            if page["next"] == nil || (page["next"] is NSNull) { break }
            offset += 100
        }

        return SpotifyPlaylistStub(
            title: title,
            sourceURL: sourceURL,
            artworkURL: artURL,
            tracks: Array(tracks.prefix(maxSpotifyTracks)),
            usedEmbedFallback: false,
            isPotentiallyTruncated: false
        )
    }

    private func fetchViaEmbed(
        entityType: String,
        entityID: String,
        sourceURL: URL
    ) async throws -> (stub: SpotifyPlaylistStub, anonymousToken: String?, isExcessive: Bool) {
        guard let embedURL = URL(string: "https://open.spotify.com/embed/\(entityType)/\(entityID)") else {
            throw ProviderError.invalidURL
        }

        var req = URLRequest(url: embedURL)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("ru,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ProviderError.httpStatus(http.statusCode, "Spotify вернул HTTP \(http.statusCode). Проверь, что ссылка публичная.")
        }

        guard let html = String(data: data, encoding: .utf8) else {
            throw ProviderError.parseFailed("Не удалось прочитать страницу Spotify")
        }

        guard let jsonString = extractNextDataJSON(from: html),
              let jsonData = jsonString.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any],
              let state = pageProps["state"] as? [String: Any],
              let dataObj = state["data"] as? [String: Any],
              let entity = dataObj["entity"] as? [String: Any] else {
            throw ProviderError.parseFailed("Не удалось разобрать треки Spotify (возможно, плейлист приватный)")
        }

        let settings = state["settings"] as? [String: Any]
        let session = settings?["session"] as? [String: Any]
        let anonToken = session?["accessToken"] as? String

        let rawTitle = (entity["name"] as? String) ?? (entity["title"] as? String) ?? "Spotify Плейлист"
        let coverArt = extractCoverArtURL(from: entity)
        let isExcessive = (entity["isExcessive"] as? Bool) == true

        var stubs: [SpotifyTrackStub] = []
        if let trackList = entity["trackList"] as? [[String: Any]], !trackList.isEmpty {
            for item in trackList {
                guard let tTitle = item["title"] as? String, !tTitle.isEmpty else { continue }
                let subtitle = cleanSpotifySubtitle((item["subtitle"] as? String) ?? "")
                let durMs = (item["duration"] as? Double) ?? Double((item["duration"] as? Int) ?? 0)
                stubs.append(SpotifyTrackStub(title: tTitle, artist: subtitle, durationSec: durMs / 1000.0))
            }
        } else if entityType == "track" {
            let artistsArr = (entity["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            let artistStr = artistsArr.isEmpty
                ? cleanSpotifySubtitle((entity["subtitle"] as? String) ?? "")
                : artistsArr.joined(separator: ", ")
            let durMs = (entity["duration"] as? Double) ?? Double((entity["duration"] as? Int) ?? 0)
            if !rawTitle.isEmpty {
                stubs.append(SpotifyTrackStub(title: rawTitle, artist: artistStr, durationSec: durMs / 1000.0))
            }
        }

        let truncated = entityType == "playlist" && (isExcessive || stubs.count >= 95)
        let stub = SpotifyPlaylistStub(
            title: rawTitle,
            sourceURL: sourceURL,
            artworkURL: coverArt,
            tracks: stubs,
            usedEmbedFallback: true,
            isPotentiallyTruncated: truncated
        )
        return (stub, anonToken, isExcessive)
    }

    private func normalizeSpotifyURIOrURL(_ raw: String) throws -> URL {
        let lower = raw.lowercased()
        if lower.hasPrefix("spotify:") {
            let parts = raw.split(separator: ":").map(String.init)
            if parts.count >= 3, ["playlist", "album", "track"].contains(parts[1].lowercased()),
               let u = URL(string: "https://open.spotify.com/\(parts[1].lowercased())/\(parts[2])") {
                return u
            }
            throw ProviderError.invalidURL
        }
        guard let u = URL(string: raw) else { throw ProviderError.invalidURL }
        return u
    }

    private func expandShortLinkIfNeeded(_ url: URL) async throws -> URL {
        guard let host = url.host?.lowercased(),
              host == "spotify.link" || host == "spoti.fi" || host == "spotify.app.link" else {
            return url
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        let (_, response) = try await URLSession.shared.data(for: req)
        return response.url ?? url
    }

    private func extractTypeAndID(from url: URL) -> (String, String)? {
        let components = url.pathComponents.filter { $0 != "/" && !$0.lowercased().hasPrefix("intl-") && $0.lowercased() != "embed" }
        for (idx, comp) in components.enumerated() {
            let lower = comp.lowercased()
            if (lower == "playlist" || lower == "album" || lower == "track"), idx + 1 < components.count {
                let entityID = components[idx + 1]
                if !entityID.isEmpty {
                    return (lower, entityID)
                }
            }
        }
        return nil
    }

    private func extractNextDataJSON(from html: String) -> String? {
        let pattern = #"<script[^>]*id="__NEXT_DATA__"[^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return nil
        }
        let range = NSRange(html.startIndex..., in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              match.numberOfRanges > 1,
              let jsonRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        return String(html[jsonRange])
    }

    private func extractCoverArtURL(from entity: [String: Any]) -> URL? {
        guard let coverArt = entity["coverArt"] as? [String: Any],
              let sources = coverArt["sources"] as? [[String: Any]] else {
            return nil
        }
        let best = sources.max { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }
        return (best?["url"] as? String).flatMap { URL(string: $0) }
    }

    private func cleanSpotifySubtitle(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Smart Multi-Source Track Matching (with Retry & Provider Fallback)

    private func findBestMatchWithRetry(for stub: SpotifyTrackStub, source: SpotifyMatchSource) async -> RemoteTrack? {
        if let first = await findBestMatch(for: stub, source: source) {
            return first
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        return await findBestMatch(for: stub, source: source)
    }

    private func findBestMatch(for stub: SpotifyTrackStub, source: SpotifyMatchSource) async -> RemoteTrack? {
        let cleanedTitle = cleanTitleForQuery(stub.title)
        let primaryArtist = primaryArtistName(from: stub.artist)
        let query = primaryArtist.isEmpty ? cleanedTitle : "\(primaryArtist) \(cleanedTitle)"

        var candidates: [RemoteTrack] = []
        switch source {
        case .soundcloud:
            if let page = try? await ProviderRegistry.shared.soundCloud.searchPage(query: query, cursor: nil) {
                candidates = Array(page.tracks.prefix(15))
            }
            if bestScore(candidates, stub: stub, cleanTitle: cleanedTitle, primaryArtist: primaryArtist) < 0.30,
               let ytPage = try? await ProviderRegistry.shared.youtubeMusic.searchPage(query: query, cursor: nil) {
                candidates.append(contentsOf: ytPage.tracks.prefix(12))
            }

        case .youtube:
            if let page = try? await ProviderRegistry.shared.youtubeMusic.searchPage(query: query, cursor: nil) {
                candidates = Array(page.tracks.prefix(15))
            }
            if bestScore(candidates, stub: stub, cleanTitle: cleanedTitle, primaryArtist: primaryArtist) < 0.30,
               let scPage = try? await ProviderRegistry.shared.soundCloud.searchPage(query: query, cursor: nil) {
                candidates.append(contentsOf: scPage.tracks.prefix(12))
            }

        case .auto:
            async let scTask = try? ProviderRegistry.shared.soundCloud.searchPage(query: query, cursor: nil)
            async let ytTask = try? ProviderRegistry.shared.youtubeMusic.searchPage(query: query, cursor: nil)
            let sc = Array((await scTask)?.tracks.prefix(12) ?? [])
            let yt = Array((await ytTask)?.tracks.prefix(12) ?? [])
            candidates = sc + yt
        }

        if candidates.isEmpty && !primaryArtist.isEmpty && !cleanedTitle.isEmpty {
            if let page = try? await ProviderRegistry.shared.soundCloud.searchPage(query: cleanedTitle, cursor: nil) {
                candidates.append(contentsOf: page.tracks.prefix(10))
            }
            if let page = try? await ProviderRegistry.shared.youtubeMusic.searchPage(query: cleanedTitle, cursor: nil) {
                candidates.append(contentsOf: page.tracks.prefix(10))
            }
        }

        guard !candidates.isEmpty else { return nil }
        let scored = candidates
            .map { (track: $0, score: matchScore(candidate: $0, stub: stub, cleanStubTitle: cleanedTitle, primaryArtist: primaryArtist)) }
            .sorted { $0.score > $1.score }
        return scored.first?.track
    }

    private func bestScore(_ list: [RemoteTrack], stub: SpotifyTrackStub, cleanTitle: String, primaryArtist: String) -> Double {
        list.map { matchScore(candidate: $0, stub: stub, cleanStubTitle: cleanTitle, primaryArtist: primaryArtist) }.max() ?? -1.0
    }

    private func matchScore(
        candidate: RemoteTrack,
        stub: SpotifyTrackStub,
        cleanStubTitle: String,
        primaryArtist: String
    ) -> Double {
        let stubTitleNorm = normalize(cleanStubTitle)
        let stubRawLower = stub.title.lowercased()
        let candTitleNorm = normalize(cleanTitleForQuery(candidate.title))
        let candRawLower = candidate.title.lowercased()
        let candArtistNorm = normalize(candidate.artist)
        let primaryArtistNorm = normalize(primaryArtist)

        let stubTitleTokens = Set(tokenize(stubTitleNorm))
        let candTitleTokens = Set(tokenize(candTitleNorm))

        var score = 0.0

        if !stubTitleTokens.isEmpty && !candTitleTokens.isEmpty {
            let intersection = stubTitleTokens.intersection(candTitleTokens).count
            let union = stubTitleTokens.union(candTitleTokens).count
            let jaccard = Double(intersection) / Double(max(union, 1))
            let recall = Double(intersection) / Double(stubTitleTokens.count)
            score += (jaccard * 0.25 + recall * 0.20)
        }
        if !stubTitleNorm.isEmpty && (candTitleNorm == stubTitleNorm || candTitleNorm.contains(stubTitleNorm)) {
            score += 0.14
        }

        if !primaryArtistNorm.isEmpty {
            if candArtistNorm == primaryArtistNorm || candArtistNorm.contains(primaryArtistNorm) {
                score += 0.30
            } else if candTitleNorm.contains(primaryArtistNorm) {
                score += 0.24
            } else {
                let artistTokens = Set(tokenize(primaryArtistNorm))
                let candAllTokens = Set(tokenize(candArtistNorm + " " + candTitleNorm))
                if !artistTokens.isEmpty {
                    let hit = artistTokens.intersection(candAllTokens).count
                    score += 0.22 * (Double(hit) / Double(artistTokens.count))
                }
            }
        }

        if stub.durationSec > 10 && candidate.duration > 0 {
            if candidate.duration < 36 && stub.durationSec >= 55 {
                score -= 0.85
            } else {
                let diff = abs(candidate.duration - stub.durationSec)
                if diff <= 3 {
                    score += 0.35
                } else if diff <= 7 {
                    score += 0.25
                } else if diff <= 14 {
                    score += 0.12
                } else if diff <= 25 {
                    score += 0.0
                } else if diff <= 40 {
                    score -= 0.25
                } else {
                    score -= 0.55
                }
            }
        }

        let noiseKeywords = [
            "slowed", "reverb", "nightcore", "speed up", "sped up", "8d",
            "karaoke", "instrumental", "cover", "bass boosted", "mashup",
            "live", "tiktok", "remix", "flip", "bootleg"
        ]
        for kw in noiseKeywords {
            if candRawLower.contains(kw) && !stubRawLower.contains(kw) {
                score -= 0.60
                break
            }
        }

        if candidate.sourceID == "soundcloud" {
            score += 0.03
        }

        return score
    }

    private func cleanTitleForQuery(_ title: String) -> String {
        var result = title
        let patterns = [
            #"\((?:feat|ft|with)\.?\s+[^)]+\)"#,
            #"\[(?:feat|ft|with)\.?\s+[^\]]+\]"#,
            #"\s*-\s*(?:remaster(?:ed)?|explicit|radio edit|single version|album version).*$"#,
            #"\[(explicit|remastered.*?)\]"#,
            #"\((explicit|remastered.*?)\)"#
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
            }
        }
        return result.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func primaryArtistName(from raw: String) -> String {
        let cleaned = cleanSpotifySubtitle(raw)
        for sep in [", ", " & ", "; ", " x ", " X "] {
            if let range = cleaned.range(of: sep) {
                let first = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !first.isEmpty { return first }
            }
        }
        return cleaned
    }

    private func normalize(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tokenize(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }
}
