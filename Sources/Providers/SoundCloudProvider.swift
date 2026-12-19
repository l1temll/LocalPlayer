import Foundation

struct SoundCloudSearchCandidate: Sendable {
    let track: RemoteTrack
    let isSnippedOrPreview: Bool
    let hasCompatibleNonOpusFormat: Bool
    let hasHighQualityAAC: Bool
    let policy: String
}

struct SoundCloudUserProfile: Sendable {
    let id: String
    let username: String
    let permalink: String
    let avatarURL: URL?
    let followersCount: Int
    let trackCount: Int
    let verified: Bool
}

actor SoundCloudClientIDStore {
    private var cachedID: String?
    private var rejectedOverrideID: String?
    private var inFlightScrapeTask: Task<String, Error>?
    private var inFlightTaskID: UUID?
    private let defaultsKey = "lp_soundcloud_client_id"

    private static let scriptRegex = try? NSRegularExpression(pattern: #"https://a-v2\.sndcdn\.com/assets/[A-Za-z0-9\-_.]+\.js"#)
    private static let cidRegex = try? NSRegularExpression(pattern: #"client_id\s*[:=]\s*["']([a-zA-Z0-9]{32})["']"#)

    init() {
        self.cachedID = UserDefaults.standard.string(forKey: defaultsKey)
    }

    func get(forceRefresh: Bool = false) async throws -> String {
        try Task.checkCancellation()
        if let override = ProviderRegistry.shared.remoteConfig.soundCloudClientID,
           !override.isEmpty,
           override != rejectedOverrideID,
           !forceRefresh {
            return override
        }
        if !forceRefresh, let cached = cachedID, !cached.isEmpty {
            return cached
        }
        if forceRefresh {
            inFlightScrapeTask?.cancel()
            inFlightScrapeTask = nil
            inFlightTaskID = nil
        } else if let existingTask = inFlightScrapeTask {
            let value = try await existingTask.value
            try Task.checkCancellation()
            return value
        }
        let taskID = UUID()
        let task = Task<String, Error> {
            try await self.scrapeClientID()
        }
        inFlightTaskID = taskID
        inFlightScrapeTask = task
        do {
            let fresh = try await task.value
            if inFlightTaskID == taskID {
                inFlightScrapeTask = nil
                inFlightTaskID = nil
                cachedID = fresh
                UserDefaults.standard.set(fresh, forKey: defaultsKey)
            }
            try Task.checkCancellation()
            return fresh
        } catch {
            if inFlightTaskID == taskID {
                inFlightScrapeTask = nil
                inFlightTaskID = nil
            }
            throw error
        }
    }

    func set(_ newID: String) {
        rejectedOverrideID = nil
        inFlightScrapeTask?.cancel()
        inFlightScrapeTask = nil
        inFlightTaskID = nil
        cachedID = newID
        UserDefaults.standard.set(newID, forKey: defaultsKey)
    }

    func invalidate(failedID: String) {
        if ProviderRegistry.shared.remoteConfig.soundCloudClientID == failedID {
            rejectedOverrideID = failedID
        }
        if cachedID == failedID {
            cachedID = nil
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
        inFlightScrapeTask?.cancel()
        inFlightScrapeTask = nil
        inFlightTaskID = nil
    }

    private func scrapeClientID() async throws -> String {
        try Task.checkCancellation()
        guard let homeURL = URL(string: "https://soundcloud.com") else {
            throw ProviderError.clientIDUnavailable
        }
        var req = URLRequest(url: homeURL)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 12
        let (htmlData, homeResp) = try await URLSession.shared.data(for: req)
        if let http = homeResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ProviderError.httpStatus(http.statusCode, "SoundCloud homepage")
        }
        let html = String(decoding: htmlData, as: UTF8.self)

        guard let scriptRegex = Self.scriptRegex else {
            throw ProviderError.clientIDUnavailable
        }
        let matches = scriptRegex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        let scriptURLs = matches.compactMap { match -> URL? in
            guard let range = Range(match.range, in: html) else { return nil }
            return URL(string: String(html[range]))
        }

        let cidRegex = Self.cidRegex

        for jsURL in scriptURLs.reversed().prefix(12) {
            try Task.checkCancellation()
            var jsReq = URLRequest(url: jsURL)
            jsReq.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            jsReq.timeoutInterval = 12
            do {
                let (jsData, jsResp) = try await URLSession.shared.data(for: jsReq)
                guard let jsHTTP = jsResp as? HTTPURLResponse, (200...299).contains(jsHTTP.statusCode) else {
                    continue
                }
                let jsText = String(decoding: jsData, as: UTF8.self)
                if let match = cidRegex?.firstMatch(in: jsText, range: NSRange(jsText.startIndex..., in: jsText)),
                   let cidRange = Range(match.range(at: 1), in: jsText) {
                    return String(jsText[cidRange])
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch {
                continue
            }
        }
        throw ProviderError.clientIDUnavailable
    }
}

final class SoundCloudProvider: RemoteMediaProvider {
    let id = "soundcloud"
    let displayName = "SoundCloud"

    private let clientIDStore = SoundCloudClientIDStore()
    private let baseAPI = "https://api-v2.soundcloud.com"
    private let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let hlsBandwidthRegex = try? NSRegularExpression(pattern: #"BANDWIDTH=(\d+)"#, options: [.caseInsensitive])
    private static let hlsKeyMethodRegex = try? NSRegularExpression(pattern: #"METHOD=([^,\s]+)"#, options: [.caseInsensitive])
    private static let hlsKeyURIRegex = try? NSRegularExpression(pattern: #"URI="([^"]+)""#, options: [])
    private static let bitrateRegex = try? NSRegularExpression(pattern: #"\d{2,4}"#, options: [])

    func overrideClientID(_ id: String) async {
        await clientIDStore.set(id)
    }

    func canHandle(url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") || host == "on.soundcloud.com" || host == "snd.sc"
    }

    private func validatedNextURL(from raw: String?) -> URL? {
        guard let raw = raw, !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "api-v2.soundcloud.com" else {
            return nil
        }
        return url
    }

    private func encodedPathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#&=")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private func parseID(_ raw: Any?) -> String? {
        guard let raw = raw, !(raw is NSNull) else { return nil }
        if let i = raw as? Int { return String(i) }
        if let i64 = raw as? Int64 { return String(i64) }
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            return num.stringValue
        }
        return nil
    }

    private func authorizedGet(baseURL: URL, extraQueryItems: [URLQueryItem] = []) async throws -> Data {
        var forceRefresh = false
        var lastError: Error = ProviderError.clientIDUnavailable
        for attempt in 0..<3 {
            try Task.checkCancellation()
            let cid = try await clientIDStore.get(forceRefresh: forceRefresh)
            forceRefresh = false

            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            var items = components?.queryItems ?? []
            items.removeAll { $0.name == "client_id" }
            items.append(contentsOf: extraQueryItems)
            items.append(URLQueryItem(name: "client_id", value: cid))
            components?.queryItems = items
            guard let finalURL = components?.url else { throw ProviderError.invalidURL }

            var req = URLRequest(url: finalURL)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.timeoutInterval = 20

            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 && attempt == 0 {
                    lastError = ProviderError.httpStatus(401, "SoundCloud API")
                    await clientIDStore.invalidate(failedID: cid)
                    forceRefresh = true
                    continue
                }
                if http.statusCode == 403 && attempt == 0 {
                    lastError = ProviderError.httpStatus(403, "SoundCloud API")
                    // Refresh without wiping the persisted client_id globally (a single track may be geo-blocked).
                    forceRefresh = true
                    continue
                }
                if http.statusCode == 429 {
                    lastError = ProviderError.httpStatus(429, "SoundCloud API")
                    if attempt < 2 {
                        let retryAfter = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? Double(attempt + 1) * 1.5
                        let delaySec = min(max(retryAfter, 0.5), 8.0)
                        try await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                        continue
                    }
                    throw lastError
                }
                if (500...599).contains(http.statusCode) {
                    lastError = ProviderError.httpStatus(http.statusCode, "SoundCloud API")
                    if attempt < 2 {
                        let delaySec = attempt == 0 ? 0.5 : 1.2
                        try await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                        continue
                    }
                    throw lastError
                }
                guard (200...299).contains(http.statusCode) else {
                    throw ProviderError.httpStatus(http.statusCode, "SoundCloud API")
                }
            }
            return data
        }
        throw lastError
    }

    private func apiGet(path: String, queryItems: [URLQueryItem] = []) async throws -> Data {
        guard let url = URL(string: "\(baseAPI)\(path)") else {
            throw ProviderError.invalidURL
        }
        return try await authorizedGet(baseURL: url, extraQueryItems: queryItems)
    }

    func search(query: String) async throws -> [RemoteTrack] {
        try await searchPage(query: query, cursor: nil).tracks
    }

    func searchCandidates(query: String, limit: Int = 20) async throws -> [SoundCloudSearchCandidate] {
        let data = try await apiGet(
            path: "/search/tracks",
            queryItems: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: "\(limit)"),
                URLQueryItem(name: "offset", value: "0")
            ]
        )
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let collection = json["collection"] as? [[String: Any]] else {
            return []
        }
        return collection.compactMap { parseCandidateJSON($0) }
    }

    func searchPage(query: String, cursor: String?) async throws -> RemoteSearchPage {
        if let cursor = cursor, !cursor.isEmpty {
            guard let nextURL = validatedNextURL(from: cursor) else {
                return RemoteSearchPage(tracks: [], nextCursor: nil)
            }
            let data = try await authorizedGet(baseURL: nextURL)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let collection = json["collection"] as? [[String: Any]] else {
                return RemoteSearchPage(tracks: [], nextCursor: nil)
            }
            let tracks = collection.compactMap { parseTrackJSON($0) }
            let nextHref = validatedNextURL(from: json["next_href"] as? String)?.absoluteString
            return RemoteSearchPage(tracks: tracks, nextCursor: nextHref)
        }

        async let trackSearchTask: (tracks: [RemoteTrack], nextHref: String?) = {
            let data = try await apiGet(
                path: "/search/tracks",
                queryItems: [
                    URLQueryItem(name: "q", value: query),
                    URLQueryItem(name: "limit", value: "50"),
                    URLQueryItem(name: "offset", value: "0"),
                    URLQueryItem(name: "linked_partitioning", value: "1")
                ]
            )
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let collection = json["collection"] as? [[String: Any]] else {
                return ([], nil)
            }
            let tracks = collection.compactMap { parseTrackJSON($0) }
            let nextHref = validatedNextURL(from: json["next_href"] as? String)?.absoluteString
            return (tracks, nextHref)
        }()

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let looksLikeArtistQuery = trimmedQuery.count >= 2
            && !trimmedQuery.contains(" - ")
            && !trimmedQuery.contains(" — ")
            && trimmedQuery.split(whereSeparator: { $0.isWhitespace }).count <= 3

        async let artistTracksTask: [RemoteTrack] = looksLikeArtistQuery
            ? fetchMatchingArtistTracks(query: query)
            : []

        let searchResult = try await trackSearchTask
        let artistTracks = await artistTracksTask

        var seen = Set<String>()
        var merged: [RemoteTrack] = []
        // Put SoundCloud's own relevance-ranked track search results FIRST, then append artist tracks
        for t in searchResult.tracks + artistTracks {
            if seen.insert(t.remoteID).inserted {
                merged.append(t)
            }
        }
        return RemoteSearchPage(tracks: merged, nextCursor: searchResult.nextHref)
    }

    private func fetchMatchingArtistTracks(query: String) async -> [RemoteTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        guard let userData = try? await apiGet(
            path: "/search/users",
            queryItems: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: "3")
            ]
        ),
        let userJSON = try? JSONSerialization.jsonObject(with: userData) as? [String: Any],
        let users = userJSON["collection"] as? [[String: Any]] else {
            return []
        }

        let normQuery = trimmed.lowercased()
        let isSingleWord = !normQuery.contains(" ")
        guard let matchedUser = users.first(where: { u in
            let name = ((u["username"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let perm = ((u["permalink"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let trackCount = (u["track_count"] as? Int) ?? 0
            guard trackCount > 0, !name.isEmpty else { return false }
            if name == normQuery || perm == normQuery { return true }
            if normQuery.count >= 4 && (name.contains(normQuery) || perm.contains(normQuery)) { return true }
            return isSingleWord && name.count >= 4 && normQuery.contains(name)
        }),
        let userID = parseID(matchedUser["id"]) else {
            return []
        }

        let safeUserID = encodedPathSegment(userID)
        guard let tracksData = try? await apiGet(
            path: "/users/\(safeUserID)/tracks",
            queryItems: [
                URLQueryItem(name: "limit", value: "50"),
                URLQueryItem(name: "linked_partitioning", value: "1")
            ]
        ),
        let tracksJSON = try? JSONSerialization.jsonObject(with: tracksData) as? [String: Any],
        let collection = tracksJSON["collection"] as? [[String: Any]] else {
            return []
        }
        return collection.compactMap { parseTrackJSON($0) }
    }

    func resolvePlaylist(url: URL) async throws -> RemotePlaylist {
        let expanded = try await expandShortURLIfNeeded(url)
        let resolveTarget = normalizeUserLikesURL(expanded)

        let data = try await apiGet(
            path: "/resolve",
            queryItems: [URLQueryItem(name: "url", value: resolveTarget.absoluteString)]
        )
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.parseFailed("Пустой ответ SoundCloud")
        }

        let kind = json["kind"] as? String ?? ""
        if kind == "track", let single = parseTrackJSON(json) {
            return RemotePlaylist(
                sourceID: id,
                title: single.title,
                sourceURL: expanded,
                artworkURL: single.artworkURL,
                tracks: [single]
            )
        }

        if kind == "user", let userID = parseID(json["id"]) {
            let username = (json["username"] as? String) ?? "SoundCloud"
            let tracks = try await fetchUserLikes(userID: userID)
            return RemotePlaylist(
                sourceID: id,
                title: "Лайки \(username)",
                sourceURL: expanded,
                artworkURL: parseArtworkURL(json["avatar_url"] as? String),
                tracks: tracks
            )
        }

        let title = (json["title"] as? String) ?? "Плейлист SoundCloud"
        let playlistID = parseID(json["id"])
        let secretToken = json["secret_token"] as? String
        let playlistArt = parseArtworkURL(json["artwork_url"] as? String)
        let rawTracks = json["tracks"] as? [[String: Any]] ?? []

        var orderedIDs: [String] = []
        var fullByID: [String: RemoteTrack] = [:]
        var missingIDs: [String] = []
        var seenMissingIDs = Set<String>()

        for item in rawTracks {
            guard let tid = parseID(item["id"]) else { continue }
            orderedIDs.append(tid)
            if item["title"] != nil, let parsed = parseTrackJSON(item) {
                fullByID[tid] = parsed
            } else if seenMissingIDs.insert(tid).inserted {
                missingIDs.append(tid)
            }
        }

        let chunkSize = 50
        var lastChunkError: Error?
        for start in stride(from: 0, to: missingIDs.count, by: chunkSize) {
            try Task.checkCancellation()
            let end = min(start + chunkSize, missingIDs.count)
            let chunk = missingIDs[start..<end]
            let idsParam = chunk.joined(separator: ",")
            var qItems = [URLQueryItem(name: "ids", value: idsParam)]
            if let pid = playlistID {
                qItems.append(URLQueryItem(name: "playlistId", value: pid))
            }
            if let token = secretToken, !token.isEmpty {
                qItems.append(URLQueryItem(name: "playlistSecretToken", value: token))
            }

            var chunkLoaded = false
            for attempt in 0..<3 {
                do {
                    let chunkData = try await apiGet(path: "/tracks", queryItems: qItems)
                    if let arr = try JSONSerialization.jsonObject(with: chunkData) as? [[String: Any]] {
                        for obj in arr {
                            if let tid = parseID(obj["id"]), let parsed = parseTrackJSON(obj) {
                                fullByID[tid] = parsed
                            }
                        }
                        chunkLoaded = true
                        break
                    } else {
                        lastChunkError = ProviderError.parseFailed("Некорректный ответ /tracks SoundCloud")
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastChunkError = error
                    if attempt < 2 {
                        let backoffNs = UInt64((attempt == 0 ? 500 : 1500) * 1_000_000)
                        try await Task.sleep(nanoseconds: backoffNs)
                    }
                }
            }
            if !chunkLoaded && start == 0 && fullByID.isEmpty, let err = lastChunkError {
                throw err
            }
            if end < missingIDs.count {
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        }

        let resolvedTracks = orderedIDs.compactMap { fullByID[$0] }
        return RemotePlaylist(
            sourceID: id,
            title: title,
            sourceURL: expanded,
            artworkURL: playlistArt ?? resolvedTracks.first?.artworkURL,
            tracks: resolvedTracks
        )
    }

    private func normalizeUserLikesURL(_ url: URL) -> URL {
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        if parts.count == 2 && parts[1].lowercased() == "likes" {
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            comps?.path = "/\(parts[0])"
            if let userURL = comps?.url {
                return userURL
            }
        }
        return url
    }

    private func fetchUserLikes(userID: String) async throws -> [RemoteTrack] {
        var collected: [RemoteTrack] = []
        var seenTrackIDs = Set<String>()
        var visitedHrefs = Set<String>()
        let safeUserID = encodedPathSegment(userID)
        var nextHref: String? = "\(baseAPI)/users/\(safeUserID)/track_likes?limit=100"
        var pages = 0

        while let href = nextHref, pages < 80, !visitedHrefs.contains(href), let pageURL = validatedNextURL(from: href) {
            try Task.checkCancellation()
            visitedHrefs.insert(href)
            pages += 1

            var pageData: Data?
            for attempt in 0..<3 {
                do {
                    pageData = try await authorizedGet(baseURL: pageURL)
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if attempt == 2 {
                        if collected.isEmpty { throw error }
                    } else {
                        try await Task.sleep(nanoseconds: UInt64((attempt + 1) * 600_000_000))
                    }
                }
            }

            guard let data = pageData,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let collection = json["collection"] as? [[String: Any]] else {
                break
            }

            for entry in collection {
                if let trackObj = entry["track"] as? [String: Any],
                   let parsed = parseTrackJSON(trackObj),
                   !seenTrackIDs.contains(parsed.remoteID) {
                    seenTrackIDs.insert(parsed.remoteID)
                    collected.append(parsed)
                }
            }
            nextHref = validatedNextURL(from: json["next_href"] as? String)?.absoluteString
            if nextHref != nil {
                try await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        return collected
    }

    func resolvePlaybackAsset(trackID: String, remoteURL: URL?) async throws -> PlaybackAsset {
        try await resolvePlaybackAsset(
            trackID: trackID,
            remoteURL: remoteURL,
            preferredQuality: ProviderRegistry.shared.audioQualitySettings.downloadQuality
        )
    }

    func resolvePlaybackAsset(trackID: String, remoteURL: URL?, preferredQuality: AudioQualityTier) async throws -> PlaybackAsset {
        try await resolvePlaybackAsset(
            trackID: trackID,
            remoteURL: remoteURL,
            preferredQuality: preferredQuality,
            avoidHLSAAC: false
        )
    }

    func resolveFallbackNonHLSAACAsset(trackID: String, preferredQuality: AudioQualityTier) async -> PlaybackAsset? {
        try? await resolvePlaybackAsset(
            trackID: trackID,
            remoteURL: nil,
            preferredQuality: preferredQuality,
            avoidHLSAAC: true
        )
    }

    private func resolvePlaybackAsset(
        trackID: String,
        remoteURL: URL?,
        preferredQuality: AudioQualityTier,
        avoidHLSAAC: Bool
    ) async throws -> PlaybackAsset {
        let safeTrackID = encodedPathSegment(trackID)
        let data = try await apiGet(path: "/tracks/\(safeTrackID)")
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let media = json["media"] as? [String: Any],
              let transcodings = media["transcodings"] as? [[String: Any]],
              !transcodings.isEmpty else {
            throw ProviderError.streamUnavailable("Транскодинги SoundCloud не найдены")
        }

        let trackAuth = json["track_authorization"] as? String

        func inferredBitrateKbps(_ t: [String: Any]) -> Int {
            let format = t["format"] as? [String: Any]
            let mime = ((format?["mime_type"] as? String) ?? "").lowercased()
            let quality = ((t["quality"] as? String) ?? "").lowercased()
            let preset = ((t["preset"] as? String) ?? "").lowercased()

            if let rx = Self.bitrateRegex {
                let matches = rx.matches(in: preset, range: NSRange(preset.startIndex..., in: preset))
                for match in matches.reversed() {
                    if let r = Range(match.range, in: preset),
                       let parsed = Int(preset[r]),
                       parsed >= 48 && parsed <= 1411 {
                        return parsed
                    }
                }
            }
            if quality == "hq" {
                return (mime.contains("mp4") || mime.contains("aac")) ? 256 : 320
            }
            if preset.contains("aac") {
                return quality == "lq" ? 96 : 160
            }
            if mime.contains("mpeg") || preset.contains("mp3") {
                return quality == "lq" ? 96 : 128
            }
            return quality == "lq" ? 96 : 128
        }

        func score(_ t: [String: Any]) -> Int {
            let format = t["format"] as? [String: Any]
            let proto = ((format?["protocol"] as? String) ?? "").lowercased()
            let mime = ((format?["mime_type"] as? String) ?? "").lowercased()
            let quality = ((t["quality"] as? String) ?? "").lowercased()
            let preset = ((t["preset"] as? String) ?? "").lowercased()

            if mime.contains("opus") || mime.contains("ogg") || preset.contains("opus") {
                return -500
            }
            // Encrypted SoundCloud HLS (ctr-encrypted-hls / cbc-encrypted-hls / encrypted-hls) uses custom/DRM keys
            // that fail in AVPlayer with NSURLErrorUnsupportedURL (-1002).
            if proto.contains("encrypted") {
                return -500
            }
            let isAAC = mime.contains("mp4") || mime.contains("aac") || preset.contains("aac")
            let isMP3 = mime.contains("mpeg") || preset.contains("mp3")
            let isABR = mime.contains("mpegurl") || preset.contains("abr")
            guard isAAC || isMP3 || isABR else { return -500 }

            if avoidHLSAAC && !(proto == "progressive" || isMP3) {
                return -500
            }

            let kbps = inferredBitrateKbps(t)
            var s = 0

            let isAAC256 = isAAC && (preset.contains("256") || kbps >= 256 || quality == "hq")
            let isAAC160 = isAAC && !isAAC256 && (preset.contains("160") || kbps >= 140)
            let isAAC96 = isAAC && !isAAC256 && !isAAC160 && (preset.contains("96") || quality == "lq" || kbps <= 104)

            switch preferredQuality {
            case .maximum:
                // Priority: aac_256k -> aac_160k -> mp3_128k -> aac_96k
                if isAAC256 {
                    s = 10_000
                } else if isAAC160 {
                    s = 8_000
                } else if isMP3 && quality != "lq" && kbps >= 112 {
                    s = 6_000
                } else if isMP3 {
                    s = 5_000
                } else if isABR {
                    s = 4_000
                } else if isAAC96 {
                    s = 1_000
                } else {
                    s = 2_000
                }
                if proto == "progressive" { s += 200 }
                s += kbps

            case .high:
                // Priority: aac_160k / mp3_128k (up to 192k) -> aac_256k -> aac_96k
                if isAAC160 {
                    s = 10_000
                } else if isMP3 && quality != "lq" && kbps >= 112 && kbps <= 192 {
                    s = 9_000
                } else if isMP3 && kbps <= 192 {
                    s = 7_500
                } else if isAAC256 {
                    s = 6_000
                } else if isABR {
                    s = 4_000
                } else if isMP3 {
                    s = 3_000
                } else if isAAC96 {
                    s = 1_000
                } else {
                    s = 2_000
                }
                if proto == "progressive" { s += 200 }
                s += min(kbps, 192)

            case .standard:
                if quality == "lq" || kbps <= 128 { s += 500 }
                if isAAC { s += 300 }
                else if isMP3 { s += 250 }
                else if isABR { s += 120 }
                s -= abs(kbps - 96)
            }
            return s
        }

        let fullTranscodings = transcodings.filter { ($0["snipped"] as? Bool) != true }
        guard !fullTranscodings.isEmpty else {
            throw ProviderError.streamUnavailable("Доступно только 30-сек. превью SoundCloud Go+")
        }

        let compatible = fullTranscodings
            .map { (transcoding: $0, score: score($0)) }
            .filter { $0.score > 0 }
            .sorted { $0.score > $1.score }
            .map(\.transcoding)

        guard !compatible.isEmpty else {
            let hasEncryptedOnly = fullTranscodings.contains {
                let p = ((($0["format"] as? [String: Any])?["protocol"] as? String) ?? "").lowercased()
                return p.contains("encrypted")
            }
            if hasEncryptedOnly {
                throw ProviderError.streamUnavailable("Трек SoundCloud защищён DRM (encrypted-hls)")
            }
            throw ProviderError.streamUnavailable("Трек доступен только в неподдерживаемом iOS формате (Opus/OGG)")
        }

        var lastError: Error = ProviderError.streamUnavailable("Не удалось получить подписанный URL потока")
        for chosen in compatible {
            try Task.checkCancellation()
            guard let transcodingURLString = chosen["url"] as? String,
                  let resolveURL = URL(string: transcodingURLString) else {
                continue
            }

            var extraItems: [URLQueryItem] = []
            if let auth = trackAuth, !auth.isEmpty {
                extraItems.append(URLQueryItem(name: "track_authorization", value: auth))
            }

            do {
                let streamData = try await authorizedGet(baseURL: resolveURL, extraQueryItems: extraItems)
                guard let streamJSON = try JSONSerialization.jsonObject(with: streamData) as? [String: Any],
                      let finalURLString = streamJSON["url"] as? String,
                      let finalURL = URL(string: finalURLString),
                      let scheme = finalURL.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" else {
                    continue
                }

                let formatDict = chosen["format"] as? [String: Any]
                let proto = ((formatDict?["protocol"] as? String) ?? "hls").lowercased()
                let mime = ((formatDict?["mime_type"] as? String) ?? "").lowercased()
                let kbps = inferredBitrateKbps(chosen)
                let headers = ["User-Agent": userAgent]

                if proto == "progressive" {
                    let playable = await probePlayableByte(url: finalURL, headers: headers)
                    guard playable else {
                        lastError = ProviderError.streamUnavailable("Поток SoundCloud недоступен (probe)")
                        continue
                    }
                    let fmtLabel = (mime.contains("mp4") || mime.contains("aac")) ? "M4A" : "MP3"
                    return PlaybackAsset(kind: .remoteDirect(url: finalURL, headers: headers, format: fmtLabel), bitrateKbps: kbps)
                } else {
                    let resolvedHLS = await resolvePlayableHLSPlaylist(
                        url: finalURL,
                        headers: headers,
                        preferredQuality: preferredQuality,
                        depth: 0
                    )
                    try Task.checkCancellation()
                    guard let resolvedHLS = resolvedHLS else {
                        lastError = ProviderError.streamUnavailable("HLS-поток SoundCloud не поддерживается iOS")
                        continue
                    }
                    let fmtLabel = mime.contains("mpeg") ? "HLS MP3" : "HLS AAC"
                    let effectiveKbps = resolvedHLS.bandwidthKbps ?? kbps
                    return PlaybackAsset(kind: .remoteHLS(url: resolvedHLS.url, headers: headers, format: fmtLabel), bitrateKbps: effectiveKbps)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    private func probePlayableByte(url: URL, headers: [String: String]) async -> Bool {
        do {
            try Task.checkCancellation()
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
            req.timeoutInterval = 5.0
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            let (asyncBytes, resp) = try await URLSession.shared.bytes(for: req)
            defer { asyncBytes.task.cancel() }
            guard let http = resp as? HTTPURLResponse,
                  http.statusCode == 200 || http.statusCode == 206 else {
                return false
            }
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if contentType.contains("text/html")
                || contentType.contains("application/json")
                || contentType.contains("text/plain") {
                return false
            }
            var iterator = asyncBytes.makeAsyncIterator()
            guard let _ = try await iterator.next() else {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    /// Verifies an HLS playlist before handing it to AVPlayer, rejecting DRM/unsupported key schemes,
    /// selecting the BANDWIDTH variant matching `preferredQuality` in master playlists, and probing the first media segment.
    private func resolvePlayableHLSPlaylist(
        url: URL,
        headers: [String: String],
        preferredQuality: AudioQualityTier,
        depth: Int
    ) async -> (url: URL, bandwidthKbps: Int?)? {
        guard depth <= 2, !Task.isCancelled else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }

        let text = String(decoding: data, as: UTF8.self)
        guard text.contains("#EXTM3U") else { return nil }

        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var masterVariants: [(bandwidth: Int, url: URL)] = []
        var firstSegmentURL: URL?

        for (idx, line) in lines.enumerated() {
            if line.hasPrefix("#EXT-X-KEY:") || line.hasPrefix("#EXT-X-SESSION-KEY:") {
                let upper = line.uppercased()
                if upper.contains("SKD://") || upper.contains("DRM://") {
                    return nil
                }
                if let methodRx = Self.hlsKeyMethodRegex,
                   let methodMatch = methodRx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                   let methodRange = Range(methodMatch.range(at: 1), in: line) {
                    let method = line[methodRange].uppercased()
                    if method.contains("CTR") || method.contains("SAMPLE-AES") || method.contains("CENC") {
                        return nil
                    }
                }
                if let uriRx = Self.hlsKeyURIRegex,
                   let uriMatch = uriRx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                   let uriRange = Range(uriMatch.range(at: 1), in: line) {
                    let uriRaw = String(line[uriRange])
                    guard let keyURL = URL(string: uriRaw, relativeTo: url)?.absoluteURL,
                          let keyScheme = keyURL.scheme?.lowercased(),
                          keyScheme == "http" || keyScheme == "https" else {
                        return nil
                    }
                }
            } else if line.hasPrefix("#EXT-X-STREAM-INF") {
                if idx + 1 < lines.count {
                    let next = lines[idx + 1]
                    if !next.hasPrefix("#"),
                       let childURL = URL(string: next, relativeTo: url)?.absoluteURL,
                       let childScheme = childURL.scheme?.lowercased(),
                       childScheme == "http" || childScheme == "https" {
                        let bw = parseHLSBandwidth(from: line)
                        masterVariants.append((bandwidth: bw, url: childURL))
                    }
                }
            } else if !line.hasPrefix("#") {
                if firstSegmentURL == nil,
                   let segURL = URL(string: line, relativeTo: url)?.absoluteURL,
                   let segScheme = segURL.scheme?.lowercased(),
                   segScheme == "http" || segScheme == "https" {
                    firstSegmentURL = segURL
                }
            }
        }

        if !masterVariants.isEmpty {
            let sortedVariants: [(bandwidth: Int, url: URL)]
            switch preferredQuality {
            case .maximum:
                sortedVariants = masterVariants.sorted { $0.bandwidth > $1.bandwidth }
            case .high:
                let limit = preferredQuality.targetHLSBitrateBps // 192_000
                sortedVariants = masterVariants.sorted { lhs, rhs in
                    let lhsKnown = lhs.bandwidth > 0
                    let rhsKnown = rhs.bandwidth > 0
                    if lhsKnown != rhsKnown { return lhsKnown }
                    let lhsInLimit = lhsKnown && lhs.bandwidth <= limit
                    let rhsInLimit = rhsKnown && rhs.bandwidth <= limit
                    if lhsInLimit != rhsInLimit {
                        return lhsInLimit
                    }
                    if lhsInLimit {
                        return lhs.bandwidth > rhs.bandwidth
                    }
                    return lhs.bandwidth < rhs.bandwidth
                }
            case .standard:
                let target = preferredQuality.targetHLSBitrateBps // 96_000
                sortedVariants = masterVariants.sorted { lhs, rhs in
                    let lhsKnown = lhs.bandwidth > 0
                    let rhsKnown = rhs.bandwidth > 0
                    if lhsKnown != rhsKnown { return lhsKnown }
                    let lhsDist = abs(lhs.bandwidth - target)
                    let rhsDist = abs(rhs.bandwidth - target)
                    if lhsDist != rhsDist {
                        return lhsDist < rhsDist
                    }
                    return lhs.bandwidth < rhs.bandwidth
                }
            }
            for variant in sortedVariants {
                if Task.isCancelled { return nil }
                if let resolved = await resolvePlayableHLSPlaylist(
                    url: variant.url,
                    headers: headers,
                    preferredQuality: preferredQuality,
                    depth: depth + 1
                ) {
                    let bwKbps = resolved.bandwidthKbps ?? (variant.bandwidth >= 32_000 ? variant.bandwidth / 1000 : nil)
                    return (resolved.url, bwKbps)
                }
            }
            return nil
        }

        guard let segURL = firstSegmentURL else { return nil }
        let segPlayable = await probePlayableByte(url: segURL, headers: headers)
        return segPlayable ? (url, nil) : nil
    }

    private func parseHLSBandwidth(from streamInfLine: String) -> Int {
        guard let rx = Self.hlsBandwidthRegex,
              let match = rx.firstMatch(in: streamInfLine, range: NSRange(streamInfLine.startIndex..., in: streamInfLine)),
              let range = Range(match.range(at: 1), in: streamInfLine),
              let bw = Int(streamInfLine[range]) else {
            return 0
        }
        return bw
    }

    func relatedTracks(trackID: String) async throws -> [RemoteTrack] {
        try await relatedPlayableTracks(trackID: trackID, limit: 20)
    }

    func relatedPlayableTracks(trackID: String, limit: Int = 25) async throws -> [RemoteTrack] {
        let safeTrackID = encodedPathSegment(trackID)
        let data = try await apiGet(
            path: "/tracks/\(safeTrackID)/related",
            queryItems: [URLQueryItem(name: "limit", value: "\(limit)")]
        )
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let collection = json["collection"] as? [[String: Any]] else {
            return []
        }
        return collection
            .compactMap { parseCandidateJSON($0) }
            .filter { !$0.isSnippedOrPreview && $0.hasCompatibleNonOpusFormat && $0.policy != "BLOCK" }
            .map(\.track)
    }

    private func expandShortURLIfNeeded(_ url: URL) async throws -> URL {
        guard let host = url.host?.lowercased(), host == "on.soundcloud.com" || host == "snd.sc" else {
            return url
        }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        let (_, response) = try await URLSession.shared.data(for: req)
        return response.url ?? url
    }

    private func parseCandidateJSON(_ json: [String: Any]) -> SoundCloudSearchCandidate? {
        guard let track = parseTrackJSON(json) else { return nil }
        let policy = ((json["policy"] as? String) ?? "").uppercased()
        let transcodings = ((json["media"] as? [String: Any])?["transcodings"] as? [[String: Any]]) ?? []
        let allSnipped = !transcodings.isEmpty && transcodings.allSatisfy { ($0["snipped"] as? Bool) == true }
        let explicitSnipped = (json["snipped"] as? Bool) == true
        let isPreview = (policy == "SNIP") || allSnipped || explicitSnipped

        let hasCompatible: Bool
        if transcodings.isEmpty {
            hasCompatible = true
        } else {
            hasCompatible = transcodings.contains { t in
                if (t["snipped"] as? Bool) == true { return false }
                let format = t["format"] as? [String: Any]
                let proto = ((format?["protocol"] as? String) ?? "").lowercased()
                if proto.contains("encrypted") {
                    return false
                }
                let mime = ((format?["mime_type"] as? String) ?? "").lowercased()
                let preset = ((t["preset"] as? String) ?? "").lowercased()
                if mime.contains("opus") || mime.contains("ogg") || preset.contains("opus") {
                    return false
                }
                return mime.contains("mp4") || mime.contains("aac") || preset.contains("aac")
                    || mime.contains("mpeg") || preset.contains("mp3")
                    || mime.contains("mpegurl") || preset.contains("abr")
            }
        }

        let hasHighQualityAAC = transcodings.contains { t in
            if (t["snipped"] as? Bool) == true { return false }
            let format = t["format"] as? [String: Any]
            let proto = ((format?["protocol"] as? String) ?? "").lowercased()
            if proto.contains("encrypted") { return false }
            let mime = ((format?["mime_type"] as? String) ?? "").lowercased()
            let preset = ((t["preset"] as? String) ?? "").lowercased()
            let quality = ((t["quality"] as? String) ?? "").lowercased()
            let isAAC = mime.contains("mp4") || mime.contains("aac") || preset.contains("aac")
            guard isAAC else { return false }
            return preset.contains("aac_256") || preset.contains("aac_160") || quality == "hq"
        }

        return SoundCloudSearchCandidate(
            track: track,
            isSnippedOrPreview: isPreview,
            hasCompatibleNonOpusFormat: hasCompatible,
            hasHighQualityAAC: hasHighQualityAAC,
            policy: policy
        )
    }

    func searchUsers(query: String, limit: Int = 8) async throws -> [SoundCloudUserProfile] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let data = try await apiGet(
            path: "/search/users",
            queryItems: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: "\(limit)")
            ]
        )
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let collection = json["collection"] as? [[String: Any]] else {
            return []
        }
        return collection.compactMap { u in
            guard let uid = parseID(u["id"]),
                  let username = u["username"] as? String,
                  !username.isEmpty else { return nil }
            let permalink = (u["permalink"] as? String) ?? ""
            let rawAvatar = u["avatar_url"] as? String
            let avatarURL: URL?
            if let rawAvatar = rawAvatar, !rawAvatar.isEmpty, !rawAvatar.contains("default_avatar") {
                avatarURL = parseArtworkURL(rawAvatar)
            } else {
                avatarURL = nil
            }
            let followers = (u["followers_count"] as? Int) ?? 0
            let tracks = (u["track_count"] as? Int) ?? 0
            let verified = (u["verified"] as? Bool) ?? false
            return SoundCloudUserProfile(
                id: uid,
                username: username,
                permalink: permalink,
                avatarURL: avatarURL,
                followersCount: followers,
                trackCount: tracks,
                verified: verified
            )
        }
    }

    private func parseTrackJSON(_ json: [String: Any]) -> RemoteTrack? {
        guard let tid = parseID(json["id"]) else { return nil }
        guard let title = json["title"] as? String, !title.isEmpty else { return nil }

        let user = json["user"] as? [String: Any]
        let artist = (user?["username"] as? String) ?? "SoundCloud Artist"
        let pubMeta = json["publisher_metadata"] as? [String: Any]
        let publisherArtist = (pubMeta?["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawUserAvatar = user?["avatar_url"] as? String
        let uploaderAvatarURL: URL? = {
            guard let raw = rawUserAvatar, !raw.isEmpty, !raw.contains("default_avatar") else { return nil }
            return parseArtworkURL(raw)
        }()
        let uploaderUserID = parseID(user?["id"])
        let uploaderVerified = (user?["verified"] as? Bool) ?? false

        let durationMs = (json["duration"] as? Double) ?? Double((json["duration"] as? Int) ?? 0)
        let genre = (json["genre"] as? String) ?? ""
        let tagList = (json["tag_list"] as? String) ?? ""
        let permalink = (json["permalink_url"] as? String).flatMap { URL(string: $0) }
        let fallbackAvatar = (rawUserAvatar?.contains("default_avatar") == false) ? rawUserAvatar : nil
        let rawArt = (json["artwork_url"] as? String) ?? fallbackAvatar
        let artworkURL = parseArtworkURL(rawArt)

        return RemoteTrack(
            sourceID: id,
            remoteID: tid,
            title: title,
            artist: artist,
            album: "",
            duration: durationMs / 1000.0,
            genre: genre,
            tags: tagList,
            remoteURL: permalink,
            artworkURL: artworkURL,
            publisherArtist: publisherArtist,
            uploaderAvatarURL: uploaderAvatarURL,
            uploaderUserID: uploaderUserID,
            uploaderVerified: uploaderVerified
        )
    }

    private func parseArtworkURL(_ raw: String?) -> URL? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let highRes = raw
            .replacingOccurrences(of: "-large.", with: "-t500x500.")
            .replacingOccurrences(of: "-large?", with: "-t500x500?")
        return URL(string: highRes)
    }
}
