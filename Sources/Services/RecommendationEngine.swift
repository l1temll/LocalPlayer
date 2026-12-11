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
        limit: Int = 50
    ) -> [Track] {
        let feedback = DatabaseManager.shared.fetchAllFeedback()
        let events = DatabaseManager.shared.fetchListeningEvents(limit: 2000)

        let candidates = allTracks.filter { track in
            if offlineOnly && !track.isAvailableOffline { return false }
            if feedback[track.id] == .disliked { return false }
            return true
        }
        guard !candidates.isEmpty else { return [] }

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
            let keyArtist = normalized(track.artist)
            var weight = 0.0
            if feedback[track.id] == .liked {
                weight += 3.2
                if track.duration > 30 && track.duration < 600 {
                    likedDurations.append(track.duration)
                }
            }
            weight += Double(completions[track.id] ?? 0) * 1.25
            weight -= Double(earlySkips[track.id] ?? 0) * 1.15
            if weight != 0 {
                artistAffinity[keyArtist, default: 0] += weight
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

            let artistKey = normalized(track.artist)
            let normArtist = max(0, (artistAffinity[artistKey] ?? 0) / maxArtist)
            let trackToks = tokens(for: track)
            let normGenre: Double
            if trackToks.isEmpty {
                normGenre = 0.22
            } else {
                let sum = trackToks.reduce(0.0) { $0 + max(0, (tokenAffinity[$1] ?? 0) / maxToken) }
                normGenre = min(1.0, sum / Double(trackToks.count))
            }

            let tasteAffinity = min(1.0, (fb == .liked ? 0.65 : 0.20) + min(0.35, comp * 0.08))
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
            let coreCount = Int(Double(limit) * 0.80)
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

    // MARK: - Online Discovery (Spotify-like My Wave)

    func buildTasteProfile(allTracks: [Track], seedTrack: Track? = nil) -> WaveTasteProfile {
        let feedback = DatabaseManager.shared.fetchAllFeedback()
        let events = DatabaseManager.shared.fetchListeningEvents(limit: 1200)

        var completions: [String: Int] = [:]
        var earlySkips: [String: Int] = [:]
        for ev in events {
            if ev.completionRatio >= 0.72 { completions[ev.trackID, default: 0] += 1 }
            else if ev.wasSkipped && ev.listenedDuration < 18 { earlySkips[ev.trackID, default: 0] += 1 }
        }

        var artistScores: [String: (display: String, score: Double)] = [:]
        var genreScores: [String: Double] = [:]
        var scriptScores: [LanguageScript: Double] = [:]
        var existingPairs = Set<String>()
        var existingNormKeys = Set<String>()
        var dislikedPairs = Set<String>()
        var editTagCount = 0

        for t in allTracks {
            let pair = "\(t.sourceID):\(t.remoteID)"
            existingPairs.insert(pair)
            existingNormKeys.insert("\(normalized(t.artist))::\(normalized(t.title))")
            if feedback[t.id] == .disliked {
                dislikedPairs.insert(pair)
                continue
            }

            let rawLower = t.title.lowercased()
            if noiseEditKeywords.contains(where: { rawLower.contains($0) }) && feedback[t.id] == .liked {
                editTagCount += 1
            }

            var w = 0.5
            if feedback[t.id] == .liked { w += 4.0 }
            w += Double(completions[t.id] ?? 0) * 1.5
            w -= Double(earlySkips[t.id] ?? 0) * 1.2

            let aKey = normalized(t.artist)
            if !aKey.isEmpty && aKey != "неизвестный исполнитель" && aKey != "unknown artist" {
                let prev = artistScores[aKey]?.score ?? 0
                artistScores[aKey] = (t.artist, prev + max(0, w))
            }

            if w > 0 {
                for tok in tokens(for: t) {
                    genreScores[tok, default: 0] += w
                }
                scriptScores[detectScript(for: t), default: 0] += w
            }
        }

        let topArtists = artistScores.values
            .sorted { $0.score > $1.score }
            .prefix(5)
            .map(\.display)

        let topGenres = genreScores
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map(\.key)

        let dominantScript: LanguageScript = seedTrack.map { detectScript(for: $0) }
            ?? (scriptScores.max { $0.value < $1.value }?.key ?? .mixed)

        var seeds: [Track] = []
        if let s = seedTrack, s.sourceID == "soundcloud" {
            seeds.append(s)
        }
        let streamableLiked = allTracks
            .filter { $0.sourceID == "soundcloud" && feedback[$0.id] == .liked && $0.id != seedTrack?.id }
            .shuffled()
            .prefix(3)
        seeds.append(contentsOf: streamableLiked)
        if seeds.isEmpty {
            seeds.append(contentsOf: allTracks.filter { $0.sourceID == "soundcloud" }.shuffled().prefix(3))
        }

        return WaveTasteProfile(
            topArtists: topArtists,
            topGenres: topGenres,
            dominantScript: dominantScript,
            seedTracks: seeds,
            existingSourcePairs: existingPairs,
            existingNormalizedKeys: existingNormKeys,
            dislikedSourcePairs: dislikedPairs,
            allowsEditTags: editTagCount >= 3
        )
    }

    func fetchOnlineDiscoveries(profile: WaveTasteProfile, limit: Int = 18) async -> [RemoteTrack] {
        var collected: [RemoteTrack] = []

        await withTaskGroup(of: [RemoteTrack].self) { group in
            // 1. Related tracks from seed / liked songs
            for seed in profile.seedTracks.prefix(2) {
                group.addTask {
                    guard let provider = ProviderRegistry.shared.provider(for: seed.sourceID) else { return [] }
                    return (try? await provider.relatedTracks(trackID: seed.remoteID)) ?? []
                }
            }

            // 2. Fresh tracks from user's top favorite artists
            let pickedArtists = Array(profile.topArtists.prefix(3).shuffled().prefix(2))
            for artist in pickedArtists {
                group.addTask {
                    let sc = (try? await ProviderRegistry.shared.soundCloud.searchPage(query: artist, cursor: nil))?.tracks ?? []
                    let filteredSC = sc.filter { self.normalized($0.artist).contains(self.normalized(artist)) || self.normalized($0.title).contains(self.normalized(artist)) }
                    return Array(filteredSC.prefix(12))
                }
            }

            // 3. Genre + language discovery
            if let genre = profile.topGenres.first {
                let genreQuery = profile.dominantScript == .cyrillic ? "\(genre) ру" : genre
                group.addTask {
                    let sc = (try? await ProviderRegistry.shared.soundCloud.searchPage(query: genreQuery, cursor: nil))?.tracks ?? []
                    return Array(sc.prefix(15))
                }
            }

            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }

        return rankOnlineDiscoveries(collected, profile: profile, limit: limit)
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

            var score = 0.25

            // Language / script coherence
            let rtScript = detectScript(title: rt.title, artist: rt.artist, genre: rt.genre)
            if profile.dominantScript != .mixed {
                if rtScript == profile.dominantScript {
                    score += 0.35
                } else if rtScript != .mixed {
                    score -= 0.20
                }
            }

            // Top artist match
            let rtArtistNorm = normalized(rt.artist)
            if topArtistSet.contains(where: { rtArtistNorm.contains($0) || $0.contains(rtArtistNorm) }) {
                score += 0.35
            }

            // Genre / tag overlap
            let rtToks = Set(tokenize("\(rt.genre) \(rt.tags)"))
            if !topGenreSet.isEmpty && !rtToks.isEmpty {
                let overlap = topGenreSet.intersection(rtToks).count
                score += min(0.30, Double(overlap) * 0.12)
            }

            score += Double.random(in: -0.08...0.08)
            scored.append((rt, score))
        }

        scored.sort { $0.score > $1.score }
        return applyRemoteArtistCooldown(tracks: scored.map(\.track), limit: limit)
    }

    // MARK: - Helpers & Cooldowns

    private func detectScript(for track: Track) -> LanguageScript {
        detectScript(title: track.title, artist: track.artist, genre: track.genre)
    }

    private func detectScript(title: String, artist: String, genre: String) -> LanguageScript {
        let sample = "\(title) \(artist) \(genre)"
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
        let total = cyr + lat
        guard total >= 3 else { return .mixed }
        let cyrRatio = Double(cyr) / Double(total)
        if cyrRatio >= 0.45 { return .cyrillic }
        if cyrRatio <= 0.15 { return .latin }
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
