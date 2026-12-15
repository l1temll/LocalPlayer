import Foundation

struct ResolvedTrackMetadata: Hashable, Sendable {
    let canonicalArtist: String
    let cleanTitle: String
    let artistKey: String
    let featuredArtists: [String]
    let featuredArtistKeys: [String]
    let versionTag: String?
    let dedupKey: String
}

struct ArtistProfile: Identifiable, Hashable, Sendable {
    var id: String { artistKey }
    let artistKey: String
    let displayName: String
    let avatarURL: String?
    let scUserID: String?
    let isVerified: Bool
    let updatedAt: TimeInterval
}

enum ArtistResolver {
    private static let separators = [" - ", " — ", " – ", " | "]

    private static let reuploaderSubstrings: [String] = [
        "archive", "archv", "repost", "reupload", "slowed", "reverb",
        "lyrics", "tracks", "music", "слив", "перезалив", "channel",
        "t.me/", "tg:", "fanpage", "fanclub"
    ]

    private static let placeholderArtists: Set<String> = [
        "", "soundcloud", "soundcloud artist", "youtube", "youtube music",
        "local", "unknown", "unknown artist", "various artists",
        "неизвестный исполнитель", "неизвестный артист", "артист неизвестен",
        "без исполнителя"
    ]

    // MARK: - Public Entry Points

    static func resolve(title rawTitle: String, uploader rawUploader: String, publisherArtist: String? = nil) -> ResolvedTrackMetadata {
        let versionTag = extractVersionTag(from: rawTitle)
        var collectedFeatures: [String] = []

        // Extract any feat./ft. credits embedded in the title before cleaning removes brackets
        collectedFeatures.append(contentsOf: extractFeaturesFromTitle(rawTitle))

        // 1. Official metadata priority (SoundCloud publisher_metadata.artist)
        if let pub = publisherArtist?.trimmingCharacters(in: .whitespacesAndNewlines),
           isValidOfficialArtist(pub) {
            let cleanedPub = cleanJunk(pub)
            let parts = splitCompoundArtists(cleanedPub)
            let primaryArtist = parts.first ?? cleanedPub
            if parts.count > 1 {
                collectedFeatures.append(contentsOf: parts.dropFirst())
            }

            var titleCandidate = rawTitle
            if let split = splitTitleWithSpaces(rawTitle) {
                let leftKey = artistKey(for: cleanJunk(split.left))
                let pubKey = artistKey(for: primaryArtist)
                if !leftKey.isEmpty && (leftKey == pubKey || pubKey.contains(leftKey) || leftKey.contains(pubKey)) {
                    titleCandidate = split.right
                }
            }

            var cleanedTitle = cleanJunk(titleCandidate)
            if cleanedTitle.isEmpty {
                cleanedTitle = cleanJunk(rawTitle)
            }
            if cleanedTitle.isEmpty {
                cleanedTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let aKey = artistKey(for: primaryArtist)
            let dedupedFeats = deduplicateFeatures(collectedFeatures, excludingKey: aKey)
            return ResolvedTrackMetadata(
                canonicalArtist: primaryArtist,
                cleanTitle: cleanedTitle,
                artistKey: aKey,
                featuredArtists: dedupedFeats.names,
                featuredArtistKeys: dedupedFeats.keys,
                versionTag: versionTag,
                dedupKey: dedupKey(artistKey: aKey, cleanTitle: cleanedTitle)
            )
        }

        // 2. Smart parsing of title strictly using spaced separators
        var rawArtistCandidate = rawUploader
        var rawTitleCandidate = rawTitle

        if let split = splitTitleWithSpaces(rawTitle) {
            let cleanedRight = cleanJunk(split.right)
            let cleanedLeft = cleanJunk(split.left)
            let rightIsPureVersionOrJunk = cleanedRight.isEmpty || isPureVersionOrJunkSuffix(split.right)

            if rightIsPureVersionOrJunk {
                // e.g. "Клей - Slowed" or "Track - Перезалив" -> left is title, uploader is artist
                rawTitleCandidate = split.left
                rawArtistCandidate = rawUploader
            } else if !cleanedLeft.isEmpty && !cleanedRight.isEmpty {
                rawArtistCandidate = split.left
                rawTitleCandidate = split.right
            }
        }

        let cleanedArtistBlock = cleanJunk(rawArtistCandidate)
        let artistParts = splitCompoundArtists(cleanedArtistBlock)
        var primaryArtist = artistParts.first ?? cleanedArtistBlock
        if artistParts.count > 1 {
            collectedFeatures.append(contentsOf: artistParts.dropFirst())
        }

        if primaryArtist.isEmpty {
            let fallbackCleaned = cleanJunk(rawUploader)
            primaryArtist = fallbackCleaned.isEmpty
                ? rawUploader.trimmingCharacters(in: .whitespacesAndNewlines)
                : fallbackCleaned
        }
        if primaryArtist.isEmpty {
            primaryArtist = "Неизвестный артист"
        }

        var cleanedTitle = cleanJunk(rawTitleCandidate)
        if cleanedTitle.isEmpty {
            cleanedTitle = cleanJunk(rawTitle)
        }
        if cleanedTitle.isEmpty {
            cleanedTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let aKey = artistKey(for: primaryArtist)
        let dedupedFeats = deduplicateFeatures(collectedFeatures, excludingKey: aKey)

        return ResolvedTrackMetadata(
            canonicalArtist: primaryArtist,
            cleanTitle: cleanedTitle,
            artistKey: aKey,
            featuredArtists: dedupedFeats.names,
            featuredArtistKeys: dedupedFeats.keys,
            versionTag: versionTag,
            dedupKey: dedupKey(artistKey: aKey, cleanTitle: cleanedTitle)
        )
    }

    static func resolve(track: Track) -> ResolvedTrackMetadata {
        resolve(title: track.title, uploader: track.artist, publisherArtist: nil)
    }

    static func resolve(remoteTrack: RemoteTrack) -> ResolvedTrackMetadata {
        resolve(title: remoteTrack.title, uploader: remoteTrack.artist, publisherArtist: remoteTrack.publisherArtist)
    }

    // MARK: - Key Normalization & Deduplication

    static func artistKey(for name: String) -> String {
        let lower = name
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "Ё", with: "е")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        var out = ""
        out.reserveCapacity(lower.count)
        var lastWasSpace = true

        for scalar in lower.unicodeScalars {
            let v = scalar.value
            let isLatin = (0x0061...0x007A).contains(v)
            let isDigit = (0x0030...0x0039).contains(v)
            let isCyrillic = (0x0400...0x04FF).contains(v)
            let isSpace = scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\u{00A0}"

            if isLatin || isDigit || isCyrillic {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if isSpace && !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func normalizedTitleKey(_ title: String) -> String {
        artistKey(for: cleanJunk(title))
    }

    static func dedupKey(artistKey: String, cleanTitle: String) -> String {
        let tKey = artistKeyForTitle(cleanTitle)
        return "\(artistKey)|\(tKey)"
    }

    private static func artistKeyForTitle(_ title: String) -> String {
        let key = artistKey(for: title)
        return key.isEmpty ? title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : key
    }

    // MARK: - Reuploader Detection

    static func isReuploaderName(_ uploader: String) -> Bool {
        let lower = uploader.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if placeholderArtists.contains(lower) { return true }

        for sub in reuploaderSubstrings {
            if lower.contains(sub) {
                return true
            }
        }

        // Token-aware checks for short markers "tg" and "fan" so legitimate words aren't falsely flagged
        let tokens = lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        if tokens.contains("tg") || tokens.contains("fan") {
            return true
        }
        if lower.hasPrefix("tg_") || lower.hasSuffix("_tg") || lower.hasSuffix("_fan") || lower.hasPrefix("fan_") {
            return true
        }
        return false
    }

    private static func isValidOfficialArtist(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if placeholderArtists.contains(lower) { return false }
        if lower.contains("http://") || lower.contains("https://") || lower.contains("www.") || lower.contains("t.me/") {
            return false
        }
        if lower.hasPrefix("@") || lower.contains("tg:") { return false }
        if isReuploaderName(raw) { return false }
        let cleaned = cleanJunk(raw)
        return !artistKey(for: cleaned).isEmpty
    }

    // MARK: - Version Tag Extraction

    static func extractVersionTag(from rawText: String) -> String? {
        let lower = rawText.lowercased()
        if containsAny(lower, ["snippet", "сниппет", "snipped"]) {
            return "snippet"
        }
        if containsAny(lower, ["slowed", "slowed + reverb", "slowed & reverb", "slow + reverb"]) {
            return "slowed"
        }
        if containsAny(lower, ["sped up", "sped-up", "speed up", "nightcore"]) {
            return "sped_up"
        }
        if matchesRegex(lower, pattern: #"(?:\(|\[|\s-\s|\|\s*)\s*(?:live|лайв|концерт)(?:\s+at|\s+session)?\s*(?:\)|\]|$)"#)
            || matchesRegex(lower, pattern: #"(?<![\p{L}\p{N}])live\s+(?:version|session|at)(?![\p{L}\p{N}])"#) {
            return "live"
        }
        if containsAny(lower, ["remix", "ремикс", "bootleg"]) {
            return "remix"
        }
        if containsAny(lower, ["acoustic", "акустика", "unplugged"]) {
            return "acoustic"
        }
        return nil
    }

    // MARK: - Compound Artist & Feature Parsing

    static func splitCompoundArtists(_ raw: String) -> [String] {
        var working = raw.replacingOccurrences(of: "\u{00A0}", with: " ")

        let regexSeps = [
            #"\s+(?:feat\.?|ft\.?|featuring|with|vs\.?)\s+"#,
            #"\s+[xXхХ×]\s+"#,
            #",\s+(?!the\b)"#
        ]
        for pattern in regexSeps {
            if let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                working = rx.stringByReplacingMatches(
                    in: working,
                    range: NSRange(working.startIndex..., in: working),
                    withTemplate: "|||"
                )
            }
        }
        for plain in [" & ", "; ", " / "] {
            working = working.replacingOccurrences(of: plain, with: "|||")
        }

        var result: [String] = []
        var seenKeys = Set<String>()
        for part in working.components(separatedBy: "|||") {
            let trimmed = cleanJunk(part)
            let key = artistKey(for: trimmed)
            guard !key.isEmpty,
                  !placeholderArtists.contains(trimmed.lowercased()),
                  seenKeys.insert(key).inserted else {
                continue
            }
            result.append(trimmed)
        }
        return result
    }

    private static func extractFeaturesFromTitle(_ rawTitle: String) -> [String] {
        var found: [String] = []
        let patterns = [
            #"\(\s*(?:feat|ft|featuring)\.?\s+([^)]+)\)"#,
            #"\[\s*(?:feat|ft|featuring)\.?\s+([^\]]+)\]"#,
            #"(?<![\p{L}\p{N}])(?:feat|ft|featuring)\.?\s+([^|\-–—(\[]+)"#
        ]
        for pattern in patterns {
            guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let nsRange = NSRange(rawTitle.startIndex..., in: rawTitle)
            for match in rx.matches(in: rawTitle, range: nsRange) {
                if match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: rawTitle) {
                    let rawList = String(rawTitle[r])
                    found.append(contentsOf: splitCompoundArtists(rawList))
                }
            }
        }
        return found
    }

    private static func deduplicateFeatures(_ names: [String], excludingKey: String) -> (names: [String], keys: [String]) {
        var outNames: [String] = []
        var outKeys: [String] = []
        var seen = Set<String>()
        if !excludingKey.isEmpty {
            seen.insert(excludingKey)
        }
        for n in names {
            let trimmed = n.trimmingCharacters(in: .whitespacesAndNewlines)
            let k = artistKey(for: trimmed)
            guard !k.isEmpty, seen.insert(k).inserted else { continue }
            outNames.append(trimmed)
            outKeys.append(k)
        }
        return (outNames, outKeys)
    }

    // MARK: - Junk Cleaning & Spaced Separator Split

    private static func splitTitleWithSpaces(_ text: String) -> (left: String, right: String)? {
        for sep in separators {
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

    private static func isPureVersionOrJunkSuffix(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let markers = [
            "slowed", "reverb", "sped up", "speed up", "nightcore", "reupload",
            "перезалив", "слив", "snippet", "сниппет", "remaster", "remastered",
            "remix", "ремикс", "live", "acoustic", "instrumental", "radio edit",
            "single version", "explicit", "clean", "full", "topic", "official"
        ]
        return markers.contains { lower == $0 || lower.hasPrefix("\($0) ") }
    }

    static func cleanJunk(_ raw: String) -> String {
        var result = raw.replacingOccurrences(of: "\u{00A0}", with: " ")
        let patterns = [
            #"https?://\S+"#,
            #"(?:tg|telegram)\s*:\s*@?\S+"#,
            #"(?:t\.me|vk\.com|soundcloud\.com|youtu\.be|youtube\.com)/\S+"#,
            #"@[A-Za-z0-9_.\-]{2,}"#,
            #"\(\s*(?:www\.|[a-z0-9-]+\.(?:ru|com|net|org|me|su|io|cc|gg|tv))\b[^)]*\)"#,
            #"\[\s*(?:www\.|[a-z0-9-]+\.(?:ru|com|net|org|me|su|io|cc|gg|tv))\b[^\]]*\]"#,
            #"(?:www\.[a-z0-9.-]+|(?<![\p{L}\p{N}.])[a-z0-9-]+\.(?:ru|com|net|org|me|su|io|cc|gg|tv)(?:/\S*)?)"#,

            // Bracketed production, feature, edit, and reupload tags
            #"\(\s*(?:feat|ft|featuring|prod|with)\b[^)]*\)"#,
            #"\[\s*(?:feat|ft|featuring|prod|with)\b[^\]]*\]"#,
            #"\(\s*(?:unreleased|snippet|сниппет|slowed(?:\s*[+&/]\s*reverb)?|reverb|sped\s*up|sped-up|speed\s*up|nightcore|bass\s*boosted|reupload|перезалив\w*|слив\w*|full(?:\s+(?:version|ver|track|audio|трек|версия))?|official(?:\s+(?:audio|video|music\s*video|lyric\s*video|visualizer))?|lyrics?|lyric\s*video|audio|video|explicit|clean|remaster(?:ed)?(?:\s+\d{4})?|live(?:\s+at|\s+session)?|acoustic|акустика|hd|4k)\b[^)]*\)"#,
            #"\[\s*(?:unreleased|snippet|сниппет|slowed(?:\s*[+&/]\s*reverb)?|reverb|sped\s*up|sped-up|speed\s*up|nightcore|bass\s*boosted|reupload|перезалив\w*|слив\w*|full(?:\s+(?:version|ver|track|audio|трек|версия))?|official(?:\s+(?:audio|video|music\s*video|lyric\s*video|visualizer))?|lyrics?|lyric\s*video|audio|video|explicit|clean|remaster(?:ed)?(?:\s+\d{4})?|live(?:\s+at|\s+session)?|acoustic|акустика|hd|4k)\b[^\]]*\]"#,

            // Unbracketed junk tails and markers
            #"(?<![\p{L}\p{N}])(?:reupload|перезалив\w*|слив\w*|unreleased|сниппет|snippet)(?![\p{L}\p{N}])"#,
            #"(?<![\p{L}\p{N}])(?:slowed(?:\s*[+&/]\s*reverb)?|reverb|sped\s*up|sped-up|speed\s*up|nightcore)(?![\p{L}\p{N}])"#,
            #"(?<![\p{L}\p{N}])(?:official\s+(?:audio|video|music\s*video|lyric\s*video)|lyrics?|lyric\s*video)(?![\p{L}\p{N}])"#,
            #"(?<![\p{L}\p{N}])prod\.?(?:\s+by)?\s+[^|\-–—(\[]+"#,
            #"(?<![\p{L}\p{N}])(?:feat|ft|featuring)\.?\s+[^|\-–—(\[]+"#,
            #"(?<![\p{L}\p{N}])full\s+(?:version|ver|track|audio|версия|трек)(?![\p{L}\p{N}])"#,
            #"(?:\s*[-|–—]\s*|\s+)full(?=\s*(?:$|[-|–—(\[]))"#,
            #"\s*-\s*(?:remaster(?:ed)?|explicit|single version|radio edit|topic).*$"#,
            #"\s*VEVO$"#,

            #"\(\s*\)"#,
            #"\[\s*\]"#
        ]
        for p in patterns {
            if let rx = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) {
                let r = NSRange(result.startIndex..., in: result)
                result = rx.stringByReplacingMatches(in: result, range: r, withTemplate: "")
            }
        }
        result = result
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let edgeSeparators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|•·"))
        return result.trimmingCharacters(in: edgeSeparators)
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        for needle in needles {
            if text.contains(needle) { return true }
        }
        return false
    }

    private static func matchesRegex(_ text: String, pattern: String) -> Bool {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        let r = NSRange(text.startIndex..., in: text)
        return rx.firstMatch(in: text, range: r) != nil
    }

    static func deduplicateTracksForQueue(_ tracks: [Track]) -> [Track] {
        var bestByDedupKey: [String: (index: Int, track: Track, qualityScore: Int)] = [:]
        var orderedKeys: [String] = []

        for (idx, track) in tracks.enumerated() {
            let key = track.dedupKey
            var score = 0
            if track.isAvailableOffline { score += 100 }
            if track.versionTag == nil { score += 50 }
            else if track.versionTag == "remix" || track.versionTag == "acoustic" { score += 20 }
            if !isReuploaderName(track.artist) && artistKey(for: track.artist) == track.effectiveArtistKey {
                score += 25
            }
            if track.relativeArtworkPath != nil { score += 5 }

            if let existing = bestByDedupKey[key] {
                if score > existing.qualityScore {
                    bestByDedupKey[key] = (existing.index, track, score)
                }
            } else {
                orderedKeys.append(key)
                bestByDedupKey[key] = (idx, track, score)
            }
        }

        return orderedKeys
            .compactMap { bestByDedupKey[$0] }
            .sorted { $0.index < $1.index }
            .map(\.track)
    }
}
