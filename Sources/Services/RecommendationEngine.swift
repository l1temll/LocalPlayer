import Foundation

enum LanguageScript: String, Sendable {
    case cyrillic
    case latin
    case mixed
}

struct WaveTasteProfile: Sendable {
    let topArtists: [String]
    let topGenres: [String]
    let dominantScript: LanguageScript
    let seedTracks: [Track]
    let existingSourcePairs: Set<String>
    let existingNormalizedKeys: Set<String>
    let dislikedSourcePairs: Set<String>
    let followedArtists: Set<String>
    let followedArtistDisplayNames: [String]
    let knownArtistsNormalized: Set<String>
    let playlistTrackIDs: Set<String>
    let allowsEditTags: Bool
}

final class RecommendationEngine: Sendable {
    static let shared = RecommendationEngine()

    private let stopWords: Set<String> = [
        "music", "official", "audio", "video", "feat", "prod", "remaster", "remastered",
        "explicit", "lyrics", "lyric", "free", "type", "beat", "single", "album",
        "version", "edit", "track", "song", "sound", "soundcloud", "youtube", "the", "and"
    ]

    private let noiseEditKeywords: [String] = [
        "slowed", "reverb", "nightcore", "speed up", "sped up", "8d",
        "karaoke", "earrape", "bass boosted", "bassboosted", "mashup"
    ]

    private init() {}

    // MARK: - Local & Hybrid Queue Builder

    func buildQueue(
        mode: WaveMode,
        allTracks: [Track],
        seedTrack: Track? = nil,
        offlineOnly: Bool = false,
        limit: Int = 50,
        moreDiscovery: Bool = false
    ) -> [Track] {
        let feedback = DatabaseManager.shared.fetchAllFeedback()
        let events = DatabaseManager.shared.fetchListeningEvents(limit: 2000)
        let playlistTrackIDs = DatabaseManager.shared.fetchPlaylistTrackIDs()
        let followedArtists = DatabaseManager.shared.fetchFollowedArtists()

        let allAvailable = allTracks.filter { track in
            if offlineOnly && !track.isAvailableOffline { return false }
            if feedback[track.id] == .disliked { return false }
            return true
        }
        guard !allAvailable.isEmpty else { return [] }

        let candidates: [Track]
        if mode == .myWave {
            let familiarFromPlaylistsOrLikes = allAvailable.filter {
                feedback[$0.id] == .liked || playlistTrackIDs.contains($0.id)
            }
            if !familiarFromPlaylistsOrLikes.isEmpty {
                candidates = familiarFromPlaylistsOrLikes
            } else {
                let nonDiscovery = allAvailable.filter { !$0.isDiscovery }
                candidates = nonDiscovery.isEmpty ? allAvailable : nonDiscovery
            }
        } else {
            candidates = allAvailable
        }

        let now = Date().timeIntervalSince1970

        var playCounts: [String: Int] = [:]
        var completions: [String: Int] = [:]
        var earlySkips: [String: Int] = [:]
        var lastPlayedAt: [String: TimeInterval] = [:]

        for ev in events {
            playCounts[ev.trackID, default: 0] += 1
            if ev.completionRatio >= 0.72 {
                completions[ev.trackID, default: 0] += 1
            } else if ev.wasSkipped && ev.listenedDuration < 18 && ev.completionRatio < 0.25 {
                earlySkips[ev.trackID, default: 0] += 1
            }
            if let existing = lastPlayedAt[ev.trackID] {
                if ev.startedAt > existing { lastPlayedAt[ev.trackID] = ev.startedAt }
            } else {
                lastPlayedAt[ev.trackID] = ev.startedAt
            }
        }

        let tracksByID = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.id, $0) })

        // Session momentum from the last 8 events (last 45 min)
        var sessionLikedArtists: [String: Double] = [:]
        var sessionLikedTokens: [String: Double] = [:]
        var recentSkippedArtists = Set<String>()
        var recentSkippedTokens = Set<String>()

        for ev in events.prefix(8) where (now - ev.startedAt) < 2700 {
            guard let t = tracksByID[ev.trackID] else { continue }
            let aKey = normalized(t.artist)
            let toks = tokens(for: t)
            if ev.completionRatio >= 0.70 {
                sessionLikedArtists[aKey, default: 0] += 1.0
                for tok in toks { sessionLikedTokens[tok, default: 0] += 1.0 }
            } else if ev.wasSkipped && ev.listenedDuration < 15 && (now - ev.startedAt) < 1200 {
                recentSkippedArtists.insert(aKey)
                for tok in toks { recentSkippedTokens.insert(tok) }
            }
        }

        // Long-term artist, token, and language script affinity
        var artistAffinity: [String: Double] = [:]
        var tokenAffinity: [String: Double] = [:]
        var scriptAffinity: [LanguageScript: Double] = [:]
        var likedDurations: [Double] = []

        for track in candidates {
            let keyArtist = normalized(extractRealArtistFromTitle(track.title, fallbackArtist: track.artist))
            let artistParts = splitArtists(keyArtist).map { normalized($0) }
            var weight = 0.0
            if feedback[track.id] == .liked {
                weight += 4.5
                if track.duration > 30 && track.duration < 600 {
                    likedDurations.append(track.duration)
                }
            }
            if playlistTrackIDs.contains(track.id) {
                weight += 3.0
            }
            if artistParts.contains(where: { followedArtists.contains($0) }) {
                weight += 5.0
            }
            weight += min(4.5, Double(completions[track.id] ?? 0) * 1.5)
            weight -= Double(earlySkips[track.id] ?? 0) * 1.5
            if weight != 0 {
                for aPart in (artistParts.isEmpty ? [keyArtist] : artistParts) {
                    artistAffinity[aPart, default: 0] += weight
                }
                for tok in tokens(for: track) {
                    tokenAffinity[tok, default: 0] += weight
                }
                if weight > 0 {
                    scriptAffinity[detectScript(for: track), default: 0] += weight
                }
            }
        }

        let maxArtist = max(artistAffinity.values.max() ?? 1.0, 1.0)
        let maxToken = max(tokenAffinity.values.max() ?? 1.0, 1.0)
        let seedTokens = seedTrack.map { Set(tokens(for: $0)) } ?? []
        let seedArtist = seedTrack.map { normalized($0.artist) } ?? ""
        let targetScript: LanguageScript = seedTrack.map { detectScript(for: $0) }
            ?? (scriptAffinity.max { $0.value < $1.value }?.key ?? .mixed)

        let targetDuration: Double? = seedTrack?.duration ?? (likedDurations.isEmpty ? nil : likedDurations.sorted()[likedDurations.count / 2])

        var scored: [(track: Track, score: Double, isDiscovery: Bool)] = []
        scored.reserveCapacity(candidates.count)

        for track in candidates {
            if mode == .similar, let seed = seedTrack, track.id == seed.id {
                continue
            }

            let fb = feedback[track.id] ?? .neutral
            let comp = Double(completions[track.id] ?? 0)
            let skips = Double(earlySkips[track.id] ?? 0)
            let plays = playCounts[track.id] ?? 0
            let lastTime = lastPlayedAt[track.id] ?? 0
            let hoursSincePlayed = lastTime > 0 ? (now - lastTime) / 3600.0 : 9999.0

            let realArtist = extractRealArtistFromTitle(track.title, fallbackArtist: track.artist)
            let artistKey = normalized(realArtist)
            let artistParts = splitArtists(realArtist).map { normalized($0) }
            let artistLookupPool = artistParts.isEmpty ? [artistKey] : artistParts
            let bestArtistWeight = artistLookupPool.map { artistAffinity[$0] ?? 0 }.max() ?? 0
            let normArtist = max(0, bestArtistWeight / maxArtist)
            let trackToks = tokens(for: track)
            let normGenre: Double
            if trackToks.isEmpty {
                normGenre = 0.22
            } else {
                let sum = trackToks.reduce(0.0) { $0 + max(0, (tokenAffinity[$1] ?? 0) / maxToken) }
                normGenre = min(1.0, sum / Double(trackToks.count))
            }

            let baseTaste: Double = fb == .liked ? 0.65 : (playlistTrackIDs.contains(track.id) ? 0.45 : 0.18)
            let tasteAffinity = min(1.0, baseTaste + min(0.35, comp * 0.08))
            let novelty: Double = hoursSincePlayed > 72 ? 1.0 : (hoursSincePlayed > 24 ? 0.60 : 0.10)
            let skipPenalty = min(0.85, skips * 0.24)
            let repetitionPenalty: Double = hoursSincePlayed < 2.0 ? 0.95 : (hoursSincePlayed < 12.0 ? 0.35 : 0.0)

            let trackScript = detectScript(for: track)
            let scriptMatchBonus: Double = (targetScript != .mixed && trackScript == targetScript) ? 0.14 : 0.0

            var sessionMomentum = 0.0
            if sessionLikedArtists[artistKey] != nil { sessionMomentum += 0.10 }
            if !trackToks.isEmpty {
                let hit = trackToks.filter { sessionLikedTokens[$0] != nil }.count
                sessionMomentum += min(0.12, Double(hit) * 0.04)
            }
            if recentSkippedArtists.contains(artistKey) {
                sessionMomentum -= 0.25
            } else if !trackToks.isEmpty && !recentSkippedTokens.isEmpty {
                let skipOverlap = trackToks.filter { recentSkippedTokens.contains($0) }.count
                if skipOverlap >= 2 { sessionMomentum -= 0.12 }
            }

            var durationFit = 0.0
            if let refDur = targetDuration, refDur > 20, track.duration > 20 {
                let ratio = abs(track.duration - refDur) / max(refDur, 60)
                if ratio < 0.35 { durationFit = 0.05 }
                else if track.duration > 660 { durationFit = -0.25 } // penalize long mixes
            }

            var contextFit = 0.28
            if seedTrack != nil {
                let sameArtist = artistKey == seedArtist
                let overlap = seedTokens.isEmpty ? 0.0 : Double(seedTokens.intersection(Set(trackToks)).count) / Double(seedTokens.count)
                contextFit = (sameArtist ? 0.55 : 0.0) + overlap * 0.45
            }

            var finalScore: Double
            switch mode {
            case .myWave:
                finalScore =
                    0.26 * tasteAffinity +
                    0.20 * normArtist +
                    0.20 * normGenre +
                    0.12 * contextFit +
                    0.14 * novelty +
                    scriptMatchBonus +
                    sessionMomentum +
                    durationFit -
                    skipPenalty -
                    repetitionPenalty
            case .forgotten:
                let loved = (fb == .liked || comp >= 2) ? 1.0 : 0.2
                let ageBoost = min(1.0, hoursSincePlayed / (24.0 * 14.0))
                finalScore = loved * 0.6 + ageBoost * 0.4 + scriptMatchBonus - repetitionPenalty
            case .discovery:
                let rarity = plays == 0 ? 1.0 : 1.0 / Double(plays + 1)
                finalScore = rarity * 0.60 + normArtist * 0.20 + normGenre * 0.15 + scriptMatchBonus - skipPenalty
            case .similar:
                finalScore = contextFit * 0.60 + normArtist * 0.20 + tasteAffinity * 0.15 + scriptMatchBonus - repetitionPenalty
            }

            finalScore += Double.random(in: -0.06...0.06)
            scored.append((track, finalScore, plays <= 1))
        }

        scored.sort { $0.score > $1.score }

        var pool: [Track] = []
        if mode == .myWave && scored.count > 10 {
            let familiarRatio = moreDiscovery ? 0.05 : 0.25
            let coreCount = max(1, Int(Double(limit) * familiarRatio))
            let core = scored.prefix(coreCount * 2).map(\.track)
            let discovery = scored.filter(\.isDiscovery).shuffled().prefix(limit)
            pool = interleaveWithCooldown(primary: Array(core), secondary: Array(discovery.map(\.track)), limit: limit)
        } else {
            pool = applyArtistCooldown(tracks: scored.map(\.track), limit: limit)
        }

        if mode == .similar, let seed = seedTrack {
            return [seed] + pool
        }
        return pool
    }

    // MARK: - Online Discovery (My Wave 2.0)

    func splitArtists(_ raw: String) -> [String] {
        var cleaned = raw.replacingOccurrences(of: "\u{00A0}", with: " ")
        let regexSeparators = [
            #"\s+(?:feat\.?|ft\.?|featuring|with|vs\.?)\s+"#,
            #"\s+[xX×]\s+"#
        ]
        for pattern in regexSeparators {
            if let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                cleaned = rx.stringByReplacingMatches(
                    in: cleaned,
                    range: NSRange(cleaned.startIndex..., in: cleaned),
                    withTemplate: ", "
                )
            }
        }
        let plainSeparators = [", ", " & ", "; "]
        var parts = [cleaned]
        for sep in plainSeparators {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        var seen = Set<String>()
        var result: [String] = []
        for p in parts {
            let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = normalized(trimmed)
            guard !key.isEmpty,
                  key != "неизвестный исполнитель",
                  key != "unknown artist",
                  key != "soundcloud artist",
                  seen.insert(key).inserted else {
                continue
            }
            result.append(trimmed)
        }
        return result
    }

    func extractRealArtistFromTitle(_ title: String, fallbackArtist: String) -> String {
        let versionKeywords = [
            "remix", "edit", "remaster", "live", "acoustic", "instrumental",
            "slowed", "reverb", "sped up", "speed up", "version", "mix", "pt.", "part "
        ]
        for sep in [" — ", " – ", " - "] {
            if let range = title.range(of: sep) {
                let left = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(title[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rightLower = right.lowercased()
                let isVersionSuffix = versionKeywords.contains { rightLower.contains($0) }
                    || right.allSatisfy(\.isNumber)
                if left.count >= 2 && right.count >= 2 && !isVersionSuffix {
                    return left
                }
            }
        }
        return fallbackArtist
    }

    func buildTasteProfile(allTracks: [Track], seedTrack: Track? = nil) -> WaveTasteProfile {
        let feedback = DatabaseManager.shared.fetchAllFeedback()
        let events = DatabaseManager.shared.fetchListeningEvents(limit: 1200)
        let followedMap = DatabaseManager.shared.fetchFollowedArtistDisplayNames()
        let followedSet = Set(followedMap.keys)
        let playlistTrackIDs = DatabaseManager.shared.fetchPlaylistTrackIDs()

        var completions: [String: Int] = [:]
        var earlySkips: [String: Int] = [:]
        for ev in events {
            if ev.completionRatio >= 0.72 {
                completions[ev.trackID, default: 0] += 1
            } else if ev.wasSkipped && (ev.listenedDuration < 18 || ev.completionRatio < 0.25) {
                earlySkips[ev.trackID, default: 0] += 1
            }
        }

        var artistScores: [String: (display: String, score: Double)] = [:]
        for (fKey, fDisplay) in followedMap {
            artistScores[fKey] = (fDisplay, 5.0)
        }

        var genreScores: [String: Double] = [:]
        var scriptScores: [LanguageScript: Double] = [:]
        var existingPairs = Set<String>()
        var existingNormKeys = Set<String>()
        var dislikedPairs = Set<String>()
        var knownArtistsNormalized = followedSet
        var editTagCount = 0

        var seedCandidates: [(track: Track, priority: Double)] = []

        for t in allTracks {
            let pair = "\(t.sourceID):\(t.remoteID)"
            existingPairs.insert(pair)
            existingNormKeys.insert("\(normalized(t.artist))::\(normalized(t.title))")

            let fb = feedback[t.id] ?? .neutral
            let isLiked = (fb == .liked)
            let isInPlaylist = playlistTrackIDs.contains(t.id)

            let realArtist = extractRealArtistFromTitle(t.title, fallbackArtist: t.artist)
            var trackArtists = splitArtists(realArtist)
            if normalized(realArtist) != normalized(t.artist) {
                for a in splitArtists(t.artist) where !trackArtists.contains(where: { normalized($0) == normalized(a) }) {
                    trackArtists.append(a)
                }
            }

            if fb == .disliked {
                dislikedPairs.insert(pair)
                for a in trackArtists {
                    let aKey = normalized(a)
                    let prev = artistScores[aKey]?.score ?? 0
                    artistScores[aKey] = (a, prev - 3.0)
                }
                continue
            }

            // Temporary wave discovery without like or playlist membership has 0.0 weight
            if t.isDiscovery && !isLiked && !isInPlaylist {
                continue
            }

            let rawLower = t.title.lowercased()
            if noiseEditKeywords.contains(where: { rawLower.contains($0) }) && isLiked {
                editTagCount += 1
            }

            var w = 0.0
            if isLiked { w += 4.5 }
            if isInPlaylist { w += 3.0 }
            w += min(4.5, Double(completions[t.id] ?? 0) * 1.5)
            w -= Double(earlySkips[t.id] ?? 0) * 1.5

            if w > 0 {
                for a in trackArtists {
                    let aKey = normalized(a)
                    knownArtistsNormalized.insert(aKey)
                    let prev = artistScores[aKey]?.score ?? 0
                    artistScores[aKey] = (artistScores[aKey]?.display ?? a, prev + w)
                }
                for tok in tokens(for: t) {
                    genreScores[tok, default: 0] += w
                }
                scriptScores[detectScript(for: t), default: 0] += w
            } else if isInPlaylist || isLiked {
                for a in trackArtists {
                    knownArtistsNormalized.insert(normalized(a))
                }
            }

            if t.canStream && t.id != seedTrack?.id {
                let isFollowed = trackArtists.contains { followedSet.contains(normalized($0)) }
                var seedPriority = 0.0
                if isLiked { seedPriority += 4.5 }
                if isInPlaylist { seedPriority += 3.0 }
                if isFollowed { seedPriority += 5.0 }
                seedPriority += min(3.0, Double(completions[t.id] ?? 0))
                seedPriority -= Double(earlySkips[t.id] ?? 0) * 1.5
                seedPriority += Double.random(in: 0...0.6)
                seedCandidates.append((t, seedPriority))
            }
        }

        let topArtists = artistScores.values
            .filter { $0.score > 0 }
            .sorted { $0.score > $1.score }
            .prefix(6)
            .map(\.display)

        let topGenres = genreScores
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map(\.key)

        let dominantScript: LanguageScript
        if let s = seedTrack {
            dominantScript = detectScript(for: s)
        } else {
            let cyrWeight = scriptScores[.cyrillic] ?? 0
            let latWeight = scriptScores[.latin] ?? 0
            if cyrWeight > 0 && cyrWeight >= latWeight * 0.65 {
                dominantScript = .cyrillic
            } else if latWeight > 0 {
                dominantScript = .latin
            } else {
                dominantScript = .mixed
            }
        }

        var seeds: [Track] = []
        if let s = seedTrack, s.canStream {
            seeds.append(s)
        }
        seedCandidates.sort { $0.priority > $1.priority }
        for cand in seedCandidates.prefix(5) {
            seeds.append(cand.track)
        }

        return WaveTasteProfile(
            topArtists: topArtists,
            topGenres: topGenres,
            dominantScript: dominantScript,
            seedTracks: seeds,
            existingSourcePairs: existingPairs,
            existingNormalizedKeys: existingNormKeys,
            dislikedSourcePairs: dislikedPairs,
            followedArtists: followedSet,
            followedArtistDisplayNames: Array(followedMap.values),
            knownArtistsNormalized: knownArtistsNormalized,
            playlistTrackIDs: playlistTrackIDs,
            allowsEditTags: editTagCount >= 3
        )
    }

    func fetchOnlineDiscoveries(profile: WaveTasteProfile, limit: Int = 18) async -> [RemoteTrack] {
        var collected: [RemoteTrack] = []

        // Build 2-3 favorite / followed artists for strict artist search
        var artistQueries: [String] = []
        var seenArtistKeys = Set<String>()
        for name in profile.followedArtistDisplayNames + profile.topArtists {
            let key = normalized(name)
            if !key.isEmpty && seenArtistKeys.insert(key).inserted {
                artistQueries.append(name)
            }
            if artistQueries.count >= 3 { break }
        }

        await withTaskGroup(of: [RemoteTrack].self) { group in
            // 1. Related playable tracks from top 3 seed tracks (liked + playlists + followed)
            for seed in profile.seedTracks.prefix(3) {
                group.addTask {
                    if seed.sourceID == "soundcloud" {
                        return (try? await ProviderRegistry.shared.soundCloud.relatedPlayableTracks(trackID: seed.remoteID, limit: 25)) ?? []
                    }
                    guard let provider = ProviderRegistry.shared.provider(for: seed.sourceID) else { return [] }
                    return (try? await provider.relatedTracks(trackID: seed.remoteID)) ?? []
                }
            }

            // 2. Search candidates for 2-3 favorite / followed artists with strict name matching
            for artist in artistQueries {
                group.addTask {
                    let cands = (try? await ProviderRegistry.shared.soundCloud.searchCandidates(query: artist, limit: 20)) ?? []
                    let filtered = cands.filter { cand in
                        guard !cand.isSnippedOrPreview,
                              cand.hasCompatibleNonOpusFormat,
                              cand.policy != "BLOCK" else {
                            return false
                        }
                        return self.isStrictArtistMatch(track: cand.track, targetArtist: artist)
                    }
                    return Array(filtered.prefix(12).map(\.track))
                }
            }

            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }

        return rankOnlineDiscoveries(collected, profile: profile, limit: limit)
    }

    private func isStrictArtistMatch(track: RemoteTrack, targetArtist: String) -> Bool {
        let targetNorm = normalized(targetArtist)
        guard !targetNorm.isEmpty else { return false }
        let realArtist = extractRealArtistFromTitle(track.title, fallbackArtist: track.artist)
        let candidateParts = splitArtists(realArtist) + splitArtists(track.artist)
        return candidateParts.contains { part in
            let pNorm = normalized(part)
            return pNorm == targetNorm
        }
    }

    private func rankOnlineDiscoveries(_ raw: [RemoteTrack], profile: WaveTasteProfile, limit: Int) -> [RemoteTrack] {
        var seenIDs = Set<String>()
        var seenNormKeys = Set<String>()
        var scored: [(track: RemoteTrack, score: Double)] = []

        let topArtistSet = Set(profile.topArtists.map { normalized($0) })
        let topGenreSet = Set(profile.topGenres)

        for rt in raw {
            let pair = "\(rt.sourceID):\(rt.remoteID)"
            let normKey = "\(normalized(rt.artist))::\(normalized(rt.title))"
            guard !profile.existingSourcePairs.contains(pair),
                  !profile.existingNormalizedKeys.contains(normKey),
                  !profile.dislikedSourcePairs.contains(pair),
                  seenIDs.insert(pair).inserted,
                  seenNormKeys.insert(normKey).inserted else {
                continue
            }

            if rt.duration > 0 && (rt.duration < 42 || rt.duration > 660) {
                continue
            }

            let lowerTitle = rt.title.lowercased()
            if !profile.allowsEditTags && noiseEditKeywords.contains(where: { lowerTitle.contains($0) }) {
                continue
            }

            let realArtist = extractRealArtistFromTitle(rt.title, fallbackArtist: rt.artist)
            let rtArtistParts = splitArtists(realArtist) + splitArtists(rt.artist)
            let rtArtistNorms = Set(rtArtistParts.map { normalized($0) })
            let isKnownArtist = rtArtistNorms.contains { profile.knownArtistsNormalized.contains($0) }

            let rtScript = detectScript(title: rt.title, artist: rt.artist, genre: rt.genre)
            if profile.dominantScript == .cyrillic && rtScript != .cyrillic && !isKnownArtist {
                continue
            }

            var score = 0.25

            // Language / script coherence
            if profile.dominantScript != .mixed {
                if rtScript == profile.dominantScript {
                    score += 0.35
                } else if rtScript != .mixed {
                    score -= 0.20
                }
            }

            // Followed / top / known artist match
            if rtArtistNorms.contains(where: { profile.followedArtists.contains($0) }) {
                score += 0.45
            } else if rtArtistNorms.contains(where: { topArtistSet.contains($0) }) || isKnownArtist {
                score += 0.32
            }

            // Genre / tag overlap
            let rtToks = Set(tokenize("\(rt.genre) \(rt.tags)"))
            if !topGenreSet.isEmpty && !rtToks.isEmpty {
                let overlap = topGenreSet.intersection(rtToks).count
                score += min(0.25, Double(overlap) * 0.10)
            }

            score += Double.random(in: -0.06...0.06)
            scored.append((rt, score))
        }

        scored.sort { $0.score > $1.score }
        return applyRemoteArtistCooldown(tracks: scored.map(\.track), limit: limit)
    }

    // MARK: - Helpers & Cooldowns

    func detectScript(for track: Track) -> LanguageScript {
        detectScript(title: track.title, artist: track.artist, genre: track.genre)
    }

    func detectScript(title: String, artist: String, genre: String) -> LanguageScript {
        // Completely ignore `genre` so Cyrillic music tagged with English genres stays .cyrillic
        let sample = "\(title) \(artist)"
        var cyr = 0
        var lat = 0
        for scalar in sample.unicodeScalars {
            let v = scalar.value
            if (0x0400...0x04FF).contains(v) {
                cyr += 1
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) {
                lat += 1
            }
        }
        if cyr >= 2 { return .cyrillic }
        if lat >= 3 { return .latin }
        return .mixed
    }

    private func interleaveWithCooldown(primary: [Track], secondary: [Track], limit: Int) -> [Track] {
        var combined: [Track] = []
        var usedIDs = Set<String>()
        var pIdx = 0
        var sIdx = 0
        var recentArtists: [String] = []

        func pickNext(from list: [Track], index: inout Int) -> Track? {
            var fallback: Track?
            var fallbackIdx: Int?
            while index < list.count {
                let candidate = list[index]
                index += 1
                if usedIDs.contains(candidate.id) { continue }
                let artistKey = normalized(candidate.artist)
                if !recentArtists.contains(artistKey) {
                    return candidate
                }
                if fallback == nil {
                    fallback = candidate
                    fallbackIdx = index
                }
            }
            if let fb = fallback {
                if let fi = fallbackIdx { index = fi }
                return fb
            }
            return nil
        }

        while combined.count < limit {
            let useDiscovery = (combined.count % 5 == 4) && sIdx < secondary.count
            let chosen: Track?
            if useDiscovery {
                chosen = pickNext(from: secondary, index: &sIdx) ?? pickNext(from: primary, index: &pIdx)
            } else {
                chosen = pickNext(from: primary, index: &pIdx) ?? pickNext(from: secondary, index: &sIdx)
            }
            guard let track = chosen else { break }
            usedIDs.insert(track.id)
            combined.append(track)
            recentArtists.append(normalized(track.artist))
            if recentArtists.count > 2 { recentArtists.removeFirst() }
        }
        return combined
    }

    private func applyArtistCooldown(tracks: [Track], limit: Int) -> [Track] {
        var result: [Track] = []
        var remaining = tracks
        var recentArtists: [String] = []

        while result.count < limit && !remaining.isEmpty {
            if let idx = remaining.firstIndex(where: { !recentArtists.contains(normalized($0.artist)) }) {
                let chosen = remaining.remove(at: idx)
                result.append(chosen)
                recentArtists.append(normalized(chosen.artist))
            } else {
                let chosen = remaining.removeFirst()
                result.append(chosen)
                recentArtists.append(normalized(chosen.artist))
            }
            if recentArtists.count > 2 { recentArtists.removeFirst() }
        }
        return result
    }

    private func applyRemoteArtistCooldown(tracks: [RemoteTrack], limit: Int) -> [RemoteTrack] {
        var result: [RemoteTrack] = []
        var remaining = tracks
        var recentArtists: [String] = []

        while result.count < limit && !remaining.isEmpty {
            if let idx = remaining.firstIndex(where: { !recentArtists.contains(normalized($0.artist)) }) {
                let chosen = remaining.remove(at: idx)
                result.append(chosen)
                recentArtists.append(normalized(chosen.artist))
            } else {
                let chosen = remaining.removeFirst()
                result.append(chosen)
                recentArtists.append(normalized(chosen.artist))
            }
            if recentArtists.count > 2 { recentArtists.removeFirst() }
        }
        return result
    }

    private func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func tokens(for track: Track) -> [String] {
        tokenize("\(track.genre) \(track.tags)")
    }

    private func tokenize(_ raw: String) -> [String] {
        raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
    }
}
