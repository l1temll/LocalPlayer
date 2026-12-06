import Foundation

final class RecommendationEngine: Sendable {
    static let shared = RecommendationEngine()

    private init() {}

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

        // Aggregate per-track listening stats
        var playCounts: [String: Int] = [:]
        var completions: [String: Int] = [:]
        var earlySkips: [String: Int] = [:]
        var lastPlayedAt: [String: TimeInterval] = [:]

        for ev in events {
            playCounts[ev.trackID, default: 0] += 1
            if ev.completionRatio >= 0.75 {
                completions[ev.trackID, default: 0] += 1
            } else if ev.wasSkipped && ev.listenedDuration < 15 && ev.completionRatio < 0.2 {
                earlySkips[ev.trackID, default: 0] += 1
            }
            if let existing = lastPlayedAt[ev.trackID] {
                if ev.startedAt > existing { lastPlayedAt[ev.trackID] = ev.startedAt }
            } else {
                lastPlayedAt[ev.trackID] = ev.startedAt
            }
        }

        // Build artist & tag affinity profiles from liked/completed tracks
        var artistAffinity: [String: Double] = [:]
        var tokenAffinity: [String: Double] = [:]

        for track in candidates {
            let keyArtist = normalized(track.artist)
            var weight = 0.0
            if feedback[track.id] == .liked { weight += 3.0 }
            weight += Double(completions[track.id] ?? 0) * 1.2
            weight -= Double(earlySkips[track.id] ?? 0) * 1.0
            if weight != 0 {
                artistAffinity[keyArtist, default: 0] += weight
                for tok in tokens(for: track) {
                    tokenAffinity[tok, default: 0] += weight
                }
            }
        }

        let maxArtist = max(artistAffinity.values.max() ?? 1.0, 1.0)
        let maxToken = max(tokenAffinity.values.max() ?? 1.0, 1.0)
        let seedTokens = seedTrack.map { Set(tokens(for: $0)) } ?? []
        let seedArtist = seedTrack.map { normalized($0.artist) } ?? ""

        // Score every candidate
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

            let normArtist = max(0, (artistAffinity[normalized(track.artist)] ?? 0) / maxArtist)
            let trackToks = tokens(for: track)
            let normGenre: Double
            if trackToks.isEmpty {
                normGenre = 0.25
            } else {
                let sum = trackToks.reduce(0.0) { $0 + max(0, (tokenAffinity[$1] ?? 0) / maxToken) }
                normGenre = min(1.0, sum / Double(trackToks.count))
            }

            let tasteAffinity = min(1.0, (fb == .liked ? 0.65 : 0.2) + min(0.35, comp * 0.08))
            let novelty: Double = hoursSincePlayed > 72 ? 1.0 : (hoursSincePlayed > 24 ? 0.6 : 0.1)
            let skipPenalty = min(0.8, skips * 0.22)
            let repetitionPenalty: Double = hoursSincePlayed < 2.0 ? 0.9 : (hoursSincePlayed < 12.0 ? 0.35 : 0.0)

            var contextFit = 0.3
            if let _ = seedTrack {
                let sameArtist = normalized(track.artist) == seedArtist
                let overlap = seedTokens.isEmpty ? 0.0 : Double(seedTokens.intersection(trackToks).count) / Double(seedTokens.count)
                contextFit = (sameArtist ? 0.55 : 0.0) + overlap * 0.45
            }

            var finalScore: Double
            switch mode {
            case .myWave:
                finalScore =
                    0.30 * tasteAffinity +
                    0.20 * normArtist +
                    0.20 * normGenre +
                    0.15 * contextFit +
                    0.15 * novelty -
                    skipPenalty -
                    repetitionPenalty
            case .forgotten:
                let loved = (fb == .liked || comp >= 2) ? 1.0 : 0.2
                let ageBoost = min(1.0, hoursSincePlayed / (24.0 * 14.0))
                finalScore = loved * 0.6 + ageBoost * 0.4 - repetitionPenalty
            case .discovery:
                let rarity = plays == 0 ? 1.0 : 1.0 / Double(plays + 1)
                finalScore = rarity * 0.65 + normArtist * 0.20 + normGenre * 0.15 - skipPenalty
            case .similar:
                finalScore = contextFit * 0.65 + normArtist * 0.20 + tasteAffinity * 0.15 - repetitionPenalty
            }

            // Slight deterministic-free jitter so every launch feels alive
            finalScore += Double.random(in: -0.06...0.06)
            scored.append((track, finalScore, plays <= 1))
        }

        scored.sort { $0.score > $1.score }

        // Blend ~85% top matches + ~15% discovery for My Wave, with artist cooldown
        var pool: [Track] = []
        if mode == .myWave && scored.count > 10 {
            let coreCount = Int(Double(limit) * 0.85)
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
            let useDiscovery = (combined.count % 6 == 5) && sIdx < secondary.count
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

    private func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func tokens(for track: Track) -> [String] {
        let raw = "\(track.genre) \(track.tags)"
        return raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 }
    }
}
