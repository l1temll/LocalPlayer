import Foundation

actor LyricsMemoryCache {
    private var cache: [String: TrackLyrics] = [:]

    func get(_ trackID: String, preferredSource: LyricsSource?) -> TrackLyrics? {
        guard let item = cache[trackID] else { return nil }
        if let pref = preferredSource, item.source != pref { return nil }
        return item
    }

    func set(_ lyrics: TrackLyrics) {
        cache[lyrics.trackID] = lyrics
    }

    func remove(_ trackID: String) {
        cache.removeValue(forKey: trackID)
    }
}

final class LyricsService: Sendable {
    static let shared = LyricsService()

    private let memoryCache = LyricsMemoryCache()
    private let userAgent = "lplay/2.0 (https://github.com/l1temll/LocalPlayer)"

    private init() {}

    func loadLyrics(
        for track: Track,
        preferredSource: LyricsSource? = nil,
        customQuery: String? = nil,
        forceRefresh: Bool = false
    ) async -> TrackLyrics? {
        if !forceRefresh && customQuery == nil {
            if let mem = await memoryCache.get(track.id, preferredSource: preferredSource) {
                return mem
            }
            if let stored = DatabaseManager.shared.fetchLyrics(trackID: track.id) {
                let src = LyricsSource(rawValue: stored.source) ?? .lrclib
                let hasSynced = !(stored.lrcText ?? "").isEmpty
                // Upgrade cached unsynced Genius text once if user wants default synced lookup
                if preferredSource == nil && !hasSynced && src == .genius {
                    // fall through to check LRCLIB below, keeping stored as fallback
                } else if preferredSource == nil || preferredSource == src {
                    let parsed = buildTrackLyrics(
                        trackID: track.id,
                        source: src,
                        plainText: stored.plainText,
                        lrcText: stored.lrcText
                    )
                    if !parsed.lines.isEmpty {
                        await memoryCache.set(parsed)
                        return parsed
                    }
                }
            }
        }

        var cleanTitle = cleanMetadataText(track.title)
        var cleanArtist = cleanArtistText(track.artist)
        var parsedFromTitle: (artist: String, title: String)?
        for sep in [" — ", " – ", " - "] {
            if let r = cleanTitle.range(of: sep) {
                let left = String(cleanTitle[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(cleanTitle[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    parsedFromTitle = (left, right)
                    break
                }
            }
        }
        if cleanArtist.isEmpty || cleanArtist.lowercased() == "youtube" || cleanArtist.lowercased() == "soundcloud" {
            if let split = parsedFromTitle {
                cleanArtist = split.artist
                cleanTitle = split.title
            }
        }
        let query = customQuery?.trimmingCharacters(in: .whitespacesAndNewlines)

        let fetched: TrackLyrics?
        if let source = preferredSource {
            switch source {
            case .lrclib:
                fetched = await fetchFromLRCLIB(track: track, title: cleanTitle, artist: cleanArtist, parsedFromTitle: parsedFromTitle, customQuery: query)
            case .genius:
                fetched = await fetchFromGenius(track: track, title: cleanTitle, artist: cleanArtist, customQuery: query)
            }
        } else {
            if let lrc = await fetchFromLRCLIB(track: track, title: cleanTitle, artist: cleanArtist, parsedFromTitle: parsedFromTitle, customQuery: query) {
                fetched = lrc
            } else if customQuery == nil,
                      let stored = DatabaseManager.shared.fetchLyrics(trackID: track.id),
                      !stored.plainText.isEmpty {
                let src = LyricsSource(rawValue: stored.source) ?? .genius
                let cachedParsed = buildTrackLyrics(trackID: track.id, source: src, plainText: stored.plainText, lrcText: stored.lrcText)
                await memoryCache.set(cachedParsed)
                return cachedParsed
            } else {
                fetched = await fetchFromGenius(track: track, title: cleanTitle, artist: cleanArtist, customQuery: query)
            }
        }

        if let lyrics = fetched, !lyrics.lines.isEmpty {
            await memoryCache.set(lyrics)
            DatabaseManager.shared.saveLyrics(
                trackID: track.id,
                source: lyrics.source.rawValue,
                plainText: lyrics.plainText,
                lrcText: lyrics.lrcText
            )
            return lyrics
        }
        return nil
    }

    // MARK: - LRCLIB

    private func fetchFromLRCLIB(
        track: Track,
        title: String,
        artist: String,
        parsedFromTitle: (artist: String, title: String)?,
        customQuery: String?
    ) async -> TrackLyrics? {
        if customQuery == nil && !title.isEmpty && !artist.isEmpty {
            var comps = URLComponents(string: "https://lrclib.net/api/get")
            var items = [
                URLQueryItem(name: "artist_name", value: artist),
                URLQueryItem(name: "track_name", value: title)
            ]
            if track.duration > 15 {
                items.append(URLQueryItem(name: "duration", value: "\(Int(track.duration.rounded()))"))
            }
            comps?.queryItems = items
            if let url = comps?.url,
               let dict = await requestJSONObject(url: url),
               let parsed = parseLRCLIBRecord(dict, trackID: track.id),
               parsed.isSynced {
                return parsed
            }
        }

        var searchQueries: [String] = []
        if let q = customQuery, !q.isEmpty {
            searchQueries.append(q)
        } else {
            let primary = "\(artist) \(title)".trimmingCharacters(in: .whitespacesAndNewlines)
            if !primary.isEmpty { searchQueries.append(primary) }
            if let split = parsedFromTitle {
                let splitQ = "\(split.artist) \(split.title)".trimmingCharacters(in: .whitespacesAndNewlines)
                if !splitQ.isEmpty && !searchQueries.contains(splitQ) { searchQueries.append(splitQ) }
                if !searchQueries.contains(split.title) { searchQueries.append(split.title) }
            }
            if !title.isEmpty && !searchQueries.contains(title) {
                searchQueries.append(title)
            }
        }

        var bestPlainFallback: TrackLyrics?
        for q in searchQueries {
            var searchComps = URLComponents(string: "https://lrclib.net/api/search")
            searchComps?.queryItems = [URLQueryItem(name: "q", value: q)]
            guard let searchURL = searchComps?.url,
                  let list = await requestJSONArray(url: searchURL),
                  !list.isEmpty else {
                continue
            }

            let sorted = list.sorted { lhs, rhs in
                let lSynced = !((lhs["syncedLyrics"] as? String) ?? "").isEmpty
                let rSynced = !((rhs["syncedLyrics"] as? String) ?? "").isEmpty
                if lSynced != rSynced { return lSynced }
                let lDur = lhs["duration"] as? Double ?? 0
                let rDur = rhs["duration"] as? Double ?? 0
                if track.duration > 15 {
                    return abs(lDur - track.duration) < abs(rDur - track.duration)
                }
                return false
            }

            for item in sorted {
                if let parsed = parseLRCLIBRecord(item, trackID: track.id) {
                    if parsed.isSynced {
                        return parsed
                    }
                    if bestPlainFallback == nil {
                        bestPlainFallback = parsed
                    }
                }
            }
        }
        return bestPlainFallback
    }

    private func parseLRCLIBRecord(_ dict: [String: Any], trackID: String) -> TrackLyrics? {
        if (dict["instrumental"] as? Bool) == true { return nil }
        let synced = (dict["syncedLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = (dict["plainLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard (synced != nil && !synced!.isEmpty) || !plain.isEmpty else { return nil }
        let built = buildTrackLyrics(trackID: trackID, source: .lrclib, plainText: plain, lrcText: synced)
        return built.lines.isEmpty ? nil : built
    }

    // MARK: - Genius

    private func fetchFromGenius(track: Track, title: String, artist: String, customQuery: String?) async -> TrackLyrics? {
        let q = (customQuery?.isEmpty == false ? customQuery! : "\(artist) \(title)")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }

        var comps = URLComponents(string: "https://genius.com/api/search/multi")
        comps?.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let searchURL = comps?.url,
              let json = await requestJSONObject(url: searchURL),
              let response = json["response"] as? [String: Any],
              let sections = response["sections"] as? [[String: Any]] else {
            return nil
        }

        var candidateURLs: [URL] = []
        for section in sections {
            let type = (section["type"] as? String) ?? ""
            guard type == "song" || type == "top_hit" else { continue }
            let hits = (section["hits"] as? [[String: Any]]) ?? []
            for hit in hits {
                if let result = hit["result"] as? [String: Any],
                   let hitType = hit["type"] as? String ?? (type == "song" ? "song" : nil),
                   hitType == "song",
                   let urlStr = result["url"] as? String,
                   let pageURL = URL(string: urlStr),
                   !candidateURLs.contains(pageURL) {
                    candidateURLs.append(pageURL)
                }
            }
        }

        for pageURL in candidateURLs.prefix(3) {
            if let text = await scrapeGeniusLyricsHTML(url: pageURL), !text.isEmpty {
                let built = buildTrackLyrics(trackID: track.id, source: .genius, plainText: text, lrcText: nil)
                if !built.lines.isEmpty {
                    return built
                }
            }
        }
        return nil
    }

    private func scrapeGeniusLyricsHTML(url: URL) async -> String? {
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }

        let containers = extractGeniusLyricsContainers(from: html)
        guard !containers.isEmpty else { return nil }

        let cleanedBlocks = containers.map { rawHTML -> String in
            var s = rawHTML
            // Strip Genius header bars inside data-lyrics-container if present
            s = s.replacingOccurrences(of: #"<div[^>]*data-exclude-from-selection="true"[^>]*>.*?</div>"#, with: "", options: .regularExpression)
            s = s.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
            s = s.replacingOccurrences(of: #"</p>|</div>"#, with: "\n", options: .regularExpression)
            s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            return decodeHTMLEntities(s)
        }

        let joined = cleanedBlocks.joined(separator: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return joined.isEmpty ? nil : joined
    }

    private func extractGeniusLyricsContainers(from html: String) -> [String] {
        var blocks: [String] = []
        var searchStart = html.startIndex
        let marker = "data-lyrics-container=\"true\""

        while let markerRange = html.range(of: marker, range: searchStart..<html.endIndex) {
            guard let openTagStart = html[..<markerRange.lowerBound].lastIndex(of: "<"),
                  let openTagEnd = html[markerRange.upperBound...].firstIndex(of: ">") else {
                searchStart = markerRange.upperBound
                continue
            }

            let contentStart = html.index(after: openTagEnd)
            var cursor = contentStart
            var depth = 1

            while depth > 0 && cursor < html.endIndex {
                guard let nextOpen = html.range(of: "<div", options: .caseInsensitive, range: cursor..<html.endIndex),
                      let nextClose = html.range(of: "</div>", options: .caseInsensitive, range: cursor..<html.endIndex) else {
                    if let closeOnly = html.range(of: "</div>", options: .caseInsensitive, range: cursor..<html.endIndex) {
                        depth -= 1
                        cursor = closeOnly.upperBound
                        if depth == 0 {
                            blocks.append(String(html[contentStart..<closeOnly.lowerBound]))
                        }
                    } else {
                        break
                    }
                    continue
                }

                if nextOpen.lowerBound < nextClose.lowerBound {
                    depth += 1
                    cursor = nextOpen.upperBound
                } else {
                    depth -= 1
                    cursor = nextClose.upperBound
                    if depth == 0 {
                        blocks.append(String(html[contentStart..<nextClose.lowerBound]))
                    }
                }
            }
            searchStart = max(cursor, html.index(after: openTagStart))
        }
        return blocks
    }

    // MARK: - Parsers & Cleanup

    func buildTrackLyrics(trackID: String, source: LyricsSource, plainText: String, lrcText: String?) -> TrackLyrics {
        let lines: [LyricLine]
        if let lrc = lrcText, !lrc.isEmpty {
            let parsed = parseLRC(lrc)
            lines = parsed.isEmpty ? parsePlain(plainText) : parsed
        } else {
            lines = parsePlain(plainText)
        }
        let resolvedPlain = plainText.isEmpty ? lines.map(\.text).joined(separator: "\n") : plainText
        return TrackLyrics(trackID: trackID, source: source, plainText: resolvedPlain, lrcText: lrcText, lines: lines)
    }

    private func parseLRC(_ lrc: String) -> [LyricLine] {
        let pattern = #"\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var timed: [(Double, String)] = []
        for rawLine in lrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let nsRange = NSRange(line.startIndex..., in: line)
            let matches = regex.matches(in: line, range: nsRange)
            guard !matches.isEmpty else { continue }

            let lyricBody = regex.stringByReplacingMatches(in: line, range: nsRange, withTemplate: "")
                .trimmingCharacters(in: .whitespaces)
            guard !lyricBody.isEmpty else { continue }

            for m in matches {
                guard let minR = Range(m.range(at: 1), in: line),
                      let secR = Range(m.range(at: 2), in: line),
                      let mins = Double(line[minR]),
                      let secs = Double(line[secR]) else { continue }
                var frac = 0.0
                if m.range(at: 3).location != NSNotFound, let fR = Range(m.range(at: 3), in: line) {
                    let fStr = String(line[fR])
                    let val = Double(fStr) ?? 0
                    frac = fStr.count == 3 ? (val / 1000.0) : (fStr.count == 2 ? (val / 100.0) : (val / 10.0))
                }
                timed.append((mins * 60.0 + secs + frac, lyricBody))
            }
        }

        timed.sort { $0.0 < $1.0 }
        return timed.enumerated().map { idx, item in
            LyricLine(id: idx, timeSec: item.0, text: item.1)
        }
    }

    private func parsePlain(_ plain: String) -> [LyricLine] {
        plain.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { idx, text in
                LyricLine(id: idx, timeSec: nil, text: text)
            }
    }

    private func cleanMetadataText(_ raw: String) -> String {
        var result = raw
        let patterns = [
            #"\((?:feat|ft|prod|with)\.?[^)]*\)"#,
            #"\[(?:feat|ft|prod|with|lyrics|official[^]]*)\.?[^\]]*\]"#,
            #"\((?:official\s*(?:audio|video|music\s*video|lyric\s*video)|lyrics|explicit|remastered[^)]*|slowed[^)]*|reverb[^)]*)\)"#,
            #"\((?:www\.|[a-z0-9-]+\.(?:ru|com|net|org|me|su))[^)]*\)"#,
            #"\s*-\s*(?:remaster(?:ed)?|explicit|single version|radio edit|topic).*$"#,
            #"\s*VEVO$"#
        ]
        for p in patterns {
            if let rx = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) {
                let r = NSRange(result.startIndex..., in: result)
                result = rx.stringByReplacingMatches(in: result, range: r, withTemplate: "")
            }
        }
        return result.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func cleanArtistText(_ raw: String) -> String {
        var result = cleanMetadataText(raw)
        for sep in [", ", " & ", "; ", " x ", " X ", " feat. ", " ft. "] {
            if let range = result.range(of: sep, options: .caseInsensitive) {
                let first = String(result[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !first.isEmpty { result = first; break }
            }
        }
        return result
    }

    private func decodeHTMLEntities(_ text: String) -> String {
        var s = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        if let decRx = try? NSRegularExpression(pattern: #"&#(\d+);"#) {
            let matches = decRx.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed()
            for m in matches {
                if let rFull = Range(m.range, in: s),
                   let rNum = Range(m.range(at: 1), in: s),
                   let code = UInt32(s[rNum]),
                   let scalar = UnicodeScalar(code) {
                    s.replaceSubrange(rFull, with: String(scalar))
                }
            }
        }
        return s
    }

    private func requestJSONObject(url: URL) async -> [String: Any]? {
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 12
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    private func requestJSONArray(url: URL) async -> [[String: Any]]? {
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 12
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        return json
    }
}
