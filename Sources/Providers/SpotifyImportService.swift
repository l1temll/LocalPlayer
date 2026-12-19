import Foundation

enum SpotifyMatchSource: String, CaseIterable, Identifiable, Sendable {
    case soundcloud = "SoundCloud"
    case youtube = "YouTube Music"
    case auto = "Авто (SC + YT)"

    var id: String { rawValue }
}

struct SpotifyTrackStub: Sendable, Identifiable {
    let id: UUID
    let spotifyID: String?
    let title: String
    let artist: String
    let durationSec: Double
    let isLocal: Bool
    let position: Int

    init(spotifyID: String? = nil, title: String, artist: String, durationSec: Double, isLocal: Bool = false, position: Int = 0) {
        self.id = UUID()
        self.spotifyID = spotifyID
        self.title = title
        self.artist = artist
        self.durationSec = durationSec
        self.isLocal = isLocal
        self.position = position
    }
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
    let unmatchedTracks: [SpotifyTrackStub]
    let usedEmbedFallback: Bool
    let isPotentiallyTruncated: Bool
}

private actor SpotifyPathfinderHashStore {
    static let shared = SpotifyPathfinderHashStore()

    private let defaultsKey = "lp_spotify_playlist_hash_v1"
    private let defaultHash = "9d10e82a075b6d371a5a8161fc8b1b802ca55971d52bb79d127a0251a432c57e"
    private var cachedHash: String?
    private var inFlightRefreshTask: Task<String?, Never>?
    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    private static let webPlayerJSRegex = try? NSRegularExpression(pattern: #"https://open\.spotifycdn\.com/cdn/build/web-player/web-player\.[A-Za-z0-9_-]+\.js"#)
    private static let pathfinderHashRegex = try? NSRegularExpression(pattern: #""(?:fetchPlaylistContents|fetchPlaylist)","query","([a-f0-9]{64})""#)

    func currentHash() -> String {
        if let cachedHash = cachedHash, !cachedHash.isEmpty {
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
        if Task.isCancelled { return nil }
        let task: Task<String?, Never>
        if let existing = inFlightRefreshTask {
            task = existing
        } else {
            let newTask = Task<String?, Never> {
                await self.performRefreshHashFromWebPlayer(playlistID: playlistID)
            }
            inFlightRefreshTask = newTask
            task = newTask
        }
        let result = await task.value
        if inFlightRefreshTask == task {
            inFlightRefreshTask = nil
        }
        if let newHash = result, !newHash.isEmpty, !task.isCancelled {
            cachedHash = newHash
            UserDefaults.standard.set(newHash, forKey: defaultsKey)
        }
        return result
    }

    private func performRefreshHashFromWebPlayer(playlistID: String) async -> String? {
        guard !Task.isCancelled,
              let pageURL = URL(string: "https://open.spotify.com/playlist/\(playlistID)") else { return nil }
        var pageReq = URLRequest(url: pageURL)
        pageReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        pageReq.timeoutInterval = 15

        guard let (pageData, pageResp) = try? await URLSession.shared.data(for: pageReq),
              let pageHTTP = pageResp as? HTTPURLResponse,
              (200...299).contains(pageHTTP.statusCode),
              let html = String(data: pageData, encoding: .utf8) else {
            return nil
        }

        guard !Task.isCancelled,
              let jsRegex = Self.webPlayerJSRegex,
              let jsMatch = jsRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let jsRange = Range(jsMatch.range(at: 0), in: html),
              let jsURL = URL(string: String(html[jsRange])) else {
            return nil
        }

        var jsReq = URLRequest(url: jsURL)
        jsReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        jsReq.timeoutInterval = 25

        guard let (jsData, jsResp) = try? await URLSession.shared.data(for: jsReq),
              let jsHTTP = jsResp as? HTTPURLResponse,
              (200...299).contains(jsHTTP.statusCode),
              !Task.isCancelled,
              let js = String(data: jsData, encoding: .utf8) else {
            return nil
        }

        guard let hashRegex = Self.pathfinderHashRegex,
              let hashMatch = hashRegex.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
              hashMatch.numberOfRanges > 1,
              let hashRange = Range(hashMatch.range(at: 1), in: js) else {
            return nil
        }

        return String(js[hashRange])
    }
}

final class SpotifyImportService: Sendable {
    static let shared = SpotifyImportService()

    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    private let maxSpotifyTracks = 2000

    private static let localDomainTagRegex = try? NSRegularExpression(
        pattern: #"\s*\((?:www\.|[a-z0-9-]+\.(?:ru|com|net|org|me|su|cc))[^)]*\)\s*$"#,
        options: [.caseInsensitive]
    )
    private static let nextDataRegex = try? NSRegularExpression(
        pattern: #"<script[^>]*id="__NEXT_DATA__"[^>]*>(.*?)</script>"#,
        options: [.dotMatchesLineSeparators, .caseInsensitive]
    )
    private static let cleanTitleQueryRegexes: [NSRegularExpression] = [
        #"\((?:feat|ft|with)\.?\s+[^)]+\)"#,
        #"\[(?:feat|ft|with)\.?\s+[^\]]+\]"#,
        #"\s*-\s*(?:remaster(?:ed)?|explicit|radio edit|single version|album version).*$"#,
        #"\[(explicit|remastered.*?)\]"#,
        #"\((explicit|remastered.*?)\)"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    private static let whitespaceCollapseRegex = try? NSRegularExpression(pattern: #"\s+"#, options: [])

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
        preferredSource: SpotifyMatchSource = .soundcloud,
        onProgress: @escaping @Sendable (Int, Int, String) -> Void
    ) async throws -> SpotifyImportResult {
        onProgress(0, 0, "Получаем список треков из Spotify...")
        let stub = try await fetchSpotifyMetadata(from: rawInput)
        let total = stub.tracks.count
        guard total > 0 else {
            throw ProviderError.parseFailed("В плейлисте Spotify не найдено треков. Убедись, что он открытый (Public).")
        }

        let positionedTracks = stub.tracks.enumerated().map { idx, item in
            SpotifyTrackStub(
                spotifyID: item.spotifyID,
                title: item.title,
                artist: item.artist,
                durationSec: item.durationSec,
                isLocal: item.isLocal,
                position: idx
            )
        }

        let embedPrefix = stub.usedEmbedFallback && stub.isPotentiallyTruncated
            ? "Embed-лимит (~100). "
            : ""

        var matchedTracks: [RemoteTrack] = []
        var unmatchedTracks: [SpotifyTrackStub] = []

        switch preferredSource {
        case .soundcloud:
            onProgress(0, total, "\(embedPrefix)Получено: \(total) • Подбор SoundCloud: 0 / \(total)...")
            let batchResult = try await SoundCloudTrackMatcher.shared.matchPlaylist(
                stubs: positionedTracks,
                statusPrefix: embedPrefix,
                onProgress: onProgress
            )
            matchedTracks = batchResult.matchedTracks
            unmatchedTracks = batchResult.unmatchedTracks

        case .auto:
            onProgress(0, total, "\(embedPrefix)Получено: \(total) • Подбор SoundCloud: 0 / \(total)...")
            let scBatch = try await SoundCloudTrackMatcher.shared.matchPlaylist(
                stubs: positionedTracks,
                statusPrefix: embedPrefix,
                onProgress: onProgress
            )
            let scUnmatchedPositions = Set(scBatch.unmatchedTracks.map(\.position))
            let scMatchedPositions = positionedTracks.map(\.position).filter { !scUnmatchedPositions.contains($0) }
            var combined: [(position: Int, track: RemoteTrack)] = []
            combined.reserveCapacity(total)
            for (pos, track) in zip(scMatchedPositions, scBatch.matchedTracks) {
                combined.append((pos, track))
            }
            if !scBatch.unmatchedTracks.isEmpty {
                let ytRes = try await matchStrictYouTube(
                    stubs: scBatch.unmatchedTracks,
                    statusPrefix: "\(embedPrefix)Добор YT: ",
                    onProgress: onProgress
                )
                let ytUnmatchedPositions = Set(ytRes.unmatched.map(\.position))
                let ytMatchedPositions = scBatch.unmatchedTracks.map(\.position).filter { !ytUnmatchedPositions.contains($0) }
                for (pos, track) in zip(ytMatchedPositions, ytRes.matched) {
                    combined.append((pos, track))
                }
                unmatchedTracks = ytRes.unmatched
            }
            combined.sort { $0.position < $1.position }
            matchedTracks = combined.map(\.track)

        case .youtube:
            onProgress(0, total, "\(embedPrefix)Получено: \(total) • Подбор YouTube: 0 / \(total)...")
            let ytRes = try await matchStrictYouTube(
                stubs: positionedTracks,
                statusPrefix: embedPrefix,
                onProgress: onProgress
            )
            matchedTracks = ytRes.matched
            unmatchedTracks = ytRes.unmatched
        }

        guard !matchedTracks.isEmpty else {
            throw ProviderError.parseFailed("Не удалось найти точных совпадений (0 из \(total))")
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
            unmatchedTracks: unmatchedTracks,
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
           let token = await fetchClientCredentialsToken(clientID: clientID, clientSecret: clientSecret) {
            do {
                return try await fetchViaSpotifyWebAPI(entityType: entityType, entityID: entityID, sourceURL: expandedURL, token: token)
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch {
                // Fall through to next metadata source
            }
        }

        // 2. Spotify Web Access Token via sp_dc cookie (unlimited pagination up to 2000 tracks)
        if let spDc = cfg.spotifySpDc, !spDc.isEmpty,
           let token = await fetchWebAccessToken(spDcCookie: spDc) {
            do {
                return try await fetchViaSpotifyWebAPI(entityType: entityType, entityID: entityID, sourceURL: expandedURL, token: token)
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch {
                // Fall through to Embed + Pathfinder
            }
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
            try Task.checkCancellation()
            if embedResult.stub.tracks.count >= 90 || embedResult.isExcessive {
                do {
                    let fullAPI = try await fetchViaSpotifyWebAPI(entityType: entityType, entityID: entityID, sourceURL: expandedURL, token: anonToken)
                    if fullAPI.tracks.count > embedResult.stub.tracks.count {
                        return fullAPI
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let urlErr as URLError where urlErr.code == .cancelled {
                    throw CancellationError()
                } catch {
                    // Fall back to embed stub
                }
            }
        }
        return embedResult.stub
    }

    private func stubDedupKey(_ stub: SpotifyTrackStub) -> String {
        if let sid = stub.spotifyID, !sid.isEmpty {
            return "id::\(sid)"
        }
        return "local::\(stub.title.lowercased())::\(stub.artist.lowercased())"
    }

    private func performSpotifyRequestWith429Retry(_ req: URLRequest, maxAttempts: Int = 3) async throws -> (Data, HTTPURLResponse?) {
        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            let (data, response) = try await URLSession.shared.data(for: req)
            let http = response as? HTTPURLResponse
            if let status = http?.statusCode, status == 429, attempt < maxAttempts - 1 {
                let retryAfter = Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? Double(attempt + 1) * 1.5
                let delaySec = min(max(retryAfter, 0.5), 8.0)
                try await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                continue
            }
            return (data, http)
        }
        throw ProviderError.httpStatus(429, "Spotify rate limit")
    }

    private func fetchPlaylistViaPathfinder(
        entityID: String,
        embedStub: SpotifyPlaylistStub,
        anonymousToken: String
    ) async -> SpotifyPlaylistStub? {
        var currentHash = await SpotifyPathfinderHashStore.shared.currentHash()
        var refreshedHash = false
        var tracks: [SpotifyTrackStub] = []
        var seenKeys = Set<String>()
        var offset = 0
        var expectedTotal = Int.max
        let maxPages = 25
        var pageCount = 0

        while tracks.count < maxSpotifyTracks && offset < expectedTotal && offset < maxSpotifyTracks && pageCount < maxPages {
            if Task.isCancelled { return nil }
            pageCount += 1

            let result = await queryPathfinderPlaylistPage(
                entityID: entityID,
                offset: offset,
                limit: 100,
                sha256Hash: currentHash,
                token: anonymousToken
            )

            switch result {
            case .success(let totalCount, let pageTracks, let rawItemCount):
                if let totalCount = totalCount, totalCount > 0 {
                    expectedTotal = min(totalCount, maxSpotifyTracks)
                }
                var newUniqueCount = 0
                for t in pageTracks {
                    if seenKeys.insert(stubDedupKey(t)).inserted {
                        tracks.append(t)
                        newUniqueCount += 1
                    }
                }
                if rawItemCount == 0 || rawItemCount < 100 || newUniqueCount == 0 {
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

            case .cancelled:
                return nil

            case .failed:
                guard !tracks.isEmpty else { return nil }
                let dedupedPartial = deduplicateStubs(tracks)
                return SpotifyPlaylistStub(
                    title: embedStub.title,
                    sourceURL: embedStub.sourceURL,
                    artworkURL: embedStub.artworkURL,
                    tracks: Array(dedupedPartial.prefix(maxSpotifyTracks)),
                    usedEmbedFallback: false,
                    isPotentiallyTruncated: dedupedPartial.count < expectedTotal
                )
            }
        }

        guard !tracks.isEmpty else { return nil }
        let deduped = deduplicateStubs(tracks)
        return SpotifyPlaylistStub(
            title: embedStub.title,
            sourceURL: embedStub.sourceURL,
            artworkURL: embedStub.artworkURL,
            tracks: Array(deduped.prefix(maxSpotifyTracks)),
            usedEmbedFallback: false,
            isPotentiallyTruncated: false
        )
    }

    private enum PathfinderPageResult {
        case success(totalCount: Int?, tracks: [SpotifyTrackStub], rawItemCount: Int)
        case persistedQueryNotFound
        case cancelled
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

        let data: Data
        let http: HTTPURLResponse
        do {
            let (respData, respHTTP) = try await performSpotifyRequestWith429Retry(req)
            guard let unwrappedHTTP = respHTTP else { return .failed }
            data = respData
            http = unwrappedHTTP
        } catch is CancellationError {
            return .cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            return .cancelled
        } catch {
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
            let rawName = ((data["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawArtist = cleanSpotifySubtitle((data["artistName"] as? String) ?? "")
            let durMs = ((data["localTrackDuration"] as? [String: Any])?["totalMilliseconds"] as? Double)
                ?? Double(((data["localTrackDuration"] as? [String: Any])?["totalMilliseconds"] as? Int) ?? 0)
            return parseLocalTrackStub(rawTitle: rawName, rawArtist: rawArtist, durationMs: durMs)
        }

        guard let tTitle = (data["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !tTitle.isEmpty else { return nil }
        let spotifyID = extractSpotifyTrackID(fromURI: data["uri"] as? String)
        let artistItems = ((data["artists"] as? [String: Any])?["items"] as? [[String: Any]]) ?? []
        let artists = artistItems
            .compactMap { ($0["profile"] as? [String: Any])?["name"] as? String }
            .joined(separator: ", ")
        let durMs = ((data["trackDuration"] as? [String: Any])?["totalMilliseconds"] as? Double)
            ?? Double(((data["trackDuration"] as? [String: Any])?["totalMilliseconds"] as? Int) ?? 0)
        return SpotifyTrackStub(spotifyID: spotifyID, title: tTitle, artist: artists, durationSec: durMs / 1000.0, isLocal: false)
    }

    private func parseLocalTrackStub(rawTitle: String, rawArtist: String, durationMs: Double) -> SpotifyTrackStub? {
        let trimmedName = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let cleanedName = stripDomainTagFromLocalTrack(trimmedName)
        guard !cleanedName.isEmpty else { return nil }
        let cleanedArtist = cleanSpotifySubtitle(rawArtist)
        if cleanedArtist.isEmpty {
            for sep in [" — ", " – ", " - "] {
                if let range = cleanedName.range(of: sep) {
                    let artistPart = String(cleanedName[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let titlePart = String(cleanedName[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !artistPart.isEmpty && !titlePart.isEmpty {
                        return SpotifyTrackStub(spotifyID: nil, title: titlePart, artist: artistPart, durationSec: durationMs / 1000.0, isLocal: true)
                    }
                }
            }
            if durationMs <= 0 { return nil }
        }
        return SpotifyTrackStub(spotifyID: nil, title: cleanedName, artist: cleanedArtist, durationSec: durationMs / 1000.0, isLocal: true)
    }

    private func stripDomainTagFromLocalTrack(_ text: String) -> String {
        guard let regex = Self.localDomainTagRegex else {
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
            let (data, http) = try await performSpotifyRequestWith429Retry(req)
            if let http = http, !(200...299).contains(http.statusCode) {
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
            let spotifyID = (json["id"] as? String) ?? entityID
            let artists = (json["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
            let durMs = (json["duration_ms"] as? Double) ?? Double((json["duration_ms"] as? Int) ?? 0)
            let albumImages = ((json["album"] as? [String: Any])?["images"] as? [[String: Any]]) ?? []
            let artURL = (albumImages.first?["url"] as? String).flatMap { URL(string: $0) }
            return SpotifyPlaylistStub(
                title: title,
                sourceURL: sourceURL,
                artworkURL: artURL,
                tracks: [SpotifyTrackStub(spotifyID: spotifyID, title: title, artist: artists, durationSec: durMs / 1000.0)],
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
            var pageCount = 0
            let maxPages = 40
            while tracks.count < maxSpotifyTracks && pageCount < maxPages {
                try Task.checkCancellation()
                pageCount += 1
                let page = try await apiGet("https://api.spotify.com/v1/albums/\(entityID)/tracks?limit=50&offset=\(offset)")
                let items = (page["items"] as? [[String: Any]]) ?? []
                if items.isEmpty { break }
                for item in items {
                    guard let tTitle = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !tTitle.isEmpty else { continue }
                    let spotifyID = (item["id"] as? String) ?? extractSpotifyTrackID(fromURI: item["uri"] as? String)
                    let artists = (item["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
                    let durMs = (item["duration_ms"] as? Double) ?? Double((item["duration_ms"] as? Int) ?? 0)
                    tracks.append(SpotifyTrackStub(spotifyID: spotifyID, title: tTitle, artist: artists, durationSec: durMs / 1000.0))
                }
                if page["next"] == nil || (page["next"] is NSNull) { break }
                offset += 50
            }
            return SpotifyPlaylistStub(
                title: title,
                sourceURL: sourceURL,
                artworkURL: artURL,
                tracks: deduplicateStubs(tracks),
                usedEmbedFallback: false,
                isPotentiallyTruncated: false
            )
        }

        // Playlist pagination: strictly playlist tracks (limit=100, offset=0,100... up to 2000), ignoring recommended/empty local tracks
        let meta = try await apiGet("https://api.spotify.com/v1/playlists/\(entityID)?fields=name,images")
        let title = (meta["name"] as? String) ?? "Spotify Плейлист"
        let images = (meta["images"] as? [[String: Any]]) ?? []
        let artURL = (images.first?["url"] as? String).flatMap { URL(string: $0) }

        var tracks: [SpotifyTrackStub] = []
        var offset = 0
        var pageCount = 0
        let maxPages = 25
        var useItemsEndpoint = false
        while tracks.count < maxSpotifyTracks && pageCount < maxPages {
            try Task.checkCancellation()
            pageCount += 1
            let page: [String: Any]
            if useItemsEndpoint {
                page = try await apiGet("https://api.spotify.com/v1/playlists/\(entityID)/items?limit=100&offset=\(offset)")
            } else {
                do {
                    page = try await apiGet("https://api.spotify.com/v1/playlists/\(entityID)/tracks?limit=100&offset=\(offset)&fields=items(is_local,track(id,uri,name,duration_ms,artists(name),is_local)),next,total")
                } catch is CancellationError {
                    throw CancellationError()
                } catch let err as ProviderError {
                    if case .httpStatus(let code, _) = err, (code == 400 || code == 403 || code == 404) {
                        useItemsEndpoint = true
                        page = try await apiGet("https://api.spotify.com/v1/playlists/\(entityID)/items?limit=100&offset=\(offset)")
                    } else {
                        throw err
                    }
                }
            }
            let items = (page["items"] as? [[String: Any]]) ?? []
            if items.isEmpty { break }
            for entry in items {
                let entryIsLocal = (entry["is_local"] as? Bool) == true
                guard let track = (entry["track"] as? [String: Any]) ?? (entry["item"] as? [String: Any]) else { continue }
                let trackIsLocal = entryIsLocal || ((track["is_local"] as? Bool) == true)
                let tTitle = ((track["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tTitle.isEmpty else { continue }
                let spotifyID = trackIsLocal ? nil : ((track["id"] as? String) ?? extractSpotifyTrackID(fromURI: track["uri"] as? String))
                let artists = (track["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
                let durMs = (track["duration_ms"] as? Double) ?? Double((track["duration_ms"] as? Int) ?? 0)
                if trackIsLocal && artists.isEmpty && durMs <= 0 { continue }
                tracks.append(SpotifyTrackStub(spotifyID: spotifyID, title: tTitle, artist: artists, durationSec: durMs / 1000.0, isLocal: trackIsLocal))
            }
            if page["next"] == nil || (page["next"] is NSNull) { break }
            offset += 100
        }

        return SpotifyPlaylistStub(
            title: title,
            sourceURL: sourceURL,
            artworkURL: artURL,
            tracks: Array(deduplicateStubs(tracks).prefix(maxSpotifyTracks)),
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

        let (data, http) = try await performSpotifyRequestWith429Retry(req)
        if let http = http, !(200...299).contains(http.statusCode) {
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
        var rawTrackListCount = 0
        if let trackList = entity["trackList"] as? [[String: Any]], !trackList.isEmpty {
            rawTrackListCount = trackList.count
            for item in trackList {
                let isLocal = (item["isLocal"] as? Bool == true) || (item["is_local"] as? Bool == true)
                let tTitle = ((item["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tTitle.isEmpty else { continue }
                let subtitle = cleanSpotifySubtitle((item["subtitle"] as? String) ?? "")
                let durMs = (item["duration"] as? Double) ?? Double((item["duration"] as? Int) ?? 0)
                if isLocal {
                    if let localStub = parseLocalTrackStub(rawTitle: tTitle, rawArtist: subtitle, durationMs: durMs) {
                        stubs.append(localStub)
                    }
                    continue
                }
                let sid = extractSpotifyTrackID(fromURI: item["uri"] as? String)
                stubs.append(SpotifyTrackStub(spotifyID: sid, title: tTitle, artist: subtitle, durationSec: durMs / 1000.0, isLocal: false))
            }
        } else if entityType == "track" {
            let artistsArr = (entity["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            let artistStr = artistsArr.isEmpty
                ? cleanSpotifySubtitle((entity["subtitle"] as? String) ?? "")
                : artistsArr.joined(separator: ", ")
            let durMs = (entity["duration"] as? Double) ?? Double((entity["duration"] as? Int) ?? 0)
            if !rawTitle.isEmpty {
                stubs.append(SpotifyTrackStub(spotifyID: entityID, title: rawTitle, artist: artistStr, durationSec: durMs / 1000.0))
            }
        }

        let deduped = deduplicateStubs(stubs)
        let truncated = entityType == "playlist" && (isExcessive || rawTrackListCount >= 95)
        let stub = SpotifyPlaylistStub(
            title: rawTitle,
            sourceURL: sourceURL,
            artworkURL: coverArt,
            tracks: deduped,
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
        req.httpMethod = "HEAD"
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
        guard let regex = Self.nextDataRegex else {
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

    private func extractSpotifyTrackID(fromURI uri: String?) -> String? {
        guard let uri = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !uri.isEmpty else { return nil }
        if uri.hasPrefix("spotify:track:") {
            let id = String(uri.dropFirst("spotify:track:".count))
            return id.isEmpty ? nil : id
        }
        return nil
    }

    private func deduplicateStubs(_ stubs: [SpotifyTrackStub]) -> [SpotifyTrackStub] {
        var seenIDs = Set<String>()
        var seenLocalKeys = Set<String>()
        var result: [SpotifyTrackStub] = []
        result.reserveCapacity(stubs.count)
        for stub in stubs {
            if let sid = stub.spotifyID, !sid.isEmpty {
                if seenIDs.insert(sid).inserted {
                    result.append(stub)
                }
            } else {
                let key = "\(stub.title.lowercased())::\(stub.artist.lowercased())"
                if seenLocalKeys.insert(key).inserted {
                    result.append(stub)
                }
            }
        }
        return result
    }

    // MARK: - Strict YouTube Matching (when YouTube Music source is chosen)

    private func matchStrictYouTube(
        stubs: [SpotifyTrackStub],
        statusPrefix: String,
        onProgress: @escaping @Sendable (Int, Int, String) -> Void
    ) async throws -> (matched: [RemoteTrack], unmatched: [SpotifyTrackStub]) {
        let total = stubs.count
        guard total > 0 else { return ([], []) }

        var indexedResults = Array<RemoteTrack?>(repeating: nil, count: total)
        var completed = 0
        var matched = 0
        let workers = 3
        var nextIndex = 0

        try await withThrowingTaskGroup(of: (Int, RemoteTrack?).self) { group in
            let initial = min(workers, total)
            for _ in 0..<initial {
                let idx = nextIndex
                nextIndex += 1
                let item = stubs[idx]
                group.addTask {
                    let match = try await self.findStrictYouTubeMatch(for: item)
                    return (idx, match)
                }
            }

            while let (idx, track) = try await group.next() {
                try Task.checkCancellation()
                indexedResults[idx] = track
                completed += 1
                if track != nil { matched += 1 }
                onProgress(completed, total, "\(statusPrefix)YouTube: \(completed) / \(total) (найдено: \(matched))")

                if nextIndex < total {
                    let nextIdx = nextIndex
                    nextIndex += 1
                    let nextItem = stubs[nextIdx]
                    group.addTask {
                        let match = try await self.findStrictYouTubeMatch(for: nextItem)
                        return (nextIdx, match)
                    }
                }
            }
        }

        var found: [RemoteTrack] = []
        var missing: [SpotifyTrackStub] = []
        for (idx, stub) in stubs.enumerated() {
            if let track = indexedResults[idx] {
                found.append(track)
            } else {
                missing.append(stub)
            }
        }
        return (found, missing)
    }

    private func findStrictYouTubeMatch(for stub: SpotifyTrackStub) async throws -> RemoteTrack? {
        try Task.checkCancellation()
        let cleanedTitle = cleanTitleForQuery(stub.title)
        let primaryArtist = primaryArtistName(from: stub.artist)
        guard !cleanedTitle.isEmpty else { return nil }
        let query = primaryArtist.isEmpty ? cleanedTitle : "\(primaryArtist) \(cleanedTitle)"

        let ytPage: RemoteSearchPage
        do {
            ytPage = try await ProviderRegistry.shared.youtubeMusic.searchPage(query: query, cursor: nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw CancellationError()
        } catch {
            return nil
        }
        guard !ytPage.tracks.isEmpty else {
            return nil
        }

        var bestTrack: RemoteTrack?
        var bestScore = 0.55
        for cand in ytPage.tracks.prefix(15) {
            if let s = strictYouTubeScore(candidate: cand, stub: stub, cleanStubTitle: cleanedTitle, primaryArtist: primaryArtist),
               s > bestScore {
                bestScore = s
                bestTrack = cand
            }
        }
        return bestTrack
    }

    private func strictYouTubeScore(
        candidate: RemoteTrack,
        stub: SpotifyTrackStub,
        cleanStubTitle: String,
        primaryArtist: String
    ) -> Double? {
        if stub.durationSec > 60 && candidate.duration > 0 && candidate.duration <= 36 {
            return nil
        }
        if stub.durationSec > 15 && candidate.duration > 15 && abs(candidate.duration - stub.durationSec) > 35 {
            return nil
        }

        let stubOrigLower = normalize(stub.title + " " + stub.artist)
        let candRawLower = normalize(candidate.title)
        let junkWords = [
            "slowed", "reverb", "nightcore", "speed up", "sped up", "8d",
            "karaoke", "instrumental", "cover", "кавер", "remix", "type beat",
            "minus", "минус", "mashup", "bass boosted", "live", "acoustic", "pitched"
        ]
        for kw in junkWords {
            if candRawLower.contains(kw) && !stubOrigLower.contains(kw) {
                return nil
            }
        }

        let stubTitleNorm = normalize(cleanStubTitle)
        let candTitleNorm = normalize(cleanTitleForQuery(candidate.title))
        let candArtistNorm = normalize(candidate.artist)
        let primaryArtistNorm = normalize(primaryArtist)

        let stubTitleTokens = Set(tokenize(stubTitleNorm))
        let candTitleTokens = Set(tokenize(candTitleNorm))
        guard !stubTitleTokens.isEmpty && !candTitleTokens.isEmpty else { return nil }

        let hits = stubTitleTokens.intersection(candTitleTokens).count
        let recall = Double(hits) / Double(stubTitleTokens.count)
        guard recall >= 0.50 else { return nil }
        let jaccard = Double(hits) / Double(max(stubTitleTokens.union(candTitleTokens).count, 1))
        var score = jaccard * 0.28 + recall * 0.24
        if candTitleNorm == stubTitleNorm || (stubTitleNorm.count >= 4 && candTitleNorm.contains(stubTitleNorm)) {
            score += 0.12
        }

        if !primaryArtistNorm.isEmpty {
            if candArtistNorm == primaryArtistNorm || (primaryArtistNorm.count >= 4 && candArtistNorm.contains(primaryArtistNorm)) {
                score += 0.32
            } else if primaryArtistNorm.count >= 4 && candTitleNorm.contains(primaryArtistNorm) {
                score += 0.24
            } else {
                let artistTokens = Set(tokenize(primaryArtistNorm))
                let candPool = Set(tokenize(candArtistNorm + " " + candTitleNorm))
                let artistHit = artistTokens.isEmpty ? 0.0 : Double(artistTokens.intersection(candPool).count) / Double(artistTokens.count)
                if artistHit < 0.35 {
                    return nil
                }
                score += artistHit * 0.24
            }
        }

        if stub.durationSec > 10 && candidate.duration > 10 {
            let diff = abs(candidate.duration - stub.durationSec)
            if diff <= 5 { score += 0.35 }
            else if diff <= 15 { score += 0.12 }
            else { score -= 0.08 }
        }
        return score
    }

    private func cleanTitleForQuery(_ title: String) -> String {
        var result = title
        for regex in Self.cleanTitleQueryRegexes {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let ws = Self.whitespaceCollapseRegex {
            result = ws.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: " ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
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
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tokenize(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }
}
