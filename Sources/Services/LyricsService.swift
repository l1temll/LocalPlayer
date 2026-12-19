import Foundation

struct LyricsCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let source: LyricsSource
    let title: String
    let artist: String
    let duration: Double?
    let isSynced: Bool
    let previewLines: [String]
    let plainText: String
    let lrcText: String?
    let score: Double
}

struct LyricsSearchHypothesis: Hashable, Sendable {
    let artist: String
    let title: String
}

actor LyricsMemoryCache {
    private var cache: [String: TrackLyrics] = [:]
    private var negativeCache: [String: Date] = [:]
    private var inFlight: [String: Task<TrackLyrics?, Never>] = [:]
    private let negativeTTL: TimeInterval = 300

    func get(_ trackID: String, preferredSource: LyricsSource?) -> TrackLyrics? {
        guard let item = cache[trackID] else { return nil }
        if let pref = preferredSource, item.source != pref { return nil }
        return item
    }

    func set(_ lyrics: TrackLyrics) {
        cache[lyrics.trackID] = lyrics
        negativeCache.removeValue(forKey: lyrics.trackID)
    }

    func remove(_ trackID: String) {
        cache.removeValue(forKey: trackID)
        negativeCache.removeValue(forKey: trackID)
    }

    func isNegativelyCached(key: String) -> Bool {
        guard let expiresAt = negativeCache[key] else { return false }
        if Date() < expiresAt { return true }
        negativeCache.removeValue(forKey: key)
        return false
    }

    func setNegative(key: String) {
        negativeCache[key] = Date().addingTimeInterval(negativeTTL)
    }

    func clearNegative(key: String) {
        negativeCache.removeValue(forKey: key)
    }

    func runDeduplicated(key: String, operation: @escaping @Sendable () async -> TrackLyrics?) async -> TrackLyrics? {
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task.detached(priority: .utility) {
            await operation()
        }
        inFlight[key] = task
        let result = await task.value
        inFlight.removeValue(forKey: key)
        return result
    }
}

final class LyricsService: Sendable {
    static let shared = LyricsService()

    static let minimumMatchScore: Double = 0.58

    private let memoryCache = LyricsMemoryCache()
    private let userAgent = "lplay/2.0 (https://github.com/l1temll/LocalPlayer)"

    private static let cyrMap: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d",
        "е": "e", "ё": "e", "ж": "zh", "з": "z", "и": "i",
        "й": "i", "к": "k", "л": "l", "м": "m", "н": "n",
        "о": "o", "п": "p", "р": "r", "с": "s", "т": "t",
        "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch",
        "ш": "sh", "щ": "sh", "ъ": "", "ы": "y", "ь": "",
        "э": "e", "ю": "iu", "я": "ia"
    ]

    private static let lrcLineRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let lrcOffsetRegex = try? NSRegularExpression(pattern: #"^\[offset:\s*([+-]?\d+)\s*\]$"#, options: [.caseInsensitive])
    private static let htmlDecimalEntityRegex = try? NSRegularExpression(pattern: #"&#(\d+);"#)
    private static let htmlHexEntityRegex = try? NSRegularExpression(pattern: #"&#[xX]([0-9a-fA-F]+);"#)
    private static let whitespaceCollapseRegex = try? NSRegularExpression(pattern: #"\s+"#, options: [])
    private static let excessNewlinesRegex = try? NSRegularExpression(pattern: #"\n{3,}"#, options: [])
    private static let cBeforeEIRegex = try? NSRegularExpression(pattern: #"c(?=[ei])"#, options: [])
    private static let divOpenTagRegex = try? NSRegularExpression(pattern: #"<div(?=[\s>/])"#, options: [.caseInsensitive])
    private static let geniusBrRegex = try? NSRegularExpression(pattern: #"<br\s*/?>"#, options: [.caseInsensitive])
    private static let geniusBlockEndRegex = try? NSRegularExpression(pattern: #"</p>|</div>"#, options: [.caseInsensitive])
    private static let geniusHTMLTagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: [])

    private static let metadataCleanRegexes: [NSRegularExpression] = [
        #"https?://\S+"#,
        #"(?:tg|telegram)\s*:\s*@?\S+"#,
        #"(?:t\.me|vk\.com|soundcloud\.com|youtu\.be|youtube\.com)/\S+"#,
        #"\(\s*(?:www\.|[a-z0-9-]+\.(?:ru|com|net|org|me|su|io|cc|gg|tv|info|biz|xyz))\b[^)]*\)"#,
        #"\[\s*(?:www\.|[a-z0-9-]+\.(?:ru|com|net|org|me|su|io|cc|gg|tv|info|biz|xyz))\b[^\]]*\]"#,
        #"(?:www\.[a-z0-9.-]+|(?<![\p{L}\p{N}.])[a-z0-9-]+\.(?:ru|com|net|org|me|su|io|cc|gg|tv)(?:/\S*)?)"#,
        #"@[A-Za-z0-9_.\-]{2,}"#,
        #"\(\s*(?:feat|ft|prod|with)\b[^)]*\)"#,
        #"\[\s*(?:feat|ft|prod|with)\b[^\]]*\]"#,
        #"\(\s*(?:official(?:\s+(?:audio|video|music\s*video|lyric\s*video|visualizer))?|lyrics?|lyric\s*video|audio|video|explicit|clean|remaster(?:ed)?(?:\s+\d{4})?|slowed(?:\s*[+&/]\s*reverb)?|reverb|sped\s*up|speed\s*up|nightcore|bass\s*boosted|reupload|перезалив\w*|слив\w*|full(?:\s+(?:version|ver|track|audio|трек|версия))?|hd|4k)\b[^)]*\)"#,
        #"\[\s*(?:official(?:\s+(?:audio|video|music\s*video|lyric\s*video|visualizer))?|lyrics?|lyric\s*video|audio|video|explicit|clean|remaster(?:ed)?(?:\s+\d{4})?|slowed(?:\s*[+&/]\s*reverb)?|reverb|sped\s*up|speed\s*up|nightcore|bass\s*boosted|reupload|перезалив\w*|слив\w*|full(?:\s+(?:version|ver|track|audio|трек|версия))?|hd|4k)\b[^\]]*\]"#,
        #"(?<![\p{L}\p{N}])(?:reupload|перезалив\w*|слив\w*)(?![\p{L}\p{N}])"#,
        #"(?<![\p{L}\p{N}])(?:slowed(?:\s*[+&/]\s*reverb)?|reverb|sped\s*up|speed\s*up)(?![\p{L}\p{N}])"#,
        #"(?<![\p{L}\p{N}])(?:official\s+(?:audio|video|music\s*video|lyric\s*video)|lyrics?|lyric\s*video)(?![\p{L}\p{N}])"#,
        #"(?<![\p{L}\p{N}])prod\.?(?:\s+by)?\s+[^|\-–—(\[]+"#,
        #"(?<![\p{L}\p{N}])(?:feat\.?|ft\.?)\s+[^|\-–—(\[]+"#,
        #"(?<![\p{L}\p{N}])full\s+(?:version|ver|track|audio|версия|трек)(?![\p{L}\p{N}])"#,
        #"(?:\s*[-|–—]\s*|\s+)full(?=\s*(?:$|[-|–—(\[]))"#,
        #"\s*-\s*(?:remaster(?:ed)?|explicit|single version|radio edit|topic).*$"#,
        #"\s*VEVO$"#,
        #"\(\s*\)"#,
        #"\[\s*\]"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private init() {}

    // MARK: - Public API

    func bestLyricsQuery(for track: Track) -> (artist: String, title: String) {
        let hypotheses = buildHypotheses(rawArtist: track.artist, rawTitle: track.title)
        if let first = hypotheses.first {
            return (first.artist, first.title)
        }
        return (cleanArtistText(track.artist), cleanMetadataText(track.title))
    }

    func loadLyrics(
        for track: Track,
        preferredSource: LyricsSource? = nil,
        customQuery: String? = nil,
        forceRefresh: Bool = false
    ) async -> TrackLyrics? {
        await Task.detached(priority: .utility) { [self] in
            await performLoadLyrics(
                for: track,
                preferredSource: preferredSource,
                customQuery: customQuery,
                forceRefresh: forceRefresh
            )
        }.value
    }

    func searchCandidates(artist: String, title: String, duration: Double) async -> [LyricsCandidate] {
        await Task.detached(priority: .utility) { [self] in
            await performSearchCandidates(artist: artist, title: title, duration: duration)
        }.value
    }

    func applyCandidate(_ candidate: LyricsCandidate, for trackID: String) async -> TrackLyrics {
        await Task.detached(priority: .utility) { [self] in
            let built = buildTrackLyrics(
                trackID: trackID,
                source: candidate.source,
                plainText: candidate.plainText,
                lrcText: candidate.lrcText
            )
            await memoryCache.set(built)
            DatabaseManager.shared.saveLyrics(
                trackID: trackID,
                source: built.source.rawValue,
                plainText: built.plainText,
                lrcText: built.lrcText
            )
            return built
        }.value
    }

    // MARK: - Core Loading Flow

    private func performLoadLyrics(
        for track: Track,
        preferredSource: LyricsSource?,
        customQuery: String?,
        forceRefresh: Bool
    ) async -> TrackLyrics? {
        let trimmedCustom = customQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasCustomQuery = !trimmedCustom.isEmpty

        let isOnline = await MainActor.run {
            NetworkQualityMonitor.shared.mode == .online && NetworkMonitor.shared.isConnected
        }

        if !forceRefresh && !hasCustomQuery {
            if let mem = await memoryCache.get(track.id, preferredSource: preferredSource) {
                return mem
            }
            if let stored = DatabaseManager.shared.fetchLyrics(trackID: track.id) {
                let src = LyricsSource(rawValue: stored.source) ?? .lrclib
                let hasSynced = !(stored.lrcText ?? "").isEmpty
                // Upgrade cached unsynced Genius text once if online and user wants default synced lookup
                if isOnline && preferredSource == nil && !hasSynced && src == .genius {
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

        guard isOnline else {
            if !hasCustomQuery,
               let stored = DatabaseManager.shared.fetchLyrics(trackID: track.id),
               !stored.plainText.isEmpty {
                let src = LyricsSource(rawValue: stored.source) ?? .genius
                let cachedParsed = buildTrackLyrics(
                    trackID: track.id,
                    source: src,
                    plainText: stored.plainText,
                    lrcText: stored.lrcText
                )
                if !cachedParsed.lines.isEmpty {
                    await memoryCache.set(cachedParsed)
                    return cachedParsed
                }
            }
            return nil
        }

        let dedupKey = "\(track.id)|\(preferredSource?.rawValue ?? "auto")|\(trimmedCustom.lowercased())"
        if !forceRefresh && !hasCustomQuery, await memoryCache.isNegativelyCached(key: dedupKey) {
            return nil
        }

        let hypotheses: [LyricsSearchHypothesis]
        if hasCustomQuery {
            hypotheses = buildHypotheses(rawArtist: "", rawTitle: trimmedCustom)
        } else {
            hypotheses = buildHypotheses(rawArtist: track.artist, rawTitle: track.title)
        }
        guard !hypotheses.isEmpty else { return nil }

        return await memoryCache.runDeduplicated(key: dedupKey) { [self] in
            let fetched: TrackLyrics?
            if let source = preferredSource {
                switch source {
                case .lrclib:
                    if let candidate = await fetchBestLRCLIBCandidate(hypotheses: hypotheses, trackDuration: track.duration, strictDuration: true) {
                        fetched = buildTrackLyrics(trackID: track.id, source: .lrclib, plainText: candidate.plainText, lrcText: candidate.lrcText)
                    } else {
                        fetched = nil
                    }
                case .genius:
                    if let candidate = await fetchBestGeniusCandidate(hypotheses: hypotheses, trackDuration: track.duration) {
                        fetched = buildTrackLyrics(trackID: track.id, source: .genius, plainText: candidate.plainText, lrcText: nil)
                    } else {
                        fetched = nil
                    }
                }
            } else {
                if let lrcCandidate = await fetchBestLRCLIBCandidate(hypotheses: hypotheses, trackDuration: track.duration, strictDuration: true) {
                    fetched = buildTrackLyrics(trackID: track.id, source: .lrclib, plainText: lrcCandidate.plainText, lrcText: lrcCandidate.lrcText)
                } else if !hasCustomQuery,
                          let stored = DatabaseManager.shared.fetchLyrics(trackID: track.id),
                          !stored.plainText.isEmpty {
                    let src = LyricsSource(rawValue: stored.source) ?? .genius
                    let cachedParsed = buildTrackLyrics(trackID: track.id, source: src, plainText: stored.plainText, lrcText: stored.lrcText)
                    await memoryCache.set(cachedParsed)
                    return cachedParsed
                } else if let geniusCandidate = await fetchBestGeniusCandidate(hypotheses: hypotheses, trackDuration: track.duration) {
                    fetched = buildTrackLyrics(trackID: track.id, source: .genius, plainText: geniusCandidate.plainText, lrcText: nil)
                } else {
                    fetched = nil
                }
            }

            if let lyrics = fetched, !lyrics.lines.isEmpty {
                await memoryCache.set(lyrics)
                await memoryCache.clearNegative(key: dedupKey)
                DatabaseManager.shared.saveLyrics(
                    trackID: track.id,
                    source: lyrics.source.rawValue,
                    plainText: lyrics.plainText,
                    lrcText: lyrics.lrcText
                )
                return lyrics
            }
            if !hasCustomQuery {
                await memoryCache.setNegative(key: dedupKey)
            }
            return nil
        }
    }

    private func performSearchCandidates(artist: String, title: String, duration: Double) async -> [LyricsCandidate] {
        let isOnline = await MainActor.run {
            NetworkQualityMonitor.shared.mode == .online && NetworkMonitor.shared.isConnected
        }
        guard isOnline else { return [] }

        let hypotheses = buildHypotheses(rawArtist: artist, rawTitle: title)
        guard !hypotheses.isEmpty else { return [] }

        async let lrcTask = fetchLRCLIBScoredCandidates(
            hypotheses: hypotheses,
            trackDuration: duration,
            strictDuration: false,
            minScore: 0.35
        )
        async let geniusTask = fetchGeniusScoredCandidates(
            hypotheses: hypotheses,
            trackDuration: duration,
            minScore: 0.35,
            maxScrapeCount: 4
        )

        let combined = await lrcTask + geniusTask
        var seenKeys = Set<String>()
        var deduplicated: [LyricsCandidate] = []

        let sorted = combined.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.025 {
                return lhs.score > rhs.score
            }
            if lhs.isSynced != rhs.isSynced {
                return lhs.isSynced
            }
            return lhs.score > rhs.score
        }

        for item in sorted {
            let key = "\(item.source.rawValue)|\(normalizeBasic(item.artist))|\(normalizeBasic(item.title))|\(item.isSynced)"
            if seenKeys.insert(key).inserted {
                deduplicated.append(item)
                if deduplicated.count >= 5 { break }
            }
        }
        return deduplicated
    }

    // MARK: - Hypothesis Chain

    func buildHypotheses(rawArtist: String, rawTitle: String) -> [LyricsSearchHypothesis] {
        let cleanTitle = cleanMetadataText(rawTitle)
        let cleanArtist = cleanArtistText(rawArtist)
        let artistKnown = !isUnknownArtist(cleanArtist)

        let splitPair = splitArtistTitle(cleanTitle)
        var hypotheses: [LyricsSearchHypothesis] = []
        var seen = Set<String>()

        func appendUnique(artist: String, title: String) {
            let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            let key = "\(a.lowercased())|\(t.lowercased())"
            if seen.insert(key).inserted {
                hypotheses.append(LyricsSearchHypothesis(artist: a, title: t))
            }
        }

        // 1. Standard SoundCloud reupload: "Artist - Title"
        if let split = splitPair {
            let leftArtist = cleanArtistText(split.left)
            let rightTitle = cleanMetadataText(split.right)
            if !leftArtist.isEmpty && !rightTitle.isEmpty {
                appendUnique(artist: leftArtist, title: rightTitle)
            }
        }

        // 2. Standard pair: (cleaned track.artist, cleaned track.title)
        if artistKnown && !cleanTitle.isEmpty {
            appendUnique(artist: cleanArtist, title: cleanTitle)
        }

        // 3. Reverse reupload: "Title - Artist"
        if let split = splitPair {
            let rightArtist = cleanArtistText(split.right)
            let leftTitle = cleanMetadataText(split.left)
            if !rightArtist.isEmpty && !leftTitle.isEmpty {
                appendUnique(artist: rightArtist, title: leftTitle)
            }
        }

        // 4. Fallback by cleaned title only when artist is unknown
        if !artistKnown {
            if !cleanTitle.isEmpty {
                appendUnique(artist: "", title: cleanTitle)
            }
            if let split = splitPair {
                let rightTitle = cleanMetadataText(split.right)
                if !rightTitle.isEmpty {
                    appendUnique(artist: "", title: rightTitle)
                }
            }
        }

        return hypotheses
    }

    private func splitArtistTitle(_ text: String) -> (left: String, right: String)? {
        for sep in [" — ", " – ", " - ", " | "] {
            if let r = text.range(of: sep) {
                let left = String(text[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    return (left, right)
                }
            }
        }
        return nil
    }

    private func isUnknownArtist(_ artist: String) -> Bool {
        let lower = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        let placeholders: Set<String> = [
            "soundcloud",
            "youtube",
            "youtube music",
            "local",
            "unknown",
            "unknown artist",
            "various artists",
            "неизвестный исполнитель",
            "неизвестный артист",
            "артист неизвестен",
            "без исполнителя"
        ]
        return placeholders.contains(lower)
    }

    // MARK: - LRCLIB

    private func fetchBestLRCLIBCandidate(
        hypotheses: [LyricsSearchHypothesis],
        trackDuration: Double,
        strictDuration: Bool
    ) async -> LyricsCandidate? {
        var bestPlain: LyricsCandidate?

        for hypothesis in hypotheses {
            var localCandidates: [LyricsCandidate] = []

            if !hypothesis.artist.isEmpty && !hypothesis.title.isEmpty {
                var comps = URLComponents(string: "https://lrclib.net/api/get")
                var items = [
                    URLQueryItem(name: "artist_name", value: hypothesis.artist),
                    URLQueryItem(name: "track_name", value: hypothesis.title)
                ]
                if trackDuration > 15 {
                    items.append(URLQueryItem(name: "duration", value: "\(Int(trackDuration.rounded()))"))
                }
                comps?.queryItems = items
                if let url = comps?.url,
                   let dict = await requestJSONObject(url: url),
                   let cand = makeLRCLIBCandidate(
                       dict: dict,
                       hypotheses: hypotheses,
                       trackDuration: trackDuration,
                       strictDuration: strictDuration
                   ),
                   cand.score >= Self.minimumMatchScore {
                    if cand.isSynced {
                        return cand
                    }
                    localCandidates.append(cand)
                }
            }

            let q = [hypothesis.artist, hypothesis.title]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty {
                var searchComps = URLComponents(string: "https://lrclib.net/api/search")
                searchComps?.queryItems = [URLQueryItem(name: "q", value: q)]
                if let searchURL = searchComps?.url,
                   let list = await requestJSONArray(url: searchURL),
                   !list.isEmpty {
                    for item in list {
                        if let cand = makeLRCLIBCandidate(
                            dict: item,
                            hypotheses: hypotheses,
                            trackDuration: trackDuration,
                            strictDuration: strictDuration
                        ), cand.score >= Self.minimumMatchScore {
                            localCandidates.append(cand)
                        }
                    }
                }
            }

            let syncedSorted = localCandidates.filter(\.isSynced).sorted { $0.score > $1.score }
            if let topSynced = syncedSorted.first {
                return topSynced
            }
            if let topPlain = localCandidates.sorted(by: { $0.score > $1.score }).first {
                if let current = bestPlain {
                    if topPlain.score > current.score {
                        bestPlain = topPlain
                    }
                } else {
                    bestPlain = topPlain
                }
            }
        }

        return bestPlain
    }

    private func fetchLRCLIBScoredCandidates(
        hypotheses: [LyricsSearchHypothesis],
        trackDuration: Double,
        strictDuration: Bool,
        minScore: Double
    ) async -> [LyricsCandidate] {
        var queries: [String] = []
        var seenQ = Set<String>()

        for h in hypotheses {
            let q = [h.artist, h.title].filter { !$0.isEmpty }.joined(separator: " ")
            if !q.isEmpty && seenQ.insert(q.lowercased()).inserted {
                queries.append(q)
            }
        }

        var collected: [LyricsCandidate] = []

        if let primary = hypotheses.first, !primary.artist.isEmpty && !primary.title.isEmpty {
            var comps = URLComponents(string: "https://lrclib.net/api/get")
            var items = [
                URLQueryItem(name: "artist_name", value: primary.artist),
                URLQueryItem(name: "track_name", value: primary.title)
            ]
            if trackDuration > 15 {
                items.append(URLQueryItem(name: "duration", value: "\(Int(trackDuration.rounded()))"))
            }
            comps?.queryItems = items
            if let url = comps?.url,
               let dict = await requestJSONObject(url: url),
               let cand = makeLRCLIBCandidate(
                   dict: dict,
                   hypotheses: hypotheses,
                   trackDuration: trackDuration,
                   strictDuration: strictDuration
               ),
               cand.score >= minScore {
                collected.append(cand)
            }
        }

        await withTaskGroup(of: [LyricsCandidate].self) { group in
            for q in queries.prefix(3) {
                group.addTask { [self] in
                    var searchComps = URLComponents(string: "https://lrclib.net/api/search")
                    searchComps?.queryItems = [URLQueryItem(name: "q", value: q)]
                    guard let searchURL = searchComps?.url,
                          let list = await requestJSONArray(url: searchURL) else {
                        return []
                    }
                    return list.compactMap { item in
                        guard let cand = makeLRCLIBCandidate(
                            dict: item,
                            hypotheses: hypotheses,
                            trackDuration: trackDuration,
                            strictDuration: strictDuration
                        ), cand.score >= minScore else {
                            return nil
                        }
                        return cand
                    }
                }
            }
            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }

        return collected
    }

    private func makeLRCLIBCandidate(
        dict: [String: Any],
        hypotheses: [LyricsSearchHypothesis],
        trackDuration: Double,
        strictDuration: Bool
    ) -> LyricsCandidate? {
        if (dict["instrumental"] as? Bool) == true { return nil }
        let synced = (dict["syncedLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plain = (dict["plainLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasSynced = !synced.isEmpty
        guard hasSynced || !plain.isEmpty else { return nil }

        let candTitle = (dict["trackName"] as? String ?? dict["name"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let candArtist = (dict["artistName"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let candDuration = dict["duration"] as? Double

        guard let score = computeBestMatchScore(
            candidateTitle: candTitle,
            candidateArtist: candArtist,
            candidateDuration: candDuration,
            isLRCLIB: true,
            isSynced: hasSynced,
            trackDuration: trackDuration,
            hypotheses: hypotheses,
            strictDuration: strictDuration
        ) else {
            return nil
        }

        let built = buildTrackLyrics(trackID: "preview", source: .lrclib, plainText: plain, lrcText: hasSynced ? synced : nil)
        guard !built.lines.isEmpty else { return nil }

        let rawID = (dict["id"] as? Int).map(String.init) ?? "\(candArtist)|\(candTitle)|\(Int(candDuration ?? 0))"
        return LyricsCandidate(
            id: "lrclib_\(rawID)_\(hasSynced ? "sync" : "plain")",
            source: .lrclib,
            title: candTitle.isEmpty ? "Без названия" : candTitle,
            artist: candArtist.isEmpty ? "Неизвестный исполнитель" : candArtist,
            duration: candDuration,
            isSynced: built.isSynced,
            previewLines: makePreviewLines(from: built.lines),
            plainText: built.plainText,
            lrcText: built.lrcText,
            score: score
        )
    }

    // MARK: - Genius

    private struct GeniusHitStub: Sendable {
        let id: String
        let title: String
        let artist: String
        let pageURL: URL
        let score: Double
    }

    private func fetchBestGeniusCandidate(
        hypotheses: [LyricsSearchHypothesis],
        trackDuration: Double
    ) async -> LyricsCandidate? {
        for hypothesis in hypotheses {
            let hits = await searchGeniusStubs(
                hypothesis: hypothesis,
                allHypotheses: hypotheses,
                trackDuration: trackDuration,
                minScore: Self.minimumMatchScore
            )
            for stub in hits.prefix(3) {
                if let text = await scrapeGeniusLyricsHTML(url: stub.pageURL), !text.isEmpty {
                    let built = buildTrackLyrics(trackID: "preview", source: .genius, plainText: text, lrcText: nil)
                    if !built.lines.isEmpty {
                        return LyricsCandidate(
                            id: stub.id,
                            source: .genius,
                            title: stub.title,
                            artist: stub.artist,
                            duration: nil,
                            isSynced: false,
                            previewLines: makePreviewLines(from: built.lines),
                            plainText: built.plainText,
                            lrcText: nil,
                            score: stub.score
                        )
                    }
                }
            }
        }
        return nil
    }

    private func fetchGeniusScoredCandidates(
        hypotheses: [LyricsSearchHypothesis],
        trackDuration: Double,
        minScore: Double,
        maxScrapeCount: Int
    ) async -> [LyricsCandidate] {
        var allStubs: [GeniusHitStub] = []
        var seenURLs = Set<URL>()

        await withTaskGroup(of: [GeniusHitStub].self) { group in
            for h in hypotheses.prefix(3) {
                group.addTask { [self] in
                    await searchGeniusStubs(
                        hypothesis: h,
                        allHypotheses: hypotheses,
                        trackDuration: trackDuration,
                        minScore: minScore
                    )
                }
            }
            for await batch in group {
                for stub in batch where seenURLs.insert(stub.pageURL).inserted {
                    allStubs.append(stub)
                }
            }
        }

        let topStubs = Array(allStubs.sorted { $0.score > $1.score }.prefix(maxScrapeCount))
        guard !topStubs.isEmpty else { return [] }

        var results: [LyricsCandidate] = []
        await withTaskGroup(of: LyricsCandidate?.self) { group in
            for stub in topStubs {
                group.addTask { [self] in
                    guard let text = await scrapeGeniusLyricsHTML(url: stub.pageURL), !text.isEmpty else {
                        return nil
                    }
                    let built = buildTrackLyrics(trackID: "preview", source: .genius, plainText: text, lrcText: nil)
                    guard !built.lines.isEmpty else { return nil }
                    return LyricsCandidate(
                        id: stub.id,
                        source: .genius,
                        title: stub.title,
                        artist: stub.artist,
                        duration: nil,
                        isSynced: false,
                        previewLines: makePreviewLines(from: built.lines),
                        plainText: built.plainText,
                        lrcText: nil,
                        score: stub.score
                    )
                }
            }
            for await cand in group {
                if let cand {
                    results.append(cand)
                }
            }
        }
        return results
    }

    private func searchGeniusStubs(
        hypothesis: LyricsSearchHypothesis,
        allHypotheses: [LyricsSearchHypothesis],
        trackDuration: Double,
        minScore: Double
    ) async -> [GeniusHitStub] {
        let q = [hypothesis.artist, hypothesis.title]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        var comps = URLComponents(string: "https://genius.com/api/search/multi")
        comps?.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let searchURL = comps?.url,
              let json = await requestJSONObject(url: searchURL),
              let response = json["response"] as? [String: Any],
              let sections = response["sections"] as? [[String: Any]] else {
            return []
        }

        var stubs: [GeniusHitStub] = []
        var seenURLs = Set<URL>()

        for section in sections {
            let type = (section["type"] as? String) ?? ""
            guard type == "song" || type == "top_hit" else { continue }
            let hits = (section["hits"] as? [[String: Any]]) ?? []
            for hit in hits {
                guard let result = hit["result"] as? [String: Any] else { continue }
                let hitType = (hit["type"] as? String) ?? (type == "song" ? "song" : "")
                guard hitType == "song" else { continue }
                guard let urlStr = result["url"] as? String,
                      let pageURL = URL(string: urlStr),
                      seenURLs.insert(pageURL).inserted else { continue }

                let rawTitle = (result["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let primaryArtist = ((result["primary_artist"] as? [String: Any])?["name"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let artistNames = (result["artist_names"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let candArtist = primaryArtist.isEmpty ? artistNames : primaryArtist

                guard let score = computeBestMatchScore(
                    candidateTitle: rawTitle,
                    candidateArtist: candArtist,
                    candidateDuration: nil,
                    isLRCLIB: false,
                    isSynced: false,
                    trackDuration: trackDuration,
                    hypotheses: allHypotheses,
                    strictDuration: true
                ), score >= minScore else {
                    continue
                }

                let songID = (result["id"] as? Int).map(String.init) ?? urlStr
                stubs.append(
                    GeniusHitStub(
                        id: "genius_\(songID)",
                        title: rawTitle.isEmpty ? "Без названия" : rawTitle,
                        artist: candArtist.isEmpty ? "Неизвестный исполнитель" : candArtist,
                        pageURL: pageURL,
                        score: score
                    )
                )
            }
        }

        return stubs.sorted { $0.score > $1.score }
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
            var s = stripExcludedDivBlocks(from: rawHTML)
            if let rx = Self.geniusBrRegex {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n")
            }
            if let rx = Self.geniusBlockEndRegex {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n")
            }
            if let rx = Self.geniusHTMLTagRegex {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            }
            return decodeHTMLEntities(s)
        }

        var joined = cleanedBlocks.joined(separator: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
        if let rx = Self.excessNewlinesRegex {
            joined = rx.stringByReplacingMatches(in: joined, range: NSRange(joined.startIndex..., in: joined), withTemplate: "\n\n")
        }
        joined = joined.trimmingCharacters(in: .whitespacesAndNewlines)

        return joined.isEmpty ? nil : joined
    }

    private func findNextDivTag(in html: String, from start: String.Index) -> (range: Range<String.Index>, isClose: Bool, isSelfClosing: Bool)? {
        guard start < html.endIndex else { return nil }
        let searchRange = NSRange(start..<html.endIndex, in: html)
        let openMatch = Self.divOpenTagRegex?.firstMatch(in: html, options: [], range: searchRange)
        let openRange = openMatch.flatMap { Range($0.range, in: html) }
        let closeRange = html.range(of: "</div>", options: .caseInsensitive, range: start..<html.endIndex)

        switch (openRange, closeRange) {
        case (nil, nil):
            return nil
        case (let o?, nil):
            guard let tagEnd = html[o.upperBound...].firstIndex(of: ">") else { return nil }
            let inner = html[o.upperBound..<tagEnd]
            let isSelfClosing = inner.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/")
            return (o.lowerBound..<html.index(after: tagEnd), false, isSelfClosing)
        case (nil, let c?):
            return (c, true, false)
        case (let o?, let c?):
            if o.lowerBound < c.lowerBound {
                guard let tagEnd = html[o.upperBound...].firstIndex(of: ">") else { return (c, true, false) }
                let inner = html[o.upperBound..<tagEnd]
                let isSelfClosing = inner.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/")
                return (o.lowerBound..<html.index(after: tagEnd), false, isSelfClosing)
            } else {
                return (c, true, false)
            }
        }
    }

    private func stripExcludedDivBlocks(from html: String) -> String {
        var result = html
        let marker = "data-exclude-from-selection=\"true\""
        var searchStart = result.startIndex

        while let markerRange = result.range(of: marker, range: searchStart..<result.endIndex) {
            guard let openTagStart = result[..<markerRange.lowerBound].lastIndex(of: "<"),
                  let openTagEnd = result[markerRange.upperBound...].firstIndex(of: ">") else {
                searchStart = markerRange.upperBound
                continue
            }

            let tagHeader = result[openTagStart..<openTagEnd].lowercased()
            guard tagHeader.hasPrefix("<div ") || tagHeader.hasPrefix("<div\n") || tagHeader.hasPrefix("<div\t") else {
                searchStart = markerRange.upperBound
                continue
            }

            let afterOpen = result.index(after: openTagEnd)
            let isSelfClosing = result[markerRange.upperBound..<openTagEnd]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .hasSuffix("/")
            if isSelfClosing {
                result.removeSubrange(openTagStart..<afterOpen)
                searchStart = openTagStart
                continue
            }

            var cursor = afterOpen
            var depth = 1
            var blockEnd: String.Index?

            while depth > 0, let tag = findNextDivTag(in: result, from: cursor) {
                cursor = tag.range.upperBound
                if tag.isClose {
                    depth -= 1
                    if depth == 0 {
                        blockEnd = tag.range.upperBound
                    }
                } else if !tag.isSelfClosing {
                    depth += 1
                }
            }

            if let end = blockEnd {
                result.removeSubrange(openTagStart..<end)
                searchStart = openTagStart
            } else {
                result.removeSubrange(openTagStart..<result.endIndex)
                break
            }
        }
        return result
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

            let isSelfClosing = html[markerRange.upperBound..<openTagEnd]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .hasSuffix("/")
            let contentStart = html.index(after: openTagEnd)
            if isSelfClosing {
                searchStart = contentStart
                continue
            }

            var cursor = contentStart
            var depth = 1

            while depth > 0, let tag = findNextDivTag(in: html, from: cursor) {
                cursor = tag.range.upperBound
                if tag.isClose {
                    depth -= 1
                    if depth == 0 {
                        blocks.append(String(html[contentStart..<tag.range.lowerBound]))
                    }
                } else if !tag.isSelfClosing {
                    depth += 1
                }
            }
            searchStart = max(cursor, html.index(after: openTagStart))
        }
        return blocks
    }

    // MARK: - Strict Match Scoring (RU <-> EN Transliteration)

    private func computeBestMatchScore(
        candidateTitle: String,
        candidateArtist: String,
        candidateDuration: Double?,
        isLRCLIB: Bool,
        isSynced: Bool,
        trackDuration: Double,
        hypotheses: [LyricsSearchHypothesis],
        strictDuration: Bool
    ) -> Double? {
        var bestScore: Double?
        for hypothesis in hypotheses {
            if let s = scoreCandidate(
                candidateTitle: candidateTitle,
                candidateArtist: candidateArtist,
                candidateDuration: candidateDuration,
                isLRCLIB: isLRCLIB,
                isSynced: isSynced,
                trackDuration: trackDuration,
                hypothesis: hypothesis,
                strictDuration: strictDuration
            ) {
                if let currentBest = bestScore {
                    if s > currentBest {
                        bestScore = s
                    }
                } else {
                    bestScore = s
                }
            }
        }
        return bestScore
    }

    private func scoreCandidate(
        candidateTitle: String,
        candidateArtist: String,
        candidateDuration: Double?,
        isLRCLIB: Bool,
        isSynced: Bool,
        trackDuration: Double,
        hypothesis: LyricsSearchHypothesis,
        strictDuration: Bool
    ) -> Double? {
        // 1. LRCLIB duration verification (<= 15s bonus, > 30s hard reject)
        var durationAdjustment = 0.0
        var hasDurationSignal = false
        if isLRCLIB, trackDuration > 15, let candDur = candidateDuration, candDur > 0 {
            hasDurationSignal = true
            let diff = abs(candDur - trackDuration)
            if diff > 30.0 {
                if strictDuration {
                    return nil
                }
                durationAdjustment = -0.28
            } else if diff <= 15.0 {
                durationAdjustment = diff <= 5.0 ? 0.10 : 0.07
            } else {
                durationAdjustment = -0.08
            }
        }

        // 2. Title keyword matching (minimum 60% keyword match required)
        let rawCleanHypTitle = cleanMetadataText(hypothesis.title)
        let hypTitle = rawCleanHypTitle.isEmpty ? hypothesis.title : rawCleanHypTitle
        let rawCleanCandTitle = cleanMetadataText(candidateTitle)
        let candTitle = rawCleanCandTitle.isEmpty ? candidateTitle : rawCleanCandTitle

        let hypTokens = tokenize(hypTitle)
        let candTokens = tokenize(candTitle)
        guard !hypTokens.isEmpty && !candTokens.isEmpty else { return nil }

        let matchedH = hypTokens.filter { hTok in
            candTokens.contains { cTok in tokensMatch(hTok, cTok) }
        }.count
        let matchedC = candTokens.filter { cTok in
            hypTokens.contains { hTok in tokensMatch(hTok, cTok) }
        }.count

        let recallH = Double(matchedH) / Double(hypTokens.count)
        let recallC = Double(matchedC) / Double(candTokens.count)
        let wholeTitleSim = stringSimilarity(hypTitle, candTitle)
        let keywordOverlap = max(recallH, wholeTitleSim >= 0.85 ? 1.0 : 0.0)

        guard keywordOverlap >= 0.60 else {
            return nil
        }

        let titleF1 = (recallH + recallC) > 0 ? (2.0 * recallH * recallC) / (recallH + recallC) : 0.0
        let titleScore = min(1.0, max(0.55 * recallH + 0.45 * titleF1, wholeTitleSim))

        // 3. Artist matching with RU <-> EN transliteration & strong wrong-artist penalty
        let hypArtist = cleanMetadataText(hypothesis.artist)
        let candArtist = cleanMetadataText(candidateArtist)

        var score: Double
        if hypArtist.isEmpty {
            score = 0.78 * titleScore + durationAdjustment + (isSynced ? 0.02 : 0.0)
        } else {
            let artistSim = computeArtistSimilarity(hypArtist, candArtist)
            let baselineDuration = hasDurationSignal ? durationAdjustment : 0.05
            score = 0.55 * titleScore + 0.35 * artistSim + baselineDuration
            if artistSim < 0.45 {
                score -= 0.40
            }
            if isSynced {
                score += 0.03
            }
        }

        return min(max(score, 0.0), 1.0)
    }

    private func computeArtistSimilarity(_ a: String, _ b: String) -> Double {
        let normA = normalizeBasic(a)
        let normB = normalizeBasic(b)
        guard !normA.isEmpty && !normB.isEmpty else { return 0.0 }
        if normA == normB { return 1.0 }

        let phonA = transliteratePhonetic(normA)
        let phonB = transliteratePhonetic(normB)
        if !phonA.isEmpty && phonA == phonB { return 0.96 }

        // Check multi-artist credits (e.g. "CUPSIZE" vs "CUPSIZE, Lida")
        let tokensA = tokenize(a)
        let tokensB = tokenize(b)
        if !tokensA.isEmpty && !tokensB.isEmpty {
            let matchedA = tokensA.filter { ta in tokensB.contains { tb in tokensMatch(ta, tb) } }.count
            let matchedB = tokensB.filter { tb in tokensA.contains { ta in tokensMatch(ta, tb) } }.count
            let maxRecall = max(Double(matchedA) / Double(tokensA.count), Double(matchedB) / Double(tokensB.count))
            if maxRecall >= 0.99 && min(tokensA.count, tokensB.count) >= 1 {
                return 0.88
            }
            let tokenF1: Double
            let rA = Double(matchedA) / Double(tokensA.count)
            let rB = Double(matchedB) / Double(tokensB.count)
            tokenF1 = (rA + rB) > 0 ? (2.0 * rA * rB) / (rA + rB) : 0.0
            let sim = max(stringSimilarity(normA, normB), stringSimilarity(phonA, phonB))
            return max(tokenF1 * 0.92, sim)
        }

        return max(stringSimilarity(normA, normB), stringSimilarity(phonA, phonB))
    }

    private func tokensMatch(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let pA = transliteratePhonetic(a)
        let pB = transliteratePhonetic(b)
        if !pA.isEmpty && pA == pB { return true }
        if min(pA.count, pB.count) >= 4 {
            return normalizedLevenshtein(pA, pB) >= 0.80
        }
        return false
    }

    private func stringSimilarity(_ a: String, _ b: String) -> Double {
        let pA = transliteratePhonetic(normalizeBasic(a)).replacingOccurrences(of: " ", with: "")
        let pB = transliteratePhonetic(normalizeBasic(b)).replacingOccurrences(of: " ", with: "")
        guard !pA.isEmpty && !pB.isEmpty else { return 0.0 }
        if pA == pB { return 1.0 }
        return normalizedLevenshtein(pA, pB)
    }

    private func tokenize(_ text: String) -> [String] {
        let folded = normalizeBasic(text)
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private func normalizeBasic(_ text: String) -> String {
        var s = text
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "Ё", with: "е")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
        if let ws = Self.whitespaceCollapseRegex {
            s = ws.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func transliteratePhonetic(_ text: String) -> String {
        var latin = ""
        latin.reserveCapacity(text.count * 2)
        for ch in text.lowercased() {
            if let mapped = Self.cyrMap[ch] {
                latin.append(mapped)
            } else {
                latin.append(ch)
            }
        }

        // Apply vowel digraph rules ("ee" -> "i", "oo" -> "u") BEFORE collapsing double letters
        var preSubstituted = latin
            .replacingOccurrences(of: "ee", with: "i")
            .replacingOccurrences(of: "oo", with: "u")
            .replacingOccurrences(of: "ea", with: "i")
            .replacingOccurrences(of: "ou", with: "u")

        // Collapse multi-repeats (e.g. xxx -> x, ll -> l) before remaining phonetic substitutions
        var collapsed = ""
        collapsed.reserveCapacity(preSubstituted.count)
        var prevChar: Character?
        for ch in preSubstituted {
            if ch != prevChar {
                collapsed.append(ch)
                prevChar = ch
            }
        }

        var s = collapsed
            .replacingOccurrences(of: "shch", with: "sh")
            .replacingOccurrences(of: "kh", with: "h")
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "qu", with: "kv")
            .replacingOccurrences(of: "ck", with: "k")
            .replacingOccurrences(of: "w", with: "v")
            .replacingOccurrences(of: "x", with: "ks")
            .replacingOccurrences(of: "ya", with: "ia")
            .replacingOccurrences(of: "yu", with: "iu")
            .replacingOccurrences(of: "yo", with: "e")
            .replacingOccurrences(of: "ye", with: "e")
            .replacingOccurrences(of: "y", with: "i")
            .replacingOccurrences(of: "j", with: "i")

        if let rx = Self.cBeforeEIRegex {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "s")
        }
        s = s.replacingOccurrences(of: "c", with: "k")

        var finalOut = ""
        finalOut.reserveCapacity(s.count)
        var lastOut: Character?
        for ch in s {
            if ch != lastOut {
                finalOut.append(ch)
                lastOut = ch
            }
        }
        return finalOut
    }

    private func normalizedLevenshtein(_ a: String, _ b: String) -> Double {
        let aChars = Array(a)
        let bChars = Array(b)
        let m = aChars.count
        let n = bChars.count
        if m == 0 && n == 0 { return 1.0 }
        if m == 0 || n == 0 { return 0.0 }

        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)

        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = aChars[i - 1] == bChars[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        let dist = prev[n]
        return 1.0 - (Double(dist) / Double(max(m, n)))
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

    private func makePreviewLines(from lines: [LyricLine]) -> [String] {
        let nonHeaders = lines.map(\.text).filter { line in
            !(line.hasPrefix("[") && line.hasSuffix("]") && line.count <= 40)
        }
        let sourceLines = nonHeaders.isEmpty ? lines.map(\.text) : nonHeaders
        return Array(sourceLines.prefix(2))
    }

    private func parseLRC(_ lrc: String) -> [LyricLine] {
        guard let regex = Self.lrcLineRegex else { return [] }

        var offsetSec: Double = 0
        var timed: [(Double, String)] = []
        let lines = lrc.components(separatedBy: .newlines)

        // First pass: check for [offset:+/-ms] header tag
        if let offsetRx = Self.lrcOffsetRegex {
            for rawLine in lines {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                let nsRange = NSRange(line.startIndex..., in: line)
                if let m = offsetRx.firstMatch(in: line, range: nsRange),
                   let r = Range(m.range(at: 1), in: line),
                   let ms = Double(line[r]) {
                    offsetSec = ms / 1000.0
                    break
                }
            }
        }

        for rawLine in lines {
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
                let rawTime = mins * 60.0 + secs + frac
                timed.append((max(0.0, rawTime - offsetSec), lyricBody))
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

    func cleanMetadataText(_ raw: String) -> String {
        var result = raw.replacingOccurrences(of: "\u{00A0}", with: " ")
        for rx in Self.metadataCleanRegexes {
            let r = NSRange(result.startIndex..., in: result)
            result = rx.stringByReplacingMatches(in: result, range: r, withTemplate: "")
        }
        if let ws = Self.whitespaceCollapseRegex {
            result = ws.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: " ")
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)

        let edgeSeparators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|•·"))
        return result.trimmingCharacters(in: edgeSeparators)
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
            .replacingOccurrences(of: "&rsquo;", with: "’")
            .replacingOccurrences(of: "&lsquo;", with: "‘")
            .replacingOccurrences(of: "&ldquo;", with: "“")
            .replacingOccurrences(of: "&rdquo;", with: "”")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&ndash;", with: "–")
            .replacingOccurrences(of: "&hellip;", with: "…")
            .replacingOccurrences(of: "&prime;", with: "′")
            .replacingOccurrences(of: "&Prime;", with: "″")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")

        if let hexRx = Self.htmlHexEntityRegex {
            let matches = hexRx.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed()
            for m in matches {
                if let rFull = Range(m.range, in: s),
                   let rHex = Range(m.range(at: 1), in: s),
                   let code = UInt32(s[rHex], radix: 16),
                   let scalar = UnicodeScalar(code) {
                    s.replaceSubrange(rFull, with: String(scalar))
                }
            }
        }

        if let decRx = Self.htmlDecimalEntityRegex {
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
        return s.replacingOccurrences(of: "\u{00A0}", with: " ")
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
