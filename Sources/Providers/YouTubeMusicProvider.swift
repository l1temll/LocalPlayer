import Foundation

actor YouTubeSessionContextStore {
    private var cachedVisitorData: String?
    private var lastVisitorInvalidatedAt: Date?
    private var inFlightVisitorTask: Task<String?, Never>?
    private var cachedCipherOps: [CipherOp]?
    private var cipherFetchedAt: Date?
    private var cipherFailedAt: Date?

    enum CipherOp: Sendable {
        case reverse
        case swap(Int)
        case splice(Int)
    }

    func resetCaches() {
        cachedVisitorData = nil
        lastVisitorInvalidatedAt = nil
        inFlightVisitorTask?.cancel()
        inFlightVisitorTask = nil
        cachedCipherOps = nil
        cipherFetchedAt = nil
        cipherFailedAt = nil
    }

    func invalidateVisitorData() {
        let now = Date()
        if let last = lastVisitorInvalidatedAt, now.timeIntervalSince(last) < 5.0 {
            return
        }
        lastVisitorInvalidatedAt = now
        cachedVisitorData = nil
        inFlightVisitorTask?.cancel()
        inFlightVisitorTask = nil
    }

    func getVisitorData(webRemixVersion: String, region: String) async -> String? {
        if let override = ProviderRegistry.shared.remoteConfig.youtubeVisitorData, !override.isEmpty {
            return override
        }
        if let cached = cachedVisitorData, !cached.isEmpty {
            return cached
        }
        if let existingTask = inFlightVisitorTask {
            return await existingTask.value
        }

        let task = Task<String?, Never> {
            guard let url = URL(string: "https://music.youtube.com/youtubei/v1/visitor_id?prettyPrint=false") else {
                return nil
            }
            let body: [String: Any] = [
                "context": [
                    "client": [
                        "clientName": "WEB_REMIX",
                        "clientVersion": webRemixVersion,
                        "hl": "en",
                        "gl": region
                    ]
                ]
            ]
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue(webRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
            req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            req.timeoutInterval = 12
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)

            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let respCtx = json["responseContext"] as? [String: Any],
                  let visitor = respCtx["visitorData"] as? String, !visitor.isEmpty else {
                return nil
            }
            return visitor
        }

        inFlightVisitorTask = task
        let visitor = await task.value
        if inFlightVisitorTask == task {
            inFlightVisitorTask = nil
        }
        if let visitor, !visitor.isEmpty, !task.isCancelled {
            cachedVisitorData = visitor
        }
        return visitor
    }

    func decipherSignature(_ sig: String) async -> String? {
        let ops: [CipherOp]
        if let existing = cachedCipherOps, let fetched = cipherFetchedAt, Date().timeIntervalSince(fetched) < 21600 {
            ops = existing
        } else {
            if let failedAt = cipherFailedAt, Date().timeIntervalSince(failedAt) < 900 {
                return nil
            }
            guard let fetchedOps = await fetchCipherOperations() else {
                cipherFailedAt = Date()
                return nil
            }
            cachedCipherOps = fetchedOps
            cipherFetchedAt = Date()
            cipherFailedAt = nil
            ops = fetchedOps
        }

        var chars = Array(sig)
        for op in ops {
            switch op {
            case .reverse:
                chars.reverse()
            case .swap(let pos):
                if !chars.isEmpty {
                    let idx = pos % chars.count
                    chars.swapAt(0, idx)
                }
            case .splice(let count):
                if count > 0 && count < chars.count {
                    chars.removeFirst(count)
                }
            }
        }
        return String(chars)
    }

    private func fetchCipherOperations() async -> [CipherOp]? {
        guard let iframeURL = URL(string: "https://www.youtube.com/iframe_api") else { return nil }
        guard let (apiData, _) = try? await URLSession.shared.data(from: iframeURL) else { return nil }
        let apiText = String(decoding: apiData, as: UTF8.self)

        guard let verRegex = try? NSRegularExpression(pattern: #"player(?:\\/|/)([a-zA-Z0-9_-]{8,12})(?:\\/|/)"#),
              let verMatch = verRegex.firstMatch(in: apiText, range: NSRange(apiText.startIndex..., in: apiText)),
              let verRange = Range(verMatch.range(at: 1), in: apiText) else {
            return nil
        }
        let playerHash = String(apiText[verRange])
        guard let baseJSURL = URL(string: "https://www.youtube.com/s/player/\(playerHash)/player_ias.vflset/en_US/base.js"),
              let (jsData, _) = try? await URLSession.shared.data(from: baseJSURL) else {
            return nil
        }
        let js = String(decoding: jsData, as: UTF8.self)

        let fnPatterns = [
            #"\b[cs]\s*&&\s*[adf]\.set\([^,]+\s*,\s*encodeURIComponent\(([a-zA-Z0-9$]+)\("#,
            #"\b[a-zA-Z0-9]+\s*&&\s*[a-zA-Z0-9]+\.set\([^,]+\s*,\s*encodeURIComponent\(([a-zA-Z0-9$]+)\("#,
            #"\bm=([a-zA-Z0-9$]{2,})\(decodeURIComponent\(h\.s\)\)"#
        ]
        var fnName: String?
        for pat in fnPatterns {
            if let rx = try? NSRegularExpression(pattern: pat),
               let m = rx.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
               let r = Range(m.range(at: 1), in: js) {
                fnName = String(js[r])
                break
            }
        }
        guard let name = fnName else { return nil }
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        guard let bodyRx = try? NSRegularExpression(pattern: "\(escapedName)=function\\(a\\)\\{([^}]+)\\}"),
              let bodyMatch = bodyRx.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
              let bodyRange = Range(bodyMatch.range(at: 1), in: js) else {
            return nil
        }
        let fnBody = String(js[bodyRange])
        let statements = fnBody.split(separator: ";").map(String.init)
        guard statements.count >= 3 else { return nil }

        let firstCall = statements[1]
        guard let helperObjName = firstCall.split(separator: ".").first.map(String.init) else { return nil }
        let escapedHelper = NSRegularExpression.escapedPattern(for: helperObjName)
        guard let objRx = try? NSRegularExpression(pattern: "(?:var|let|const) \(escapedHelper)=\\{([\\s\\S]*?)\\};"),
              let objMatch = objRx.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
              let objRange = Range(objMatch.range(at: 1), in: js) else {
            return nil
        }
        let objDef = String(js[objRange])

        var methodKinds: [String: String] = [:]
        let methodPattern = #"([a-zA-Z0-9_$]+)\s*:\s*function\([^)]*\)\{([^}]+)\}"#
        if let mRx = try? NSRegularExpression(pattern: methodPattern) {
            let mMatches = mRx.matches(in: objDef, range: NSRange(objDef.startIndex..., in: objDef))
            for m in mMatches {
                guard let nameRange = Range(m.range(at: 1), in: objDef),
                      let bodyRange = Range(m.range(at: 2), in: objDef) else { continue }
                let mName = String(objDef[nameRange])
                let mBody = String(objDef[bodyRange])
                if mBody.contains("reverse()") {
                    methodKinds[mName] = "reverse"
                } else if mBody.contains("splice(") {
                    methodKinds[mName] = "splice"
                } else if mBody.contains("a[0]=") {
                    methodKinds[mName] = "swap"
                }
            }
        }

        var ops: [CipherOp] = []
        for stmt in statements.dropFirst().dropLast() {
            let parts = stmt.split(separator: ".")
            guard parts.count == 2 else { continue }
            let callPart = String(parts[1])
            guard let parenOpen = callPart.firstIndex(of: "("),
                  let parenClose = callPart.firstIndex(of: ")") else { continue }
            let mName = String(callPart[..<parenOpen])
            let args = String(callPart[callPart.index(after: parenOpen)..<parenClose]).split(separator: ",")
            let argNum = args.count > 1 ? (Int(args[1].trimmingCharacters(in: .whitespaces)) ?? 0) : 0

            switch methodKinds[mName] {
            case "reverse": ops.append(.reverse)
            case "swap": ops.append(.swap(argNum))
            case "splice": ops.append(.splice(argNum))
            default: break
            }
        }
        return ops.isEmpty ? nil : ops
    }
}

final class YouTubeMusicProvider: RemoteMediaProvider {
    let id = "youtube"
    let displayName = "YouTube Music"

    private let sessionStore = YouTubeSessionContextStore()

    private static let ignoredArtistBadges: Set<String> = [
        "song", "video", "single", "album", "ep", "episode", "podcast", "playlist",
        "песня", "видео", "сингл", "альбом", "эпизод", "подкаст", "плейлист"
    ]

    private var iosClientVersion: String {
        ProviderRegistry.shared.remoteConfig.youtubeIOSClientVersion ?? "20.48.3"
    }

    private var androidVRVersion: String {
        ProviderRegistry.shared.remoteConfig.youtubeAndroidVRVersion ?? "1.65.10"
    }

    private var tvClientVersion: String {
        ProviderRegistry.shared.remoteConfig.youtubeTVClientVersion ?? "7.20260601.10.00"
    }

    private var iosUserAgent: String {
        ProviderRegistry.shared.remoteConfig.youtubeIOSUserAgent ?? "com.google.ios.youtube/20.48.3 (iPhone16,2; U; CPU iOS 18_5 like Mac OS X;)"
    }

    private var webRemixVersion: String {
        ProviderRegistry.shared.remoteConfig.youtubeWebRemixVersion ?? "1.20261115.01.00"
    }

    private var regionCode: String {
        ProviderRegistry.shared.remoteConfig.youtubeRegion ?? "US"
    }

    func resetSessionCaches() async {
        await sessionStore.resetCaches()
        await YouTubePoTokenService.shared.invalidate()
    }

    func invalidateSessionAfterStream403() async {
        await sessionStore.invalidateVisitorData()
        await YouTubePoTokenService.shared.invalidate()
    }

    private func probeStreamURL(_ url: URL, headers: [String: String], contentLength: Int64? = nil) async -> Bool {
        func fetchByte(range: String) async -> (status: Int, totalSize: Int64?, isHTML: Bool)? {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue(range, forHTTPHeaderField: "Range")
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            req.timeoutInterval = 8
            guard let (_, response) = try? await URLSession.shared.data(for: req),
                  let http = response as? HTTPURLResponse else {
                return nil
            }
            let mime = (http.mimeType ?? "").lowercased()
            var totalSize: Int64?
            if let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.lastIndex(of: "/"),
               let parsed = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) {
                totalSize = parsed
            }
            return (http.statusCode, totalSize, mime.contains("text/html"))
        }

        guard let head = await fetchByte(range: "bytes=0-0"),
              (head.status == 200 || head.status == 206),
              !head.isHTML else {
            return false
        }

        // YouTube BotGuard epbp=1 often returns 206 for the first ~1 MB and 403 beyond 1 MB.
        // Probe past 1.15 MB whenever the track is larger than ~1.2 MB so 403 traps are caught immediately.
        let knownLength = contentLength ?? head.totalSize
        if let len = knownLength, len > 1_200_000 {
            let tailProbeOffset = min(len - 1, 1_150_000)
            guard let mid = await fetchByte(range: "bytes=\(tailProbeOffset)-\(tailProbeOffset)"),
                  (mid.status == 200 || mid.status == 206),
                  !mid.isHTML else {
                return false
            }
        }
        return true
    }

    func canHandle(url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host.contains("youtube.com") || host.contains("youtu.be")
    }

    private func clientNumericHeader(for clientName: String) -> String? {
        switch clientName {
        case "WEB_REMIX": return "67"
        case "IOS": return "5"
        case "ANDROID_VR": return "28"
        case "MWEB": return "2"
        case "TVHTML5_SIMPLY_EMBEDDED_PLAYER": return "85"
        default: return nil
        }
    }

    private func innertubePost(
        endpoint: String,
        host: String = "https://music.youtube.com",
        clientName: String = "WEB_REMIX",
        clientVersion: String? = nil,
        extraClientFields: [String: Any] = [:],
        userAgent: String? = nil,
        sendWebCookie: Bool = false,
        poTokenOverride: String? = nil,
        visitorDataOverride: String? = nil,
        body: [String: Any]
    ) async throws -> [String: Any] {
        guard let url = URL(string: "\(host)/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            throw ProviderError.invalidURL
        }
        let resolvedVersion = clientVersion ?? webRemixVersion
        let fetchedVD = await sessionStore.getVisitorData(webRemixVersion: webRemixVersion, region: regionCode)
        let visitorData = (visitorDataOverride?.isEmpty == false) ? visitorDataOverride : fetchedVD

        var clientObj: [String: Any] = [
            "clientName": clientName,
            "clientVersion": resolvedVersion,
            "hl": "en",
            "gl": regionCode
        ]
        if let vd = visitorData {
            clientObj["visitorData"] = vd
        }
        for (k, v) in extraClientFields {
            clientObj[k] = v
        }

        var payload = body
        payload["context"] = ["client": clientObj]

        let resolvedPoToken = (poTokenOverride?.isEmpty == false) ? poTokenOverride : ProviderRegistry.shared.remoteConfig.youtubePoToken
        if let poToken = resolvedPoToken, !poToken.isEmpty {
            payload["serviceIntegrityDimensions"] = ["poToken": poToken]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent ?? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")

        if let vd = visitorData {
            req.setValue(vd, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        if let numericID = clientNumericHeader(for: clientName) {
            req.setValue(numericID, forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue(resolvedVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        }
        if sendWebCookie, let cookie = ProviderRegistry.shared.remoteConfig.youtubeCookie, !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if clientName == "WEB_REMIX" {
            req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        }

        req.timeoutInterval = 20
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 403 {
                await sessionStore.invalidateVisitorData()
            }
            guard (200...299).contains(http.statusCode) else {
                throw ProviderError.httpStatus(http.statusCode, "YouTube Innertube")
            }
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.parseFailed("Некорректный JSON YouTube")
        }
        return json
    }

    func search(query: String) async throws -> [RemoteTrack] {
        try await searchPage(query: query, cursor: nil).tracks
    }

    func searchPage(query: String, cursor: String?) async throws -> RemoteSearchPage {
        if let cursor = cursor, !cursor.isEmpty {
            let json = try await innertubePost(
                endpoint: "search",
                sendWebCookie: true,
                body: ["continuation": cursor]
            )
            let tracks = extractTracksRecursively(from: json)
            let nextToken = extractContinuationToken(from: json)
            return RemoteSearchPage(tracks: tracks, nextCursor: nextToken)
        }

        let json = try await innertubePost(
            endpoint: "search",
            sendWebCookie: true,
            body: [
                "query": query,
                "params": "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
            ]
        )
        var tracks = extractTracksRecursively(from: json)
        var nextToken = extractContinuationToken(from: json)

        // Automatically fetch 1 continuation page if initial results are small
        if tracks.count < 25, let cont = nextToken {
            if let contJSON = try? await innertubePost(
                endpoint: "search",
                sendWebCookie: true,
                body: ["continuation": cont]
            ) {
                let extra = extractTracksRecursively(from: contJSON)
                var seen = Set(tracks.map(\.remoteID))
                for t in extra where seen.insert(t.remoteID).inserted {
                    tracks.append(t)
                }
                nextToken = extractContinuationToken(from: contJSON)
            }
        }
        return RemoteSearchPage(tracks: tracks, nextCursor: nextToken)
    }

    func resolvePlaylist(url: URL) async throws -> RemotePlaylist {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let listID = components?.queryItems?.first(where: { $0.name == "list" })?.value
        let videoID = extractVideoID(from: url)

        if let listID = listID, !listID.isEmpty {
            let browseID = listID.hasPrefix("VL") ? listID : "VL\(listID)"
            let firstPage = try await innertubePost(
                endpoint: "browse",
                sendWebCookie: true,
                body: ["browseId": browseID]
            )
            let title = extractPlaylistTitle(from: firstPage) ?? "Плейлист YouTube Music"

            let primaryContainer = findPrimaryPlaylistShelf(in: firstPage)
            var tracks = extractTracksRecursively(from: primaryContainer ?? firstPage)
            var seenIDs = Set(tracks.map(\.remoteID))

            var continuation = extractContinuationToken(from: primaryContainer ?? firstPage)
            var seenTokens = Set<String>()
            var pageCount = 0

            while let token = continuation, !token.isEmpty, !seenTokens.contains(token), pageCount < 40 {
                try Task.checkCancellation()
                seenTokens.insert(token)
                pageCount += 1

                var nextPage: [String: Any]?
                for attempt in 0..<3 {
                    do {
                        nextPage = try await innertubePost(
                            endpoint: "browse",
                            sendWebCookie: true,
                            body: ["continuation": token]
                        )
                        break
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if attempt < 2 {
                            try? await Task.sleep(nanoseconds: UInt64((attempt + 1) * 500_000_000))
                        }
                    }
                }

                guard let page = nextPage else { break }

                let contRoot = findPlaylistContinuationRoot(in: page) ?? page
                let pageTracks = extractTracksRecursively(from: contRoot)
                for t in pageTracks where !seenIDs.contains(t.remoteID) {
                    seenIDs.insert(t.remoteID)
                    tracks.append(t)
                }
                continuation = extractContinuationToken(from: contRoot)
            }

            return RemotePlaylist(
                sourceID: id,
                title: title,
                sourceURL: url,
                artworkURL: tracks.first?.artworkURL,
                tracks: tracks
            )
        }

        if let vid = videoID {
            let (playerJSON, _) = try await fetchFirstPlayablePlayerJSON(videoID: vid)
            let details = playerJSON["videoDetails"] as? [String: Any]
            let title = (details?["title"] as? String) ?? "YouTube Трек"
            let author = (details?["author"] as? String) ?? "YouTube"
            let lengthSec = Double((details?["lengthSeconds"] as? String) ?? "0") ?? 0
            let thumb = URL(string: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg")
            let track = RemoteTrack(
                sourceID: id,
                remoteID: vid,
                title: title,
                artist: author,
                album: "",
                duration: lengthSec,
                genre: "",
                tags: "",
                remoteURL: URL(string: "https://music.youtube.com/watch?v=\(vid)"),
                artworkURL: thumb
            )
            return RemotePlaylist(
                sourceID: id,
                title: title,
                sourceURL: url,
                artworkURL: thumb,
                tracks: [track]
            )
        }

        throw ProviderError.invalidURL
    }

    private struct PlayerClientSpec {
        let name: String
        let version: String
        let extraFields: [String: Any]
        let userAgent: String
        let sendWebCookie: Bool
        let extraBody: [String: Any]
    }

    private func playerClientSpecs() -> [PlayerClientSpec] {
        let vrUA = "com.google.android.apps.youtube.vr.oculus/\(androidVRVersion) (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
        let tvUA = "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version"
        return [
            PlayerClientSpec(
                name: "IOS",
                version: iosClientVersion,
                extraFields: [
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.5.0.22F76"
                ],
                userAgent: iosUserAgent,
                sendWebCookie: false,
                extraBody: [:]
            ),
            PlayerClientSpec(
                name: "ANDROID_VR",
                version: androidVRVersion,
                extraFields: [
                    "deviceMake": "Oculus",
                    "deviceModel": "Quest 3",
                    "osName": "Android",
                    "osVersion": "12L",
                    "androidSdkVersion": 32
                ],
                userAgent: vrUA,
                sendWebCookie: false,
                extraBody: [:]
            ),
            PlayerClientSpec(
                name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                version: tvClientVersion,
                extraFields: [
                    "clientScreen": "EMBED"
                ],
                userAgent: tvUA,
                sendWebCookie: true,
                extraBody: ["thirdParty": ["embedUrl": "https://music.youtube.com/"]]
            )
        ]
    }

    private func appendPoTokenIfNeeded(_ url: URL, poToken: String?) -> URL {
        guard let pot = poToken, !pot.isEmpty else { return url }
        guard !(url.query ?? "").contains("pot="),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var items = comps.queryItems ?? []
        items.append(URLQueryItem(name: "pot", value: pot))
        comps.queryItems = items
        return comps.url ?? url
    }

    private func parseContentLength(_ fmt: [String: Any]) -> Int64? {
        if let n = fmt["contentLength"] as? Int64 { return n }
        if let n = fmt["contentLength"] as? Int { return Int64(n) }
        if let s = fmt["contentLength"] as? String { return Int64(s) }
        return nil
    }

    func resolvePlaybackAsset(trackID: String, remoteURL: URL?) async throws -> PlaybackAsset {
        try await resolvePlaybackAsset(
            trackID: trackID,
            remoteURL: remoteURL,
            preferredQuality: ProviderRegistry.shared.audioQualitySettings.downloadQuality
        )
    }

    func resolvePlaybackAsset(trackID: String, remoteURL: URL?, preferredQuality: AudioQualityTier) async throws -> PlaybackAsset {
        var lastReason: String = "Не найден совместимый с iOS формат (M4A/HLS)"
        var fallbackHLS: PlaybackAsset?
        var fallbackMuxed: PlaybackAsset?
        var sawAny403 = false

        func audioQualityRank(_ fmt: [String: Any]) -> Int {
            let q = ((fmt["audioQuality"] as? String) ?? "").uppercased()
            if q.contains("HIGH") { return 3 }
            if q.contains("MEDIUM") { return 2 }
            if q.contains("LOW") { return 1 }
            return 0
        }

        func tryResolveWithSpecs(_ specs: [PlayerClientSpec], poToken: String?, visitorData: String?) async throws -> PlaybackAsset? {
            for spec in specs {
                try Task.checkCancellation()
                var payload: [String: Any] = [
                    "videoId": trackID,
                    "contentCheckOk": true,
                    "racyCheckOk": true
                ]
                for (k, v) in spec.extraBody {
                    payload[k] = v
                }

                let json: [String: Any]
                do {
                    json = try await innertubePost(
                        endpoint: "player",
                        host: "https://youtubei.googleapis.com",
                        clientName: spec.name,
                        clientVersion: spec.version,
                        extraClientFields: spec.extraFields,
                        userAgent: spec.userAgent,
                        sendWebCookie: spec.sendWebCookie,
                        poTokenOverride: poToken,
                        visitorDataOverride: visitorData,
                        body: payload
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastReason = error.localizedDescription
                    continue
                }

                let playability = json["playabilityStatus"] as? [String: Any]
                let status = (playability?["status"] as? String) ?? ""
                if status != "OK" && status != "" {
                    if let reason = playability?["reason"] as? String, !reason.isEmpty {
                        lastReason = reason
                    }
                }

                guard let streamingData = json["streamingData"] as? [String: Any] else {
                    continue
                }

                var headers = ["User-Agent": spec.userAgent]
                if spec.sendWebCookie, let cookie = ProviderRegistry.shared.remoteConfig.youtubeCookie, !cookie.isEmpty {
                    headers["Cookie"] = cookie
                }

                let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
                let mp4Candidates = adaptive
                    .filter { isCompatibleMP4Audio($0) }
                    .sorted { lhs, rhs in
                        let lDefault = isDefaultAudioTrack(lhs)
                        let rDefault = isDefaultAudioTrack(rhs)
                        if lDefault != rDefault { return lDefault }

                        let lDrc = isDrcTrack(lhs)
                        let rDrc = isDrcTrack(rhs)
                        if lDrc != rDrc { return !lDrc }

                        let lb = lhs["bitrate"] as? Int ?? 0
                        let rb = rhs["bitrate"] as? Int ?? 0
                        let l140 = (lhs["itag"] as? Int) == 140
                        let r140 = (rhs["itag"] as? Int) == 140

                        switch preferredQuality {
                        case .standard:
                            let lTarget = abs(lb - 70_000)
                            let rTarget = abs(rb - 70_000)
                            if lTarget != rTarget { return lTarget < rTarget }
                        case .high, .maximum:
                            if l140 != r140 { return l140 }
                            let lq = audioQualityRank(lhs)
                            let rq = audioQualityRank(rhs)
                            if lq != rq { return lq > rq }
                            if lb != rb { return lb > rb }
                        }

                        let lsr = Int(lhs["audioSampleRate"] as? String ?? "") ?? 0
                        let rsr = Int(rhs["audioSampleRate"] as? String ?? "") ?? 0
                        return lsr > rsr
                    }

                var sawProbeFailure = false
                for fmt in mp4Candidates {
                    if let rawStreamURL = await resolveFormatURL(fmt) {
                        let streamURL = appendPoTokenIfNeeded(rawStreamURL, poToken: poToken)
                        if await probeStreamURL(streamURL, headers: headers, contentLength: parseContentLength(fmt)) {
                            let bps = fmt["bitrate"] as? Int
                            let kbps = bps.map { max(1, $0 / 1000) }
                            return PlaybackAsset(kind: .remoteDirect(url: streamURL, headers: headers, format: "M4A"), bitrateKbps: kbps)
                        } else {
                            sawProbeFailure = true
                            sawAny403 = true
                        }
                    }
                }

                if fallbackHLS == nil,
                   let hlsStr = streamingData["hlsManifestUrl"] as? String,
                   let rawHlsURL = URL(string: hlsStr) {
                    let hlsURL = appendPoTokenIfNeeded(rawHlsURL, poToken: poToken)
                    if await probeStreamURL(hlsURL, headers: headers) {
                        fallbackHLS = PlaybackAsset(kind: .remoteHLS(url: hlsURL, headers: headers, format: "HLS"), bitrateKbps: nil)
                    }
                }

                if fallbackMuxed == nil {
                    let formats = streamingData["formats"] as? [[String: Any]] ?? []
                    for fmt in formats where ((fmt["mimeType"] as? String) ?? "").lowercased().contains("mp4") {
                        if let rawStreamURL = await resolveFormatURL(fmt) {
                            let streamURL = appendPoTokenIfNeeded(rawStreamURL, poToken: poToken)
                            if await probeStreamURL(streamURL, headers: headers, contentLength: parseContentLength(fmt)) {
                                fallbackMuxed = PlaybackAsset(kind: .remoteDirect(url: streamURL, headers: headers, format: "MP4"), bitrateKbps: nil)
                                break
                            }
                        }
                    }
                }

                if sawProbeFailure {
                    lastReason = "YouTube вернул HTTP 403 при проверке потока"
                    await sessionStore.invalidateVisitorData()
                }
            }
            return nil
        }

        let specs = playerClientSpecs()
        let cachedPot = await MainActor.run { YouTubePoTokenService.shared.currentCachedToken() }
        if let found = try await tryResolveWithSpecs(
            specs,
            poToken: cachedPot?.poToken,
            visitorData: cachedPot?.visitorData
        ) {
            return found
        }

        if let hls = fallbackHLS { return hls }
        if let muxed = fallbackMuxed { return muxed }

        // Pass 2: Mint fresh WebKit BotGuard poToken if YouTube blocked streams past 1 MB with 403
        if sawAny403,
           let freshPot = await YouTubePoTokenService.shared.getOrMintSessionPoToken(videoID: trackID) {
            let mwebSpec = PlayerClientSpec(
                name: "MWEB",
                version: "2.20260601.01.00",
                extraFields: [:],
                userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1",
                sendWebCookie: false,
                extraBody: [:]
            )
            if let found = try await tryResolveWithSpecs(
                [specs[0], mwebSpec],
                poToken: freshPot.poToken,
                visitorData: freshPot.visitorData
            ) {
                return found
            }
            if let hls = fallbackHLS { return hls }
            if let muxed = fallbackMuxed { return muxed }
        }

        throw ProviderError.streamUnavailable(lastReason)
    }

    private func isDrcTrack(_ fmt: [String: Any]) -> Bool {
        if (fmt["isDrc"] as? Bool) == true { return true }
        if let xtags = (fmt["xtags"] as? String)?.lowercased(), xtags.contains("drc") {
            return true
        }
        return false
    }

    private func isCompatibleMP4Audio(_ fmt: [String: Any]) -> Bool {
        let mime = ((fmt["mimeType"] as? String) ?? "").lowercased()
        guard mime.contains("audio/mp4") else { return false }
        if mime.contains("opus") || mime.contains("ac-3") || mime.contains("ec-3") {
            return false
        }
        return true
    }

    private func isDefaultAudioTrack(_ fmt: [String: Any]) -> Bool {
        if let audioTrack = fmt["audioTrack"] as? [String: Any],
           let isDefault = audioTrack["audioIsDefault"] as? Bool {
            return isDefault
        }
        return true
    }

    private func fetchFirstPlayablePlayerJSON(videoID: String) async throws -> (json: [String: Any], userAgent: String) {
        var lastError: Error = ProviderError.streamUnavailable("Видео недоступно")
        for spec in playerClientSpecs() {
            var payload: [String: Any] = [
                "videoId": videoID,
                "contentCheckOk": true,
                "racyCheckOk": true
            ]
            for (k, v) in spec.extraBody {
                payload[k] = v
            }
            do {
                let res = try await innertubePost(
                    endpoint: "player",
                    host: "https://youtubei.googleapis.com",
                    clientName: spec.name,
                    clientVersion: spec.version,
                    extraClientFields: spec.extraFields,
                    userAgent: spec.userAgent,
                    sendWebCookie: spec.sendWebCookie,
                    body: payload
                )
                if res["videoDetails"] != nil || res["streamingData"] != nil {
                    return (res, spec.userAgent)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func resolveFormatURL(_ fmt: [String: Any]) async -> URL? {
        if let direct = fmt["url"] as? String, let url = URL(string: direct) {
            return url
        }
        guard let cipherStr = (fmt["signatureCipher"] as? String) ?? (fmt["cipher"] as? String) else {
            return nil
        }
        var comps = URLComponents()
        comps.percentEncodedQuery = cipherStr
        guard let items = comps.queryItems,
              let rawURL = items.first(where: { $0.name == "url" })?.value,
              let encryptedSig = items.first(where: { $0.name == "s" })?.value else {
            return nil
        }
        let sigParam = items.first(where: { $0.name == "sp" })?.value ?? "signature"
        guard let deciphered = await sessionStore.decipherSignature(encryptedSig) else {
            return nil
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#?")
        let encodedParam = sigParam.addingPercentEncoding(withAllowedCharacters: allowed) ?? sigParam
        let encodedSig = deciphered.addingPercentEncoding(withAllowedCharacters: allowed) ?? deciphered
        let separator = rawURL.contains("?") ? "&" : "?"
        return URL(string: "\(rawURL)\(separator)\(encodedParam)=\(encodedSig)")
    }

    func relatedTracks(trackID: String) async throws -> [RemoteTrack] {
        let json = try await innertubePost(
            endpoint: "next",
            sendWebCookie: true,
            body: [
                "videoId": trackID,
                "playlistId": "RDAMVM\(trackID)",
                "isAudioOnly": true
            ]
        )
        return extractTracksRecursively(from: json).filter { $0.remoteID != trackID }
    }

    private func findPrimaryPlaylistShelf(in node: Any) -> Any? {
        if let dict = node as? [String: Any] {
            if let shelf = dict["musicPlaylistShelfRenderer"] {
                return shelf
            }
            if let shelf = dict["musicShelfRenderer"] {
                return shelf
            }
            for key in dict.keys.sorted() {
                if let val = dict[key], let found = findPrimaryPlaylistShelf(in: val) {
                    return found
                }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findPrimaryPlaylistShelf(in: item) {
                    return found
                }
            }
        }
        return nil
    }

    private func findPlaylistContinuationRoot(in json: [String: Any]) -> Any? {
        if let contContents = json["continuationContents"] as? [String: Any] {
            if let playlistCont = contContents["musicPlaylistShelfContinuation"] {
                return playlistCont
            }
            if let shelfCont = contContents["musicShelfContinuation"] {
                return shelfCont
            }
            if let sectionCont = contContents["sectionListContinuation"] {
                return sectionCont
            }
        }
        if let actions = json["onResponseReceivedActions"] as? [[String: Any]] {
            for action in actions {
                if let append = action["appendContinuationItemsAction"] {
                    return append
                }
            }
        }
        return nil
    }

    private func extractVideoID(from url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        if host.contains("youtu.be") {
            return parts.first
        }
        if let first = parts.first, (first == "shorts" || first == "live" || first == "embed"), parts.count > 1 {
            return parts[1]
        }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        return comps?.queryItems?.first(where: { $0.name == "v" })?.value
    }

    private func extractPlaylistTitle(from json: [String: Any]) -> String? {
        if let header = json["header"] as? [String: Any] {
            if let detail = header["musicDetailHeaderRenderer"] as? [String: Any],
               let t = readRunsText(detail["title"]) {
                return t
            }
            if let responsive = header["musicResponsiveHeaderRenderer"] as? [String: Any],
               let t = readRunsText(responsive["title"]) {
                return t
            }
        }
        return findFirstHeaderTitle(in: json)
    }

    private func findFirstHeaderTitle(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let header = dict["musicResponsiveHeaderRenderer"] as? [String: Any],
               let t = readRunsText(header["title"]) {
                return t
            }
            for key in dict.keys.sorted() {
                if let v = dict[key], let found = findFirstHeaderTitle(in: v) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findFirstHeaderTitle(in: item) { return found }
            }
        }
        return nil
    }

    private func extractContinuationToken(from node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let nextCont = dict["nextContinuationData"] as? [String: Any],
               let token = nextCont["continuation"] as? String {
                return token
            }
            if let contCmd = dict["continuationCommand"] as? [String: Any],
               let token = contCmd["token"] as? String {
                return token
            }
            for key in dict.keys.sorted() {
                if let v = dict[key], let found = extractContinuationToken(from: v) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = extractContinuationToken(from: item) { return found }
            }
        }
        return nil
    }

    private func extractTracksRecursively(from node: Any) -> [RemoteTrack] {
        var results: [RemoteTrack] = []
        var seen = Set<String>()
        collectTracks(node: node, results: &results, seen: &seen)
        return results
    }

    private func collectTracks(node: Any, results: inout [RemoteTrack], seen: inout Set<String>) {
        if let dict = node as? [String: Any] {
            if let item = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let track = parseMusicListItem(item),
               !seen.contains(track.remoteID) {
                seen.insert(track.remoteID)
                results.append(track)
                return
            } else if let panelItem = dict["playlistPanelVideoRenderer"] as? [String: Any],
                      let track = parsePlaylistPanelItem(panelItem),
                      !seen.contains(track.remoteID) {
                seen.insert(track.remoteID)
                results.append(track)
                return
            }
            for key in dict.keys.sorted() {
                if let val = dict[key] {
                    collectTracks(node: val, results: &results, seen: &seen)
                }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectTracks(node: item, results: &results, seen: &seen)
            }
        }
    }

    private func isArtistRun(_ run: [String: Any]) -> Bool {
        guard let nav = run["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let configs = browse["browseEndpointContextSupportedConfigs"] as? [String: Any],
              let musicCfg = configs["browseEndpointContextMusicConfig"] as? [String: Any],
              let pageType = musicCfg["pageType"] as? String else {
            return false
        }
        return pageType == "MUSIC_PAGE_TYPE_ARTIST" || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL"
    }

    private func parseMusicListItem(_ dict: [String: Any]) -> RemoteTrack? {
        var videoID: String? = (dict["playlistItemData"] as? [String: Any])?["videoId"] as? String
        if videoID == nil {
            videoID = findVideoID(in: dict)
        }
        guard let vid = videoID, !vid.isEmpty else { return nil }

        let flexCols = dict["flexColumns"] as? [[String: Any]] ?? []
        var title = ""
        var artist = ""
        var duration: Double = 0

        if let firstCol = flexCols.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] {
            title = readRunsText(firstCol["text"]) ?? ""
        }
        if flexCols.count > 1,
           let secondCol = flexCols[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
           let runs = (secondCol["text"] as? [String: Any])?["runs"] as? [[String: Any]] {
            let explicitArtists = runs
                .filter { isArtistRun($0) }
                .compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            let allParts = runs
                .compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "•" && $0 != "&" && $0 != "," }

            if !explicitArtists.isEmpty {
                artist = explicitArtists.joined(separator: ", ")
            } else {
                let filtered = allParts.filter { part in
                    !Self.ignoredArtistBadges.contains(part.lowercased()) && parseTimeString(part) == nil
                }
                if let firstArtist = filtered.first {
                    artist = firstArtist
                }
            }

            for part in allParts.reversed() {
                if let parsed = parseTimeString(part) {
                    duration = parsed
                    break
                }
            }
        }

        if duration == 0,
           let fixedCols = dict["fixedColumns"] as? [[String: Any]],
           let fixed = fixedCols.first?["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any],
           let durText = readRunsText(fixed["text"]),
           let parsed = parseTimeString(durText) {
            duration = parsed
        }

        guard !title.isEmpty else { return nil }
        let thumbURL = extractBestThumbnail(from: dict["thumbnail"]) ?? URL(string: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg")

        return RemoteTrack(
            sourceID: id,
            remoteID: vid,
            title: title,
            artist: artist.isEmpty ? "YouTube Music" : artist,
            album: "",
            duration: duration,
            genre: "",
            tags: "",
            remoteURL: URL(string: "https://music.youtube.com/watch?v=\(vid)"),
            artworkURL: thumbURL
        )
    }

    private func parsePlaylistPanelItem(_ dict: [String: Any]) -> RemoteTrack? {
        guard let vid = dict["videoId"] as? String, !vid.isEmpty else { return nil }
        guard let title = readRunsText(dict["title"]), !title.isEmpty else { return nil }
        let artist = readRunsText(dict["shortBylineText"]) ?? readRunsText(dict["longBylineText"]) ?? "YouTube Music"
        let duration = readRunsText(dict["lengthText"]).flatMap(parseTimeString) ?? 0
        let thumbURL = extractBestThumbnail(from: dict["thumbnail"]) ?? URL(string: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg")

        return RemoteTrack(
            sourceID: id,
            remoteID: vid,
            title: title,
            artist: artist,
            album: "",
            duration: duration,
            genre: "",
            tags: "",
            remoteURL: URL(string: "https://music.youtube.com/watch?v=\(vid)"),
            artworkURL: thumbURL
        )
    }

    private func findVideoID(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let watch = dict["watchEndpoint"] as? [String: Any], let vid = watch["videoId"] as? String {
                return vid
            }
            for key in dict.keys.sorted() {
                if let v = dict[key], let found = findVideoID(in: v) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findVideoID(in: item) { return found }
            }
        }
        return nil
    }

    private func readRunsText(_ obj: Any?) -> String? {
        guard let dict = obj as? [String: Any] else { return nil }
        if let simple = dict["simpleText"] as? String { return simple }
        if let runs = dict["runs"] as? [[String: Any]] {
            let joined = runs.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private func extractBestThumbnail(from obj: Any?) -> URL? {
        guard let dict = obj as? [String: Any] else { return nil }
        if let renderer = dict["musicThumbnailRenderer"] as? [String: Any],
           let thumbObj = renderer["thumbnail"] as? [String: Any],
           let thumbs = thumbObj["thumbnails"] as? [[String: Any]],
           let last = thumbs.last?["url"] as? String {
            return URL(string: last)
        }
        if let thumbs = dict["thumbnails"] as? [[String: Any]],
           let last = thumbs.last?["url"] as? String {
            return URL(string: last)
        }
        return nil
    }

    private func parseTimeString(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 2 {
            return Double(parts[0] * 60 + parts[1])
        }
        return Double(parts[0] * 3600 + parts[1] * 60 + parts[2])
    }
}
