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
}

struct SpotifyImportResult: Sendable {
    let playlist: RemotePlaylist
    let totalCount: Int
    let matchedCount: Int
}

final class SpotifyImportService: Sendable {
    static let shared = SpotifyImportService()

    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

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
        let stub = try await fetchSpotifyMetadata(from: rawInput)
        let total = stub.tracks.count
        guard total > 0 else {
            throw ProviderError.parseFailed("В плейлисте Spotify не найдено треков. Убедись, что он открытый (Public).")
        }

        await MainActor.run {
            onProgress(0, total, "Найдено \(total) треков в «\(stub.title)». Ищем лучшие совпадения...")
        }

        var indexedResults = Array<RemoteTrack?>(repeating: nil, count: total)
        var completed = 0
        let batchSize = 4

        var start = 0
        while start < total {
            try Task.checkCancellation()
            let end = min(start + batchSize, total)
            let slice = Array(start..<end)

            await withTaskGroup(of: (Int, RemoteTrack?).self) { group in
                for idx in slice {
                    let item = stub.tracks[idx]
                    group.addTask {
                        let matched = await self.findBestMatch(for: item, source: preferredSource)
                        return (idx, matched)
                    }
                }
                for await (idx, track) in group {
                    indexedResults[idx] = track
                    completed += 1
                    let snapshot = completed
                    onProgress(snapshot, total, "Подбор треков: \(snapshot) из \(total)...")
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
        return SpotifyImportResult(playlist: playlist, totalCount: total, matchedCount: matchedTracks.count)
    }

    // MARK: - Spotify Embed Metadata Extraction

    func fetchSpotifyMetadata(from rawInput: String) async throws -> SpotifyPlaylistStub {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedURL = try normalizeSpotifyURIOrURL(trimmed)
        let expandedURL = try await expandShortLinkIfNeeded(normalizedURL)

        guard let (entityType, entityID) = extractTypeAndID(from: expandedURL) else {
            throw ProviderError.invalidURL
        }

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

        let rawTitle = (entity["name"] as? String) ?? (entity["title"] as? String) ?? "Spotify Плейлист"
        let coverArt = extractCoverArtURL(from: entity)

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

        return SpotifyPlaylistStub(
            title: rawTitle,
            sourceURL: expandedURL,
            artworkURL: coverArt,
            tracks: stubs
        )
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

    // MARK: - Smart Multi-Source Track Matching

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
        case .youtube:
            if let page = try? await ProviderRegistry.shared.youtubeMusic.searchPage(query: query, cursor: nil) {
                candidates = Array(page.tracks.prefix(15))
            }
        case .auto:
            async let scTask = try? ProviderRegistry.shared.soundCloud.searchPage(query: query, cursor: nil)
            async let ytTask = try? ProviderRegistry.shared.youtubeMusic.searchPage(query: query, cursor: nil)
            let sc = Array((await scTask)?.tracks.prefix(12) ?? [])
            let yt = Array((await ytTask)?.tracks.prefix(12) ?? [])
            candidates = sc + yt
        }

        // Fallback query without artist if primary query yielded nothing
        if candidates.isEmpty && !primaryArtist.isEmpty && !cleanedTitle.isEmpty {
            if source != .youtube,
               let page = try? await ProviderRegistry.shared.soundCloud.searchPage(query: cleanedTitle, cursor: nil) {
                candidates.append(contentsOf: page.tracks.prefix(10))
            }
            if source != .soundcloud,
               let page = try? await ProviderRegistry.shared.youtubeMusic.searchPage(query: cleanedTitle, cursor: nil) {
                candidates.append(contentsOf: page.tracks.prefix(10))
            }
        }

        guard !candidates.isEmpty else { return nil }

        let scored = candidates
            .map { (track: $0, score: matchScore(candidate: $0, stub: stub, cleanStubTitle: cleanedTitle, primaryArtist: primaryArtist)) }
            .sorted { $0.score > $1.score }

        guard let best = scored.first, best.score > 0.05 else {
            return scored.first?.track
        }
        return best.track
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

        // 1. Title similarity (0.0 ... 0.45)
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

        // 2. Artist similarity (0.0 ... 0.30)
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

        // 3. Duration closeness (-0.65 ... +0.35)
        if stub.durationSec > 10 && candidate.duration > 0 {
            if candidate.duration < 36 && stub.durationSec >= 55 {
                // Likely 30s Go+ snippet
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

        // 4. Anti-edit / remix / slowed noise penalty (-0.60)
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

        // 5. Gentle SoundCloud preference on ties (higher AAC-160 availability)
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
