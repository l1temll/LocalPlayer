import Foundation

struct SoundCloudMatchBatchResult: Sendable {
    let matchedTracks: [RemoteTrack]
    let unmatchedTracks: [SpotifyTrackStub]
}

final class SoundCloudTrackMatcher: Sendable {
    static let shared = SoundCloudTrackMatcher()

    private let maxConcurrentWorkers = 3
    private let confidenceThreshold = 0.58

    private let singleJunkWords: Set<String> = [
        "slowed", "reverb", "nightcore", "8d", "instrumental", "karaoke",
        "cover", "кавер", "remix", "minus", "минус", "mashup",
        "live", "acoustic", "pitched"
    ]

    private let phraseJunkKeywords: [String] = [
        "sped up", "speed up", "spedup", "speedup", "type beat", "bass boosted"
    ]

    private static let cleanTitleRegexes: [NSRegularExpression] = [
        #"\((?:feat|ft|with|prod)\.?\s*[^)]*\)"#,
        #"\[(?:feat|ft|with|prod)\.?\s*[^\]]*\]"#,
        #"\s*-\s*(?:remaster(?:ed)?|explicit|radio edit|single version|album version).*$"#,
        #"\[(?:explicit|remastered.*?|official\s*(?:audio|video|lyrics?)|lyrics?)\]"#,
        #"\((?:explicit|remastered.*?|official\s*(?:audio|video|lyrics?)|lyrics?)\)"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let whitespaceCollapseRegex = try? NSRegularExpression(pattern: #"\s+"#, options: [])

    private init() {}

    // MARK: - Pool of 3 Concurrent Workers for Playlist Matching

    func matchPlaylist(
        stubs: [SpotifyTrackStub],
        statusPrefix: String = "",
        onProgress: @escaping @Sendable (Int, Int, String) -> Void
    ) async throws -> SoundCloudMatchBatchResult {
        let total = stubs.count
        guard total > 0 else {
            return SoundCloudMatchBatchResult(matchedTracks: [], unmatchedTracks: [])
        }

        var indexedMatches = Array<RemoteTrack?>(repeating: nil, count: total)
        var completed = 0
        var matchedCount = 0
        var nextIndex = 0

        try await withThrowingTaskGroup(of: (Int, RemoteTrack?).self) { group in
            let initialCount = min(maxConcurrentWorkers, total)
            for _ in 0..<initialCount {
                let idx = nextIndex
                nextIndex += 1
                let stub = stubs[idx]
                group.addTask {
                    let match = await self.findBestMatchWithRetry(for: stub)
                    return (idx, match)
                }
            }

            while let (idx, track) = try await group.next() {
                try Task.checkCancellation()
                indexedMatches[idx] = track
                completed += 1
                if track != nil { matchedCount += 1 }
                onProgress(
                    completed,
                    total,
                    "\(statusPrefix)Подбор SoundCloud: \(completed) / \(total) (найдено: \(matchedCount))"
                )

                if nextIndex < total {
                    let nextIdx = nextIndex
                    nextIndex += 1
                    let nextStub = stubs[nextIdx]
                    group.addTask {
                        let match = await self.findBestMatchWithRetry(for: nextStub)
                        return (nextIdx, match)
                    }
                }
            }
        }

        var matched: [RemoteTrack] = []
        var unmatched: [SpotifyTrackStub] = []
        matched.reserveCapacity(matchedCount)

        for (idx, stub) in stubs.enumerated() {
            if let track = indexedMatches[idx] {
                matched.append(track)
            } else {
                unmatched.append(stub)
            }
        }

        return SoundCloudMatchBatchResult(matchedTracks: matched, unmatchedTracks: unmatched)
    }

    func findBestMatch(title: String, artist: String, durationSec: Double) async -> RemoteTrack? {
        let stub = SpotifyTrackStub(spotifyID: nil, title: title, artist: artist, durationSec: durationSec, isLocal: false)
        return await findBestMatchWithRetry(for: stub)
    }

    func findBestPlayableAlternatives(
        title: String,
        artist: String,
        durationSec: Double,
        excludingRemoteID: String
    ) async -> [RemoteTrack] {
        let cleanTitle = cleanTitleForMatching(title)
        let primaryArtist = primaryArtistName(from: artist)
        guard !cleanTitle.isEmpty else { return [] }
        let stub = SpotifyTrackStub(spotifyID: nil, title: title, artist: artist, durationSec: durationSec, isLocal: false)

        let query = primaryArtist.isEmpty ? cleanTitle : "\(primaryArtist) \(cleanTitle)"
        var candidates = (try? await ProviderRegistry.shared.soundCloud.searchCandidates(query: query, limit: 20)) ?? []
        var ranked = candidates
            .filter { $0.track.remoteID != excludingRemoteID }
            .compactMap { cand -> (RemoteTrack, Double)? in
                guard let score = scoreCandidate(cand, stub: stub, cleanStubTitle: cleanTitle),
                      score >= confidenceThreshold else {
                    return nil
                }
                return (cand.track, score)
            }

        if ranked.isEmpty, !primaryArtist.isEmpty {
            let fallbackCandidates = (try? await ProviderRegistry.shared.soundCloud.searchCandidates(query: cleanTitle, limit: 15)) ?? []
            var seen = Set(candidates.map(\.track.remoteID))
            var mergedNew: [SoundCloudSearchCandidate] = []
            for cand in fallbackCandidates where seen.insert(cand.track.remoteID).inserted {
                candidates.append(cand)
                mergedNew.append(cand)
            }
            ranked = mergedNew
                .filter { $0.track.remoteID != excludingRemoteID }
                .compactMap { cand -> (RemoteTrack, Double)? in
                    guard let score = scoreCandidate(cand, stub: stub, cleanStubTitle: cleanTitle),
                          score >= confidenceThreshold else {
                        return nil
                    }
                    return (cand.track, score)
                }
        }

        return ranked
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    private func findBestMatchWithRetry(for stub: SpotifyTrackStub) async -> RemoteTrack? {
        do {
            return try await searchAndScore(for: stub)
        } catch is CancellationError {
            return nil
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            return nil
        } catch {
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
                return try await searchAndScore(for: stub)
            } catch {
                return nil
            }
        }
    }

    private func searchAndScore(for stub: SpotifyTrackStub) async throws -> RemoteTrack? {
        let cleanTitle = cleanTitleForMatching(stub.title)
        let primaryArtist = primaryArtistName(from: stub.artist)
        guard !cleanTitle.isEmpty else { return nil }

        let primaryQuery = primaryArtist.isEmpty ? cleanTitle : "\(primaryArtist) \(cleanTitle)"
        var candidates = try await ProviderRegistry.shared.soundCloud.searchCandidates(query: primaryQuery, limit: 20)

        if bestCandidateScore(candidates, stub: stub, cleanStubTitle: cleanTitle) < confidenceThreshold,
           !primaryArtist.isEmpty {
            let fallbackCandidates = try await ProviderRegistry.shared.soundCloud.searchCandidates(query: cleanTitle, limit: 15)
            var seen = Set(candidates.map(\.track.remoteID))
            for cand in fallbackCandidates where seen.insert(cand.track.remoteID).inserted {
                candidates.append(cand)
            }
        }

        guard !candidates.isEmpty else { return nil }

        var bestTrack: RemoteTrack?
        var bestScore = confidenceThreshold - 0.0001

        for cand in candidates {
            if let score = scoreCandidate(cand, stub: stub, cleanStubTitle: cleanTitle), score > bestScore {
                bestScore = score
                bestTrack = cand.track
            }
        }
        return bestTrack
    }

    private func bestCandidateScore(_ candidates: [SoundCloudSearchCandidate], stub: SpotifyTrackStub, cleanStubTitle: String) -> Double {
        candidates.compactMap { scoreCandidate($0, stub: stub, cleanStubTitle: cleanStubTitle) }.max() ?? -1.0
    }

    // MARK: - Strict Candidate Filtering & Scoring

    func scoreCandidate(
        _ candidate: SoundCloudSearchCandidate,
        stub: SpotifyTrackStub,
        cleanStubTitle: String
    ) -> Double? {
        // 1. Reject blocked tracks, 30-sec previews (snipped / policy SNIP / ~30s for >60s tracks) and Opus/OGG-only tracks
        guard candidate.policy.uppercased() != "BLOCK",
              !candidate.isSnippedOrPreview,
              candidate.hasCompatibleNonOpusFormat else {
            return nil
        }

        let candDuration = candidate.track.duration
        if stub.durationSec > 60 && candDuration > 0 && candDuration <= 36 {
            return nil
        }
        if stub.durationSec > 15 && candDuration > 15 && abs(candDuration - stub.durationSec) > 35 {
            return nil
        }

        // 2. Hard-reject junk versions unless present in the Spotify original
        let stubOrigContext = normalize(stub.title + " " + stub.artist)
        let candRawLower = normalize(candidate.track.title)
        let candWordTokens = Set(tokenize(candRawLower))
        let stubWordTokens = Set(tokenize(stubOrigContext))

        for kw in singleJunkWords {
            if candWordTokens.contains(kw) && !stubWordTokens.contains(kw) {
                return nil
            }
        }
        for phrase in phraseJunkKeywords {
            if candRawLower.contains(phrase) && !stubOrigContext.contains(phrase) {
                return nil
            }
        }

        // 3. Title matching (both raw title and "Artist - Title" split)
        let stubTitleNorm = normalize(cleanStubTitle)
        let stubTitleTokens = Set(tokenize(stubTitleNorm))
        guard !stubTitleTokens.isEmpty else { return nil }

        let (embeddedArtistRaw, embeddedTitleRaw) = splitArtistAndTitle(candidate.track.title)
        let candCleanTitleNorm = normalize(cleanTitleForMatching(candidate.track.title))
        let embeddedTitleNorm = embeddedTitleRaw.map { normalize(cleanTitleForMatching($0)) }

        func computeTitleMetrics(_ targetNorm: String) -> (score: Double, recall: Double) {
            let targetTokens = Set(tokenize(targetNorm))
            guard !targetTokens.isEmpty else { return (0, 0) }
            let hits = stubTitleTokens.intersection(targetTokens).count
            let recall = Double(hits) / Double(stubTitleTokens.count)
            let unionCount = stubTitleTokens.union(targetTokens).count
            let jaccard = Double(hits) / Double(max(unionCount, 1))
            var s = jaccard * 0.28 + recall * 0.24
            if targetNorm == stubTitleNorm {
                s += 0.14
            } else if targetNorm.contains(stubTitleNorm) && stubTitleNorm.count >= 4 {
                s += 0.08
            }
            return (s, recall)
        }

        let rawTitleMetrics = computeTitleMetrics(candCleanTitleNorm)
        let splitTitleMetrics = embeddedTitleNorm.map { computeTitleMetrics($0) }
        let bestTitle: (score: Double, recall: Double)
        if let split = splitTitleMetrics, split.score > rawTitleMetrics.score {
            bestTitle = split
        } else {
            bestTitle = rawTitleMetrics
        }

        guard bestTitle.recall >= 0.50 else {
            return nil
        }

        // 4. Artist matching (in user.username, embedded "Artist - Title", or full title, with RU<->EN translit)
        let artistList = allArtists(from: stub.artist)
        var artistScore = 0.0
        if !artistList.isEmpty {
            let candUsernameNorm = normalize(candidate.track.artist)
            let candEmbeddedArtistNorm = embeddedArtistRaw.map { normalize($0) } ?? ""
            let candTitleFullNorm = candRawLower

            let candUserTranslit = transliterateCyrillicToLatin(candUsernameNorm)
            let candEmbTranslit = transliterateCyrillicToLatin(candEmbeddedArtistNorm)
            let candTitleTranslit = transliterateCyrillicToLatin(candTitleFullNorm)

            var bestArtistMatch = 0.0
            for rawArtist in artistList {
                let aNorm = normalize(rawArtist)
                guard !aNorm.isEmpty else { continue }
                let aTranslit = transliterateCyrillicToLatin(aNorm)
                let aTokens = Set(tokenize(aNorm))
                let aTranslitTokens = Set(tokenize(aTranslit))

                if candUsernameNorm == aNorm || candUserTranslit == aTranslit ||
                   candEmbeddedArtistNorm == aNorm || candEmbTranslit == aTranslit {
                    bestArtistMatch = max(bestArtistMatch, 1.0)
                    continue
                }
                if aNorm.count >= 5 {
                    if candUsernameNorm.contains(aNorm) || candEmbeddedArtistNorm.contains(aNorm) ||
                       (aTranslit.count >= 5 && (candUserTranslit.contains(aTranslit) || candEmbTranslit.contains(aTranslit))) {
                        bestArtistMatch = max(bestArtistMatch, 0.90)
                        continue
                    }
                    if candTitleFullNorm.contains(aNorm) || (aTranslit.count >= 5 && candTitleTranslit.contains(aTranslit)) {
                        bestArtistMatch = max(bestArtistMatch, 0.78)
                        continue
                    }
                } else {
                    let userTokens = Set(tokenize(candUsernameNorm + " " + candEmbeddedArtistNorm))
                    let userTranslitTokens = Set(tokenize(candUserTranslit + " " + candEmbTranslit))
                    if (!aTokens.isEmpty && aTokens.isSubset(of: userTokens)) ||
                       (!aTranslitTokens.isEmpty && aTranslitTokens.isSubset(of: userTranslitTokens)) {
                        bestArtistMatch = max(bestArtistMatch, 0.90)
                        continue
                    }
                    let titleToks = Set(tokenize(candTitleFullNorm))
                    let titleTranslitToks = Set(tokenize(candTitleTranslit))
                    if (!aTokens.isEmpty && aTokens.isSubset(of: titleToks)) ||
                       (!aTranslitTokens.isEmpty && aTranslitTokens.isSubset(of: titleTranslitToks)) {
                        bestArtistMatch = max(bestArtistMatch, 0.78)
                        continue
                    }
                }

                let poolTokens = Set(tokenize(candUsernameNorm + " " + candEmbeddedArtistNorm + " " + candTitleFullNorm))
                let poolTranslitTokens = Set(tokenize(candUserTranslit + " " + candEmbTranslit + " " + candTitleTranslit))
                if !aTokens.isEmpty {
                    let hit = Double(aTokens.intersection(poolTokens).count) / Double(aTokens.count)
                    let hitTr = Double(aTranslitTokens.intersection(poolTranslitTokens).count) / Double(max(aTranslitTokens.count, 1))
                    bestArtistMatch = max(bestArtistMatch, max(hit, hitTr) * 0.75)
                }
            }

            if bestArtistMatch < 0.35 {
                // Reject wrong artist unless title is multi-word exact match AND duration matches within 4s
                let isVeryExactTitleAndDur = stubTitleTokens.count >= 3
                    && bestTitle.recall >= 0.99
                    && stub.durationSec > 15 && candDuration > 15
                    && abs(candDuration - stub.durationSec) <= 4.0
                if !isVeryExactTitleAndDur {
                    return nil
                }
            }
            artistScore = bestArtistMatch * 0.34
        }

        // 5. Duration score
        var durationScore = 0.0
        if stub.durationSec > 10 && candDuration > 10 {
            let diff = abs(candDuration - stub.durationSec)
            if diff <= 5.0 {
                durationScore = 0.36
            } else if diff <= 10.0 {
                durationScore = 0.18
            } else if diff <= 15.0 {
                durationScore = 0.08
            } else {
                durationScore = -0.06
            }
        }

        let baseScore = bestTitle.score + artistScore + durationScore
        guard baseScore >= confidenceThreshold else {
            return nil
        }
        let qualityBonus = candidate.hasHighQualityAAC ? 0.10 : 0.0
        return baseScore + qualityBonus
    }

    // MARK: - Text Helpers

    private func splitArtistAndTitle(_ raw: String) -> (artist: String?, title: String?) {
        for sep in [" — ", " – ", " - "] {
            if let r = raw.range(of: sep) {
                let left = String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(raw[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    return (left, right)
                }
            }
        }
        return (nil, nil)
    }

    private func cleanTitleForMatching(_ title: String) -> String {
        var result = title
        for regex in Self.cleanTitleRegexes {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let ws = Self.whitespaceCollapseRegex {
            result = ws.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: " ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func allArtists(from raw: String) -> [String] {
        let cleaned = raw.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        let separators = [", ", " & ", "; ", " x ", " X ", " feat. ", " ft. "]
        var parts = [cleaned]
        for sep in separators {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        var result: [String] = []
        var seen = Set<String>()
        for item in [cleaned] + parts {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private func primaryArtistName(from raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = [", ", " & ", "; ", " x ", " X ", " feat. ", " ft. "]
        var parts = [cleaned]
        for sep in separators {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        return parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
    }

    private func normalize(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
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
}
