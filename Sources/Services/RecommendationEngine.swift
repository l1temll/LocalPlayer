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
    let dislikedDedupKeys: Set<String>
    let followedArtists: Set<String>
    let followedArtistDisplayNames: [String]
    let knownArtistsNormalized: Set<String>
    let reuploaderKeys: Set<String>
    let playlistTrackIDs: Set<String>
    let allowedVersionTags: Set<String>
}

final class RecommendationEngine: Sendable {
    static let shared = RecommendationEngine()

    private let stopWords: Set<String> = [
        "music", "official", "audio", "video", "feat", "prod", "remaster", "remastered",
        "explicit", "lyrics", "lyric", "free", "type", "beat", "single", "album",
        "version", "edit", "track", "song", "sound", "soundcloud", "youtube", "the", "and"
    ]

    private let penalizedVersionTags: Set<String> = ["slowed", "sped_up", "snippet", "live"]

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
        let reuploaderKeys = DatabaseManager.shared.fetchReuploaderUploaderKeys()

        var dislikedDedupKeys = Set<String>()
        var dislikedSourcePairs = Set<String>()
        for t in allTracks where feedback[t.id] == .disliked {
            dislikedSourcePairs.insert("\(t.sourceID):\(t.remoteID)")
            let dKey = t.dedupKey
            if !dKey.isEmpty && dKey != "|" {
                dislikedDedupKeys.insert(dKey)
            }
        }

        let allAvailable = allTracks.filter { track in
            if offlineOnly && !track.isAvailableOffline { return false }
            if feedback[track.id] == .disliked { return false }
            if dislikedSourcePairs.contains("\(track.sourceID):\(track.remoteID)") { return false }
            let dKey = track.dedupKey
            if !dKey.isEmpty && dKey != "|" && dislikedDedupKeys.contains(dKey) { return false }
            return true
        }
        guard !allAvailable.isEmpty else { return [] }

        let candidates = allAvailable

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

        // Track which version tags (slowed/sped_up/snippet/live) the user regularly finishes or likes
        var versionCompletions: [String: Int] = [:]
        var versionLikes: [String: Int] = [:]
        for t in allTracks {
            guard let vTag = t.versionTag, penalizedVersionTags.contains(vTag) else { continue }
            if (completions[t.id] ?? 0) > 0 {
                versionCompletions[vTag, default: 0] += completions[t.id] ?? 0
            }
            if feedback[t.id] == .liked {
                versionLikes[vTag, default: 0] += 1
            }
        }
        let allowedVersionTags = Set(
            penalizedVersionTags.filter { tag in
                (versionCompletions[tag] ?? 0) >= 3 || (versionLikes[tag] ?? 0) >= 2
            }
        )

        // Recently played dedupKeys to prevent duplicate reuploads from replaying back-to-back
        var recentDedupKeys = Set<String>()
        for ev in events.prefix(20) where (now - ev.startedAt) < 7200 {
            if let t = tracksByID[ev.trackID] {
                recentDedupKeys.insert(t.dedupKey)
            }
        }

        // Session momentum from the last 8 events (last 45 min)
        var sessionLikedArtists: [String: Double] = [:]
        var sessionLikedTokens: [String: Double] = [:]
        var recentSkippedArtists = Set<String>()
        var recentSkippedTokens = Set<String>()

        for ev in events.prefix(8) where (now - ev.startedAt) < 2700 {
            guard let t = tracksByID[ev.trackID] else { continue }
            let aKey = t.effectiveArtistKey
            let toks = tokens(for: t)
            if ev.completionRatio >= 0.70 {
                if !aKey.isEmpty && !reuploaderKeys.contains(aKey) {
                    sessionLikedArtists[aKey, default: 0] += 1.0
                }
                for tok in toks { sessionLikedTokens[tok, default: 0] += 1.0 }
            } else if ev.wasSkipped && ev.listenedDuration < 15 && (now - ev.startedAt) < 1200 {
                if !aKey.isEmpty && !reuploaderKeys.contains(aKey) {
                    recentSkippedArtists.insert(aKey)
                }
                for tok in toks { recentSkippedTokens.insert(tok) }
            }
        }

        // Long-term artist (strictly by artist_key + reduced featured weight), token, and script affinity
        var artistAffinity: [String: Double] = [:]
        var tokenAffinity: [String: Double] = [:]
        var scriptAffinity: [LanguageScript: Double] = [:]
        var likedDurations: [Double] = []

        for track in allTracks {
            let pKey = track.effectiveArtistKey
            let validPrimary = (!pKey.isEmpty && !reuploaderKeys.contains(pKey)) ? pKey : nil
            let validFeatured = track.featuredArtistKeys.filter { !$0.isEmpty && !reuploaderKeys.contains($0) }

            var weight = 0.0
            let fb = feedback[track.id] ?? .neutral
            if fb == .disliked {
                weight -= 3.5
            } else {
                if fb == .liked {
                    weight += 4.5
                    if track.duration > 30 && track.duration < 600 {
                        likedDurations.append(track.duration)
                    }
                }
                if playlistTrackIDs.contains(track.id) {
                    weight += 3.0
                }
                if let pk = validPrimary, followedArtists.contains(pk) {
                    weight += 5.0
                } else if validFeatured.contains(where: { followedArtists.contains($0) }) {
                    weight += 2.5
                }
            }
            weight += min(4.5, Double(completions[track.id] ?? 0) * 1.5)
            weight -= Double(earlySkips[track.id] ?? 0) * 1.5

            if weight != 0 {
                if let pk = validPrimary {
                    artistAffinity[pk, default: 0] += weight
                }
                for fk in validFeatured {
                    artistAffinity[fk, default: 0] += weight * 0.45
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
        let seedArtistKey = seedTrack?.effectiveArtistKey ?? ""
        let targetScript: LanguageScript = seedTrack.map { detectScript(for: $0) }
            ?? (scriptAffinity.max { $0.value < $1.value }?.key ?? .mixed)

        let likedMedianDuration: Double? = likedDurations.isEmpty ? nil : likedDurations.sorted()[likedDurations.count / 2]
        let targetDuration: Double? = {
            if let sd = seedTrack?.duration, sd > 0 { return sd }
            return likedMedianDuration
        }()

        var scored: [(track: Track, score: Double, isDiscovery: Bool)] = []
        scored.reserveCapacity(candidates.count)

        for track in candidates {
            if mode == .similar, let seed = seedTrack,
               (track.id == seed.id || (track.dedupKey != "|" && track.dedupKey == seed.dedupKey)) {
                continue
            }

            let fb = feedback[track.id] ?? .neutral
            let comp = Double(completions[track.id] ?? 0)
            let skips = Double(earlySkips[track.id] ?? 0)
            let plays = playCounts[track.id] ?? 0
            let lastTime = lastPlayedAt[track.id] ?? 0
            let hoursSincePlayed = lastTime > 0 ? (now - lastTime) / 3600.0 : 9999.0

            let pKey = track.effectiveArtistKey
            let fKeys = track.featuredArtistKeys.filter { !$0.isEmpty && !reuploaderKeys.contains($0) }

            let primaryWeight = (!pKey.isEmpty && !reuploaderKeys.contains(pKey)) ? (artistAffinity[pKey] ?? 0) : 0
            let featuredWeight = fKeys.map { (artistAffinity[$0] ?? 0) * 0.7 }.max() ?? 0
            let bestArtistWeight = max(primaryWeight, featuredWeight)
            let normArtist = max(0, bestArtistWeight / maxArtist)

            let trackToks = tokens(for: track)
            let normGenre: Double
            if trackToks.isEmpty {
                normGenre = 0.22
            } else {
                let sum = trackToks.reduce(0.0) { $0 + max(0, (tokenAffinity[$1] ?? 0) / maxToken) }
                normGenre = min(1.0, sum / Double(trackToks.count))
            }

            let baseTaste: Double = fb == .liked ? 0.72 : (playlistTrackIDs.contains(track.id) ? 0.52 : (track.isDiscovery ? 0.14 : 0.22))
            let tasteAffinity = min(1.0, baseTaste + min(0.35, comp * 0.08))
            let novelty: Double = hoursSincePlayed > 72 ? 1.0 : (hoursSincePlayed > 24 ? 0.60 : 0.10)
            let skipPenalty = min(0.85, skips * 0.24)
            let isRecentDedup = recentDedupKeys.contains(track.dedupKey)
            let repetitionPenalty: Double = (hoursSincePlayed < 2.0 || isRecentDedup) ? 0.95 : (hoursSincePlayed < 12.0 ? 0.35 : 0.0)

            var versionPenalty = 0.0
            if let vTag = track.versionTag,
               penalizedVersionTags.contains(vTag),
               !allowedVersionTags.contains(vTag) {
                versionPenalty = (vTag == "snippet") ? 0.65 : 0.45
            }

            let trackScript = detectScript(for: track)
            let scriptMatchBonus: Double = (targetScript != .mixed && trackScript == targetScript) ? 0.14 : 0.0

            var sessionMomentum = 0.0
            if !pKey.isEmpty && sessionLikedArtists[pKey] != nil { sessionMomentum += 0.10 }
            if !trackToks.isEmpty {
                let hit = trackToks.filter { sessionLikedTokens[$0] != nil }.count
                sessionMomentum += min(0.12, Double(hit) * 0.04)
            }
            if !pKey.isEmpty && recentSkippedArtists.contains(pKey) {
                sessionMomentum -= 0.25
            } else if !trackToks.isEmpty && !recentSkippedTokens.isEmpty {
                let skipOverlap = trackToks.filter { recentSkippedTokens.contains($0) }.count
                if skipOverlap >= 2 { sessionMomentum -= 0.12 }
            }

            var durationFit = 0.0
            if let refDur = targetDuration, refDur > 20, track.duration > 20 {
                let ratio = abs(track.duration - refDur) / max(refDur, 60)
                if ratio < 0.35 { durationFit = 0.05 }
                else if track.duration > 660 { durationFit = -0.25 }
            }

            var contextFit = 0.28
            if seedTrack != nil {
                let sameArtist = !seedArtistKey.isEmpty && (pKey == seedArtistKey || fKeys.contains(seedArtistKey))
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
                    repetitionPenalty -
                    versionPenalty
            case .forgotten:
                let loved = (fb == .liked || comp >= 2) ? 1.0 : 0.2
                let ageBoost = min(1.0, hoursSincePlayed / (24.0 * 14.0))
                finalScore = loved * 0.6 + ageBoost * 0.4 + scriptMatchBonus - repetitionPenalty - (versionPenalty * 0.5)
            case .discovery:
                let rarity = plays == 0 ? 1.0 : 1.0 / Double(plays + 1)
                finalScore = rarity * 0.60 + normArtist * 0.20 + normGenre * 0.15 + scriptMatchBonus - skipPenalty - versionPenalty
            case .similar:
                finalScore = contextFit * 0.60 + normArtist * 0.20 + tasteAffinity * 0.15 + scriptMatchBonus - repetitionPenalty - (versionPenalty * 0.6)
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
            var discovery = scored.filter(\.isDiscovery).shuffled().prefix(limit).map(\.track)
            if discovery.isEmpty {
                discovery = scored
                    .sorted { (lastPlayedAt[$0.track.id] ?? 0) < (lastPlayedAt[$1.track.id] ?? 0) }
                    .prefix(limit)
                    .map(\.track)
            }
            pool = interleaveWithCooldown(
                primary: Array(core),
                secondary: Array(discovery),
                limit: limit,
                discoveryInterval: moreDiscovery ? 2 : 5
            )
        } else {
            pool = applyArtistCooldown(tracks: scored.map(\.track), limit: limit)
        }

        if mode == .similar, let seed = seedTrack {
            let dedupPool = pool.filter { $0.dedupKey == "|" || $0.dedupKey != seed.dedupKey }
            return [seed] + Array(dedupPool.prefix(max(0, limit - 1)))
        }
        return pool
    }

    // MARK: - Online Discovery (My Wave 2.0)

    func splitArtists(_ raw: String) -> [String] {
        ArtistResolver.splitCompoundArtists(raw)
    }

    func extractRealArtistFromTitle(_ title: String, fallbackArtist: String) -> String {
        ArtistResolver.resolve(title: title, uploader: fallbackArtist).canonicalArtist
    }

    func buildTasteProfile(allTracks: [Track], seedTrack: Track? = nil) -> WaveTasteProfile {
        let feedback = DatabaseManager.shared.fetchAllFeedback()
        let events = DatabaseManager.shared.fetchListeningEvents(limit: 1200)
        let followedMap = DatabaseManager.shared.fetchFollowedArtistDisplayNames()
        let followedSet = Set(followedMap.keys.map { ArtistResolver.artistKey(for: $0) }).filter { !$0.isEmpty }
        let playlistTrackIDs = DatabaseManager.shared.fetchPlaylistTrackIDs()
        let reuploaderKeys = DatabaseManager.shared.fetchReuploaderUploaderKeys()
        let artistProfiles = DatabaseManager.shared.fetchArtistProfiles()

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
        for (rawKey, fDisplay) in followedMap {
            let fKey = ArtistResolver.artistKey(for: rawKey)
            guard !fKey.isEmpty && !reuploaderKeys.contains(fKey) else { continue }
            let display = artistProfiles[fKey]?.displayName ?? fDisplay
            artistScores[fKey] = (display, 5.0)
        }

        var genreScores: [String: Double] = [:]
        var scriptScores: [LanguageScript: Double] = [:]
        var existingPairs = Set<String>()
        var existingDedupKeys = Set<String>()
        var dislikedPairs = Set<String>()
        var dislikedDedupKeys = Set<String>()
        var knownArtistsNormalized = followedSet
        var versionCompletions: [String: Int] = [:]
        var versionLikes: [String: Int] = [:]

        var seedCandidates: [(track: Track, priority: Double)] = []

        for t in allTracks {
            let pair = "\(t.sourceID):\(t.remoteID)"
            existingPairs.insert(pair)
            if t.dedupKey != "|" {
                existingDedupKeys.insert(t.dedupKey)
            }

            let fb = feedback[t.id] ?? .neutral
            let isLiked = (fb == .liked)
            let isInPlaylist = playlistTrackIDs.contains(t.id)

            let pKey = t.effectiveArtistKey
            let validPrimary = (!pKey.isEmpty && !reuploaderKeys.contains(pKey)) ? pKey : nil
            let validFeatured = t.featuredArtistKeys.filter { !$0.isEmpty && !reuploaderKeys.contains($0) }

            if fb == .disliked {
                dislikedPairs.insert(pair)
                if !t.dedupKey.isEmpty && t.dedupKey != "|" {
                    dislikedDedupKeys.insert(t.dedupKey)
                }
                if let pk = validPrimary {
                    let prev = artistScores[pk]?.score ?? 0
                    let disp = artistScores[pk]?.display ?? artistProfiles[pk]?.displayName ?? t.displayArtist
                    artistScores[pk] = (disp, prev - 3.0)
                }
                for fk in validFeatured {
                    let prev = artistScores[fk]?.score ?? 0
                    let disp = artistScores[fk]?.display ?? artistProfiles[fk]?.displayName ?? fk
                    artistScores[fk] = (disp, prev - 1.35)
                }
                for tok in tokens(for: t) {
                    genreScores[tok, default: 0] -= 1.5
                }
                continue
            }

            if t.isDiscovery && !isLiked && !isInPlaylist {
                continue
            }

            if let vTag = t.versionTag, penalizedVersionTags.contains(vTag) {
                versionCompletions[vTag, default: 0] += completions[t.id] ?? 0
                if isLiked {
                    versionLikes[vTag, default: 0] += 1
                }
            }

            var w = 0.0
            if isLiked { w += 4.5 }
            if isInPlaylist { w += 3.0 }
            w += min(4.5, Double(completions[t.id] ?? 0) * 1.5)
            w -= Double(earlySkips[t.id] ?? 0) * 1.5

            if w > 0 {
                if let pk = validPrimary {
                    knownArtistsNormalized.insert(pk)
                    let prev = artistScores[pk]?.score ?? 0
                    let disp = artistScores[pk]?.display ?? artistProfiles[pk]?.displayName ?? t.displayArtist
                    artistScores[pk] = (disp, prev + w)
                }
                for fk in validFeatured {
                    knownArtistsNormalized.insert(fk)
                    let prev = artistScores[fk]?.score ?? 0
                    let disp = artistScores[fk]?.display ?? artistProfiles[fk]?.displayName ?? fk
                    artistScores[fk] = (disp, prev + (w * 0.45))
                }
                for tok in tokens(for: t) {
                    genreScores[tok, default: 0] += w
                }
                scriptScores[detectScript(for: t), default: 0] += w
            } else if isInPlaylist || isLiked {
                if let pk = validPrimary { knownArtistsNormalized.insert(pk) }
                for fk in validFeatured { knownArtistsNormalized.insert(fk) }
            }

            if t.canStream && t.id != seedTrack?.id {
                let isFollowed = (validPrimary.map { followedSet.contains($0) } ?? false)
                    || validFeatured.contains { followedSet.contains($0) }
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
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map(\.key)

        let dominantScript: LanguageScript
        if let s = seedTrack {
            dominantScript = detectScript(for: s)
        } else {
            let cyrWeight = scriptScores[.cyrillic] ?? 0
            let latWeight = scriptScores[.latin] ?? 0
            if cyrWeight > 0 && cyrWeight > latWeight * 1.2 {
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

        let allowedVersions = Set(
            penalizedVersionTags.filter { tag in
                (versionCompletions[tag] ?? 0) >= 3 || (versionLikes[tag] ?? 0) >= 2
            }
        )

        return WaveTasteProfile(
            topArtists: topArtists,
            topGenres: topGenres,
            dominantScript: dominantScript,
            seedTracks: seeds,
            existingSourcePairs: existingPairs,
            existingNormalizedKeys: existingDedupKeys,
            dislikedSourcePairs: dislikedPairs,
            dislikedDedupKeys: dislikedDedupKeys,
            followedArtists: followedSet,
            followedArtistDisplayNames: Array(followedMap.values),
            knownArtistsNormalized: knownArtistsNormalized,
            reuploaderKeys: reuploaderKeys,
            playlistTrackIDs: playlistTrackIDs,
            allowedVersionTags: allowedVersions
        )
    }

    func fetchOnlineDiscoveries(profile: WaveTasteProfile, limit: Int = 18) async -> [RemoteTrack] {
        var collected: [RemoteTrack] = []

        // Build 2-3 favorite / followed real artists (excluding reuploaders) for strict artist search
        var artistQueries: [String] = []
        var seenArtistKeys = Set<String>()
        for name in profile.followedArtistDisplayNames + profile.topArtists {
            let key = ArtistResolver.artistKey(for: name)
            if !key.isEmpty,
               !profile.reuploaderKeys.contains(key),
               !ArtistResolver.isReuploaderName(name),
               seenArtistKeys.insert(key).inserted {
                artistQueries.append(name)
            }
            if artistQueries.count >= 3 { break }
        }

        await withTaskGroup(of: [RemoteTrack].self) { group in
            // 1. Related playable tracks from top 3 seed tracks
            for seed in profile.seedTracks.prefix(3) {
                group.addTask {
                    if seed.sourceID == "soundcloud" {
                        return (try? await ProviderRegistry.shared.soundCloud.relatedPlayableTracks(trackID: seed.remoteID, limit: 25)) ?? []
                    }
                    guard let provider = ProviderRegistry.shared.provider(for: seed.sourceID) else { return [] }
                    return (try? await provider.relatedTracks(trackID: seed.remoteID)) ?? []
                }
            }

            // 2. Search candidates for top canonical artists + optional clean title search for seed track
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

            if let primarySeed = profile.seedTracks.first {
                let cleanSeedQuery = "\(primarySeed.displayArtist) \(primarySeed.displayTitle)"
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanSeedQuery.isEmpty {
                    group.addTask {
                        let cands = (try? await ProviderRegistry.shared.soundCloud.searchCandidates(query: cleanSeedQuery, limit: 12)) ?? []
                        return cands.filter {
                            !$0.isSnippedOrPreview && $0.hasCompatibleNonOpusFormat && $0.policy != "BLOCK"
                        }.map(\.track)
                    }
                }
            }

            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }

        if !Task.isCancelled {
            ArtistAvatarResolver.shared.registerOfficialProfiles(from: collected)
        }
        return rankOnlineDiscoveries(collected, profile: profile, limit: limit)
    }

    private func isStrictArtistMatch(track: RemoteTrack, targetArtist: String) -> Bool {
        let targetKey = ArtistResolver.artistKey(for: targetArtist)
        guard !targetKey.isEmpty else { return false }
        let resolved = ArtistResolver.resolve(remoteTrack: track)
        return resolved.artistKey == targetKey || resolved.featuredArtistKeys.contains(targetKey)
    }

    private func rankOnlineDiscoveries(_ raw: [RemoteTrack], profile: WaveTasteProfile, limit: Int) -> [RemoteTrack] {
        var seenIDs = Set<String>()
        var seenDedupKeys = Set<String>()
        var scored: [(track: RemoteTrack, score: Double, resolved: ResolvedTrackMetadata)] = []

        let topArtistKeySet = Set(profile.topArtists.map { ArtistResolver.artistKey(for: $0) }).filter { !$0.isEmpty }
        let topGenreSet = Set(profile.topGenres)

        for rt in raw {
            let pair = "\(rt.sourceID):\(rt.remoteID)"
            let resolved = ArtistResolver.resolve(remoteTrack: rt)
            let dedupKey = resolved.dedupKey
            let hasValidDedup = !dedupKey.isEmpty && dedupKey != "|"

            guard !profile.existingSourcePairs.contains(pair),
                  (!hasValidDedup || !profile.existingNormalizedKeys.contains(dedupKey)),
                  !profile.dislikedSourcePairs.contains(pair),
                  (!hasValidDedup || !profile.dislikedDedupKeys.contains(dedupKey)) else {
                continue
            }

            // Run duration and version filters BEFORE inserting into seen sets
            if rt.duration > 0 && (rt.duration < 42 || rt.duration > 660) {
                continue
            }

            var versionPenalty = 0.0
            if let vTag = resolved.versionTag,
               penalizedVersionTags.contains(vTag),
               !profile.allowedVersionTags.contains(vTag) {
                if vTag == "snippet" {
                    continue
                }
                versionPenalty = 0.55
            }

            guard seenIDs.insert(pair).inserted,
                  (!hasValidDedup || seenDedupKeys.insert(dedupKey).inserted) else {
                continue
            }

            let candidateKeys = ([resolved.artistKey] + resolved.featuredArtistKeys).filter { !$0.isEmpty }
            let isKnownArtist = candidateKeys.contains { profile.knownArtistsNormalized.contains($0) }

            let rtScript = detectScript(title: resolved.cleanTitle, artist: resolved.canonicalArtist, genre: rt.genre)
            var score = 0.25

            if profile.dominantScript == .cyrillic && rtScript != .cyrillic && !isKnownArtist {
                score -= 0.35
            } else if profile.dominantScript != .mixed {
                if rtScript == profile.dominantScript {
                    score += 0.35
                } else if rtScript != .mixed {
                    score -= 0.20
                }
            }

            if candidateKeys.contains(where: { profile.followedArtists.contains($0) }) {
                score += 0.45
            } else if candidateKeys.contains(where: { topArtistKeySet.contains($0) }) || isKnownArtist {
                score += 0.32
            }

            let rtToks = Set(tokenize("\(rt.genre) \(rt.tags)"))
            if !topGenreSet.isEmpty && !rtToks.isEmpty {
                let overlap = topGenreSet.intersection(rtToks).count
                score += min(0.25, Double(overlap) * 0.10)
            }

            score -= versionPenalty
            score += Double.random(in: -0.06...0.06)
            scored.append((rt, score, resolved))
        }

        scored.sort { $0.score > $1.score }
        return applyRemoteArtistCooldown(tracks: scored.map { ($0.track, $0.resolved.artistKey) }, limit: limit)
    }

    // MARK: - Helpers & Cooldowns

    func detectScript(for track: Track) -> LanguageScript {
        detectScript(title: track.displayTitle, artist: track.displayArtist, genre: track.genre)
    }

    func detectScript(title: String, artist: String, genre: String) -> LanguageScript {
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

    private func interleaveWithCooldown(primary: [Track], secondary: [Track], limit: Int, discoveryInterval: Int = 5) -> [Track] {
        var combined: [Track] = []
        var usedIDs = Set<String>()
        var usedDedupKeys = Set<String>()
        var pIdx = 0
        var sIdx = 0
        var recentArtists: [String] = []
        let interval = max(2, discoveryInterval)

        func pickNext(from list: [Track], index: inout Int) -> Track? {
            var fallback: Track?
            var fallbackIdx: Int?
            while index < list.count {
                let candidate = list[index]
                index += 1
                let dKey = candidate.dedupKey
                let hasValidDedup = !dKey.isEmpty && dKey != "|"
                if usedIDs.contains(candidate.id) || (hasValidDedup && usedDedupKeys.contains(dKey)) { continue }
                let aKey = candidate.effectiveArtistKey
                if aKey.isEmpty || !recentArtists.contains(aKey) {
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
            let useDiscovery = (combined.count % interval == interval - 1) && sIdx < secondary.count
            let chosen: Track?
            if useDiscovery {
                chosen = pickNext(from: secondary, index: &sIdx) ?? pickNext(from: primary, index: &pIdx)
            } else {
                chosen = pickNext(from: primary, index: &pIdx) ?? pickNext(from: secondary, index: &sIdx)
            }
            guard let track = chosen else { break }
            usedIDs.insert(track.id)
            if !track.dedupKey.isEmpty && track.dedupKey != "|" {
                usedDedupKeys.insert(track.dedupKey)
            }
            combined.append(track)
            let aKey = track.effectiveArtistKey
            if !aKey.isEmpty {
                recentArtists.append(aKey)
                if recentArtists.count > 2 { recentArtists.removeFirst() }
            }
        }
        return combined
    }

    private func applyArtistCooldown(tracks: [Track], limit: Int) -> [Track] {
        var result: [Track] = []
        var remaining = tracks
        var recentArtists: [String] = []
        var usedDedupKeys = Set<String>()

        while result.count < limit && !remaining.isEmpty {
            if let idx = remaining.firstIndex(where: {
                let hasValidDedup = !$0.dedupKey.isEmpty && $0.dedupKey != "|"
                let artistOK = $0.effectiveArtistKey.isEmpty || !recentArtists.contains($0.effectiveArtistKey)
                return (!hasValidDedup || !usedDedupKeys.contains($0.dedupKey)) && artistOK
            }) {
                let chosen = remaining.remove(at: idx)
                if !chosen.dedupKey.isEmpty && chosen.dedupKey != "|" {
                    usedDedupKeys.insert(chosen.dedupKey)
                }
                result.append(chosen)
                if !chosen.effectiveArtistKey.isEmpty {
                    recentArtists.append(chosen.effectiveArtistKey)
                }
            } else if let idx = remaining.firstIndex(where: {
                let hasValidDedup = !$0.dedupKey.isEmpty && $0.dedupKey != "|"
                return !hasValidDedup || !usedDedupKeys.contains($0.dedupKey)
            }) {
                let chosen = remaining.remove(at: idx)
                if !chosen.dedupKey.isEmpty && chosen.dedupKey != "|" {
                    usedDedupKeys.insert(chosen.dedupKey)
                }
                result.append(chosen)
                if !chosen.effectiveArtistKey.isEmpty {
                    recentArtists.append(chosen.effectiveArtistKey)
                }
            } else {
                break
            }
            if recentArtists.count > 2 { recentArtists.removeFirst() }
        }
        return result
    }

    private func applyRemoteArtistCooldown(tracks: [(track: RemoteTrack, artistKey: String)], limit: Int) -> [RemoteTrack] {
        var result: [RemoteTrack] = []
        var remaining = tracks
        var recentArtists: [String] = []

        while result.count < limit && !remaining.isEmpty {
            if let idx = remaining.firstIndex(where: { $0.artistKey.isEmpty || !recentArtists.contains($0.artistKey) }) {
                let chosen = remaining.remove(at: idx)
                result.append(chosen.track)
                if !chosen.artistKey.isEmpty {
                    recentArtists.append(chosen.artistKey)
                }
            } else {
                let chosen = remaining.removeFirst()
                result.append(chosen.track)
                if !chosen.artistKey.isEmpty {
                    recentArtists.append(chosen.artistKey)
                }
            }
            if recentArtists.count > 2 { recentArtists.removeFirst() }
        }
        return result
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
