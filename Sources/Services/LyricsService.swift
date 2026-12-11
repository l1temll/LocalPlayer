import Foundation

struct LyricsSearchCandidate: Identifiable, Sendable {
    let id: String
    let source: LyricsSource
    let title: String
    let artist: String
    let durationSec: Double?
    let isSynced: Bool
    let previewText: String
    let preloadedLyrics: TrackLyrics?
    let geniusURL: URL?
}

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
    private let minMatchScore = 0.55

    private let genericArtistNames: Set<String> = [
        "", "unknown", "unknown artist", "неизвестный исполнитель",
        "soundcloud", "soundcloud artist", "youtube", "various artists"
    ]

    private init() {}

    func cleanedQuerySuggestion(for track: Track) -> String {
        let extracted = extractCleanTitleAndArtist(for: track)
        return [extracted.artist, extracted.title]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    func loadLyrics(
        for track: Track,
        preferredSource: LyricsSource? = nil,
        customQuery: String? = nil,
        forceRefresh: Bool = false
    ) async -> TrackLyrics? {
        let cacheMem = memoryCache
        return await Task.detached(priority: .utility) { [self] () -> TrackLyrics? in
            if !forceRefresh && customQuery == nil {
                if let mem = await cacheMem.get(track.id, preferredSource: preferredSource) {
                    return mem
                }
                if let stored = DatabaseManager.shared.fetchLyrics(trackID: track.id) {
                    let src = LyricsSource(rawValue: stored.source) ?? .lrclib
                    let hasSynced = !(stored.lrcText ?? "").isEmpty
                    if preferredSource == nil && !hasSynced && src == .genius {
                        // Try upgrading unsynced Genius cache to synced LRCLIB once, keeping Genius fallback
                    } else if preferredSource == nil || preferredSource == src {
                        let parsed = self.buildTrackLyrics(
                            trackID: track.id,
                            source: src,
                            plainText: stored.plainText,
                            lrcText: stored.lrcText
                        )
                        if !parsed.lines.isEmpty {
                            await cacheMem.set(parsed)
                            return parsed
                        }
                    }
                }
            }

            let extracted = self.extractCleanTitleAndArtist(for: track)
            let query = customQuery?.trimmingCharacters(in: .whitespacesAndNewlines)

            let fetched: TrackLyrics?
            if let source = preferredSource {
                switch source {
                case .lrclib:
                    fetched = await self.fetchBestFromLRCLIB(
                        track: track,
                        title: extracted.title,
                        artist: extracted.artist,
                        parsedFromTitle: extracted.parsedFromTitle,
                        customQuery: query
                    )
                case .genius:
                    fetched = await self.fetchBestFromGenius(
                        track: track,
                        title: extracted.title,
                        artist: extracted.artist,
                        customQuery: query
                    )
                }
            } else {
                if let lrc = await self.fetchBestFromLRCLIB(
                    track: track,
                    title: extracted.title,
                    artist: extracted.artist,
                    parsedFromTitle: extracted.parsedFromTitle,
                    customQuery: query
                ) {
                    fetched = lrc
                } else if customQuery == nil,
                          let stored = DatabaseManager.shared.fetchLyrics(trackID: track.id),
                          !stored.plainText.isEmpty {
                    let src = LyricsSource(rawValue: stored.source) ?? .genius
                    let cachedParsed = self.buildTrackLyrics(
                        trackID: track.id,
                        source: src,
                        plainText: stored.plainText,
                        lrcText: stored.lrcText
                    )
                    await cacheMem.set(cachedParsed)
                    return cachedParsed
                } else {
                    fetched = await self.fetchBestFromGenius(
                        track: track,
                        title: extracted.title,
                        artist: extracted.artist,
                        customQuery: query
                    )
                }
            }

            if let lyrics = fetched, !lyrics.lines.isEmpty {
                await cacheMem.set(lyrics)
                DatabaseManager.shared.saveLyrics(
                    trackID: track.id,
                    source: lyrics.source.rawValue,
                    plainText: lyrics.plainText,
                    lrcText: lyrics.lrcText
                )
                return lyrics
            }
            return nil
        }.value
    }

    // MARK: - Manual Candidate Search & Save

    func searchManualCandidates(query: String, track: Track) async -> [LyricsSearchCandidate] {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }

        return await Task.detached(priority: .utility) { [self] () -> [LyricsSearchCandidate] in
            async let lrcTask = self.searchLRCLIBRaw(query: cleaned, trackID: track.id)
            async let geniusTask = self.searchGeniusRaw(query: cleaned)

            let lrcCandidates = await lrcTask
            let geniusCandidates = await geniusTask

            var merged: [LyricsSearchCandidate] = []
            // Prefer synced LRCLIB first, then Genius, then plain LRCLIB, capped to top 5
            let syncedLRC = lrcCandidates.filter(\.isSynced)
            let plainLRC = lrcCandidates.filter { !$0.isSynced }

            merged.append(contentsOf: syncedLRC.prefix(3))
            merged.append(contentsOf: geniusCandidates.prefix(3))
            merged.append(contentsOf: plainLRC.prefix(2))

            var seenKeys = Set<String>()
            var unique: [LyricsSearchCandidate] = []
            for item in merged {
                let key = "\(item.source.rawValue)|\(item.artist.lowercased())|\(item.title.lowercased())"
                if seenKeys.insert(key).inserted {
                    unique.append(item)
                }
                if unique.count >= 5 { break }
            }
            return unique
        }.value
    }

    func resolveAndSaveCandidate(_ candidate: LyricsSearchCandidate, for trackID: String) async -> TrackLyrics? {
        let cacheMem = memoryCache
        return await Task.detached(priority: .utility) { [self] () -> TrackLyrics? in
            let resolved: TrackLyrics?
            if let preloaded = candidate.preloadedLyrics {
                resolved = TrackLyrics(
                    trackID: trackID,
                    source: preloaded.source,
                    plainText: preloaded.plainText,
                    lrcText: preloaded.lrcText,
                    lines: preloaded.lines
                )
            } else if let url = candidate.geniusURL,
                      let text = await self.scrapeGeniusLyricsHTML(url: url),
                      !text.isEmpty {
                let built = self.buildTrackLyrics(trackID: trackID, source: .genius, plainText: text, lrcText: nil)
                resolved = built.lines.isEmpty ? nil : built
            } else {
                resolved = nil
            }

            if let lyrics = resolved, !lyrics.lines.isEmpty {
                await cacheMem.set(lyrics)
                DatabaseManager.shared.saveLyrics(
                    trackID: trackID,
                    source: lyrics.source.rawValue,
                    plainText: lyrics.plainText,
                    lrcText: lyrics.lrcText
                )
                return lyrics
            }
            return nil
        }.value
    }

    // MARK: - LRCLIB

    private func fetchBestFromLRCLIB(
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
               let candScore = scoreLRCLIBRecord(dict, targetTitle: title, targetArtist: artist, targetDuration: track.duration),
               candScore >= minMatchScore,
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

        var bestSynced: (lyrics: TrackLyrics, score: Double)?
        var bestPlain: (lyrics: TrackLyrics, score: Double)?

        for q in searchQueries {
            var searchComps = URLComponents(string: "https://lrclib.net/api/search")
            searchComps?.queryItems = [URLQueryItem(name: "q", value: q)]
            guard let searchURL = searchComps?.url,
                  let list = await requestJSONArray(url: searchURL),
                  !list.isEmpty else {
                continue
            }

            for item in list {
                guard let score = scoreLRCLIBRecord(item, targetTitle: title, targetArtist: artist, targetDuration: track.duration),
                      score >= minMatchScore,
                      let parsed = parseLRCLIBRecord(item, trackID: track.id) else {
                    continue
                }
                if parsed.isSynced {
                    if bestSynced == nil || score > bestSynced!.score {
                        bestSynced = (parsed, score)
                    }
                } else if bestPlain == nil || score > bestPlain!.score {
                    bestPlain = (parsed, score)
                }
            }

            if bestSynced != nil { break }
        }

        return bestSynced?.lyrics ?? bestPlain?.lyrics
    }

    private func searchLRCLIBRaw(query: String, trackID: String) async -> [LyricsSearchCandidate] {
        var comps = URLComponents(string: "https://lrclib.net/api/search")
        comps?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps?.url, let list = await requestJSONArray(url: url) else { return [] }

        var results: [LyricsSearchCandidate] = []
        for (idx, item) in list.prefix(8).enumerated() {
            guard let parsed = parseLRCLIBRecord(item, trackID: trackID) else { continue }
            let tName = (item["trackName"] as? String) ?? (item["name"] as? String) ?? "Без названия"
            let aName = (item["artistName"] as? String) ?? ""
            let dur = item["duration"] as? Double
            let preview = parsed.lines.prefix(3).map(\.text).joined(separator: "\n")
            results.append(LyricsSearchCandidate(
                id: "lrc_\(idx)_\(item["id"] ?? idx)",
                source: .lrclib,
                title: tName,
                artist: aName,
                durationSec: dur,
                isSynced: parsed.isSynced,
                previewText: preview,
                preloadedLyrics: parsed,
                geniusURL: nil
            ))
        }
        return results
    }

    private func scoreLRCLIBRecord(
        _ dict: [String: Any],
        targetTitle: String,
        targetArtist: String,
        targetDuration: Double
    ) -> Double? {
        if (dict["instrumental"] as? Bool) == true { return nil }
        let candTitle = (dict["trackName"] as? String) ?? (dict["name"] as? String) ?? ""
        let candArtist = (dict["artistName"] as? String) ?? ""
        let candDur = (dict["duration"] as? Double) ?? Double((dict["duration"] as? Int) ?? 0)

        if targetDuration > 15 && candDur > 15 && abs(candDur - targetDuration) > 30 {
            return nil
        }

        var score = matchScore(
            candidateTitle: candTitle,
            candidateArtist: candArtist,
            targetTitle: targetTitle,
            targetArtist: targetArtist
        ) ?? -10.0

        guard score > 0 else { return nil }

        if targetDuration > 15 && candDur > 15 {
            let diff = abs(candDur - targetDuration)
            if diff <= 5 { score += 0.30 }
            else if diff <= 15 { score += 0.18 }
        }

        let isSynced = !((dict["syncedLyrics"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isSynced { score += 0.05 }
        return score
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

    private func fetchBestFromGenius(track: Track, title: String, artist: String, customQuery: String?) async -> TrackLyrics? {
        let q = (customQuery?.isEmpty == false ? customQuery! : "\(artist) \(title)")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }

        let candidates = await searchGeniusRaw(query: q)
        var scoredURLs: [(url: URL, score: Double)] = []
        for cand in candidates {
            if let s = matchScore(
                candidateTitle: cand.title,
                candidateArtist: cand.artist,
                targetTitle: title,
                targetArtist: artist
            ), s >= minMatchScore, let url = cand.geniusURL {
                scoredURLs.append((url, s))
            }
        }
        scoredURLs.sort { $0.score > $1.score }

        for entry in scoredURLs.prefix(3) {
            if let text = await scrapeGeniusLyricsHTML(url: entry.url), !text.isEmpty {
                let built = buildTrackLyrics(trackID: track.id, source: .genius, plainText: text, lrcText: nil)
                if !built.lines.isEmpty {
                    return built
                }
            }
        }
        return nil
    }

    private func searchGeniusRaw(query: String) async -> [LyricsSearchCandidate] {
        var comps = URLComponents(string: "https://genius.com/api/search/multi")
        comps?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let searchURL = comps?.url,
              let json = await requestJSONObject(url: searchURL),
              let response = json["response"] as? [String: Any],
              let sections = response["sections"] as? [[String: Any]] else {
            return []
        }

        var results: [LyricsSearchCandidate] = []
        var seenURLs = Set<String>()
        for section in sections {
            let type = (section["type"] as? String) ?? ""
            guard type == "song" || type == "top_hit" else { continue }
            let hits = (section["hits"] as? [[String: Any]]) ?? []
            for hit in hits {
                if let result = hit["result"] as? [String: Any],
                   let hitType = hit["type"] as? String ?? (type == "song" ? "song" : nil),
                   hitType == "song",
                   let urlStr = result["url"] as? String,
                   seenURLs.insert(urlStr).inserted,
                   let pageURL = URL(string: urlStr) {
                    let gTitle = (result["title"] as? String) ?? (result["full_title"] as? String) ?? ""
                    let gArtist = (result["artist_names"] as? String)
                        ?? ((result["primary_artist"] as? [String: Any])?["name"] as? String)
                        ?? ""
                    results.append(LyricsSearchCandidate(
                        id: "genius_\(urlStr)",
                        source: .genius,
                        title: gTitle,
                        artist: gArtist,
                        durationSec: nil,
                        isSynced: false,
                        previewText: "Нажмите, чтобы загрузить текст с Genius",
                        preloadedLyrics: nil,
                        geniusURL: pageURL
                    ))
                }
            }
        }
        return results
    }

    // MARK: - Strict Metadata Cleanup & Match Scoring

    private func extractCleanTitleAndArtist(for track: Track) -> (title: String, artist: String, parsedFromTitle: (artist: String, title: String)?) {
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

        if genericArtistNames.contains(cleanArtist.lowercased()), let split = parsedFromTitle {
            cleanArtist = cleanArtistText(split.artist)
            cleanTitle = cleanMetadataText(split.title)
        }
        return (cleanTitle, cleanArtist, parsedFromTitle)
    }

    private func matchScore(
        candidateTitle: String,
        candidateArtist: String,
        targetTitle: String,
        targetArtist: String
    ) -> Double? {
        let cleanTargetTitle = normalize(cleanMetadataText(targetTitle))
        let targetTokens = Set(tokenize(cleanTargetTitle))
        guard !targetTokens.isEmpty else { return nil }

        let cleanCandTitle = normalize(cleanMetadataText(candidateTitle))
        let candTokens = Set(tokenize(cleanCandTitle))
        guard !candTokens.isEmpty else { return nil }

        let targetTranslit = Set(tokenize(transliterateCyrillicToLatin(cleanTargetTitle)))
        let candTranslit = Set(tokenize(transliterateCyrillicToLatin(cleanCandTitle)))

        let rawHits = targetTokens.intersection(candTokens).count
        let rawRecall = Double(rawHits) / Double(targetTokens.count)

        let trHits = targetTranslit.intersection(candTranslit).count
        let trRecall = targetTranslit.isEmpty ? 0.0 : Double(trHits) / Double(targetTranslit.count)

        let titleRecall = max(rawRecall, trRecall)
        // Minimum 60% title keyword match required
        guard titleRecall >= 0.60 else { return nil }

        let unionCount = targetTokens.union(candTokens).count
        let jaccard = Double(rawHits) / Double(max(unionCount, 1))
        var score = titleRecall * 0.40 + jaccard * 0.20

        if cleanCandTitle == cleanTargetTitle || transliterateCyrillicToLatin(cleanCandTitle) == transliterateCyrillicToLatin(cleanTargetTitle) {
            score += 0.14
        }

        let cleanTargetArtist = normalize(cleanArtistText(targetArtist))
        if !genericArtistNames.contains(cleanTargetArtist) {
            let candArtistNorm = normalize(cleanArtistText(candidateArtist))
            let targetArtTr = transliterateCyrillicToLatin(cleanTargetArtist)
            let candArtTr = transliterateCyrillicToLatin(candArtistNorm)
            let candTitleTr = transliterateCyrillicToLatin(cleanCandTitle)

            let targetArtTokens = Set(tokenize(cleanTargetArtist))
            let targetArtTrTokens = Set(tokenize(targetArtTr))
            let candPoolTokens = Set(tokenize(candArtistNorm + " " + cleanCandTitle))
            let candPoolTrTokens = Set(tokenize(candArtTr + " " + candTitleTr))

            let exactArtist = (candArtistNorm == cleanTargetArtist || candArtTr == targetArtTr)
            let containsArtist = (cleanTargetArtist.count >= 3 && (candArtistNorm.contains(cleanTargetArtist) || cleanCandTitle.contains(cleanTargetArtist)))
                || (targetArtTr.count >= 3 && (candArtTr.contains(targetArtTr) || candTitleTr.contains(targetArtTr)))
            let tokOverlap = targetArtTokens.isEmpty ? 0.0 : Double(targetArtTokens.intersection(candPoolTokens).count) / Double(targetArtTokens.count)
            let tokTrOverlap = targetArtTrTokens.isEmpty ? 0.0 : Double(targetArtTrTokens.intersection(candPoolTrTokens).count) / Double(targetArtTrTokens.count)
            let bestArtistOverlap = max(tokOverlap, tokTrOverlap)

            if exactArtist {
                score += 0.35
            } else if containsArtist {
                score += 0.28
            } else if bestArtistOverlap >= 0.5 {
                score += 0.22 * bestArtistOverlap
            } else {
                // Heavy foreign-artist penalty
                score -= 0.65
            }
        }

        return score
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
            #"\[(?:feat|ft|prod|with|lyrics?|official[^]]*)\.?[^\]]*\]"#,
            #"\((?:official\s*(?:audio|video|music\s*video|lyric\s*video)|lyrics?|explicit|remastered[^)]*|slowed[^)]*|reverb[^)]*|sped\s*up[^)]*|speed\s*up[^)]*)\)"#,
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

    private func normalize(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tokenize(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private func transliterateCyrillicToLatin(_ text: String) -> String {
        let map: [Character: String] = [
            "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo",
            "ж": "zh", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m",
            "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
            "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch",
            "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya"
        ]
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text.lowercased() {
            if let rep = map[ch] {
                out.append(contentsOf: rep)
            } else {
                out.append(ch)
            }
        }
        return out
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
