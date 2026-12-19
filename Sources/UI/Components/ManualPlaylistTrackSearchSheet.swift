import SwiftUI
import AVFoundation
import ImageIO
import UIKit

@MainActor
private final class TrackPreviewPlayerController: ObservableObject {
    @Published var previewingID: String?
    @Published var loadingID: String?

    private var previewPlayer: AVPlayer?
    private var autoStopTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var pausedMainPlayerForPreview = false

    deinit {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
        }
    }

    func togglePreview(remote: RemoteTrack) {
        let itemID = remote.id
        if previewingID == itemID || loadingID == itemID {
            stop(resumeMainIfPaused: true)
            return
        }
        stop(resumeMainIfPaused: false)

        if AudioPlayerManager.shared.isPlaying {
            AudioPlayerManager.shared.pause()
            pausedMainPlayerForPreview = true
        }

        loadingID = itemID
        let sourceID = remote.sourceID
        let remoteID = remote.remoteID
        let remoteURL = remote.remoteURL
        let tier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)

        resolveTask = Task.detached(priority: .utility) { [weak self] in
            guard let provider = ProviderRegistry.shared.provider(for: sourceID) else {
                await MainActor.run { [weak self] in self?.loadingID = nil }
                return
            }
            let asset = try? await provider.resolvePlaybackAsset(trackID: remoteID, remoteURL: remoteURL, preferredQuality: tier)
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self = self, self.loadingID == itemID else { return }
                self.loadingID = nil
                guard let asset else { return }
                let avAsset: AVAsset?
                switch asset.kind {
                case .remoteDirect(let url, let headers, _), .remoteHLS(let url, let headers, _):
                    avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                case .localFile(let url):
                    avAsset = AVURLAsset(url: url)
                case .localHLSBookmark:
                    avAsset = nil
                }
                guard let avAsset else { return }
                self.startPreviewPlayer(with: AVPlayerItem(asset: avAsset), id: itemID)
            }
        }
    }

    func togglePreview(localTrack: Track) {
        let itemID = localTrack.id
        if previewingID == itemID || loadingID == itemID {
            stop(resumeMainIfPaused: true)
            return
        }
        stop(resumeMainIfPaused: false)

        if AudioPlayerManager.shared.isPlaying {
            AudioPlayerManager.shared.pause()
            pausedMainPlayerForPreview = true
        }

        if let rel = localTrack.relativeAudioPath {
            loadingID = itemID
            resolveTask = Task.detached(priority: .utility) { [weak self] in
                let url = StorageManager.shared.resolveAudioURL(relativePath: rel)
                let exists = FileManager.default.fileExists(atPath: url.path)
                guard !Task.isCancelled else { return }

                await MainActor.run { [weak self] in
                    guard let self = self, self.loadingID == itemID else { return }
                    self.loadingID = nil
                    if exists {
                        self.startPreviewPlayer(with: AVPlayerItem(asset: AVURLAsset(url: url)), id: itemID)
                    } else {
                        self.fallbackRemotePreview(for: localTrack)
                    }
                }
            }
            return
        }

        fallbackRemotePreview(for: localTrack)
    }

    private func fallbackRemotePreview(for localTrack: Track) {
        guard localTrack.canStream else {
            stop(resumeMainIfPaused: true)
            return
        }
        let remote = RemoteTrack(
            sourceID: localTrack.sourceID,
            remoteID: localTrack.remoteID,
            title: localTrack.title,
            artist: localTrack.artist,
            album: localTrack.album,
            duration: localTrack.duration,
            genre: localTrack.genre,
            tags: localTrack.tags,
            remoteURL: localTrack.remoteURL.flatMap { URL(string: $0) },
            artworkURL: localTrack.artworkRemoteURL.flatMap { URL(string: $0) }
        )
        togglePreview(remote: remote)
    }

    private func startPreviewPlayer(with item: AVPlayerItem, id: String) {
        removeObservers()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        let p = AVPlayer(playerItem: item)
        previewPlayer = p
        previewingID = id

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.previewingID == id else { return }
                self.stop(resumeMainIfPaused: true)
            }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.previewingID == id else { return }
                self.stop(resumeMainIfPaused: true)
            }
        }

        p.play()

        autoStopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                self?.stop(resumeMainIfPaused: true)
            }
        }
    }

    private func removeObservers() {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
            self.failObserver = nil
        }
    }

    func stopAndCancelResume() {
        pausedMainPlayerForPreview = false
        stop(resumeMainIfPaused: false)
    }

    func stop(resumeMainIfPaused: Bool = true) {
        resolveTask?.cancel()
        resolveTask = nil
        autoStopTask?.cancel()
        autoStopTask = nil
        removeObservers()
        previewPlayer?.pause()
        previewPlayer?.replaceCurrentItem(with: nil)
        previewPlayer = nil
        previewingID = nil
        loadingID = nil

        if resumeMainIfPaused && pausedMainPlayerForPreview {
            pausedMainPlayerForPreview = false
            AudioPlayerManager.shared.play()
        }
    }
}

private final class RemoteThumbnailCache {
    static let shared = RemoteThumbnailCache()
    private let cache = NSCache<NSURL, UIImage>()

    private init() {
        cache.countLimit = 120
        cache.totalCostLimit = 24 * 1024 * 1024
    }

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func store(_ image: UIImage, for url: URL) {
        let cost = max(Int(image.size.width * image.size.height * image.scale * image.scale * 4), 1)
        cache.setObject(image, forKey: url as NSURL, cost: cost)
    }
}

private struct CachedRemoteThumbnailView: View {
    let url: URL?
    let size: CGFloat
    let cornerRadius: CGFloat
    let accentColor: Color

    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        let cached = url.flatMap { RemoteThumbnailCache.shared.image(for: $0) }
        let matched = (loaded?.url == url) ? loaded?.image : nil
        let displayImage = matched ?? cached

        Group {
            if let image = displayImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(accentColor.opacity(0.22))
                    .overlay(Image(systemName: "music.note").foregroundStyle(accentColor))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: url) {
            guard let url else {
                loaded = nil
                return
            }
            if let existing = RemoteThumbnailCache.shared.image(for: url) {
                if loaded?.url != url || loaded?.image !== existing {
                    loaded = (url: url, image: existing)
                }
                return
            }
            let targetPx = Int(size * 3)
            let fetched = await Task.detached(priority: .utility) { () -> UIImage? in
                guard !Task.isCancelled else { return nil }
                guard let (data, response) = try? await URLSession.shared.data(from: url),
                      let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      !Task.isCancelled else {
                    return nil
                }
                guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(targetPx, 120)
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                    return nil
                }
                return UIImage(cgImage: cg)
            }.value
            guard !Task.isCancelled, let fetched else { return }
            RemoteThumbnailCache.shared.store(fetched, for: url)
            loaded = (url: url, image: fetched)
        }
    }
}

struct ManualPlaylistTrackSearchSheet: View {
    enum Mode: Identifiable {
        case addMissing(playlist: Playlist, missing: PlaylistMissingTrack)
        case replaceTrack(playlists: [Playlist], oldTrack: Track)

        var id: String {
            switch self {
            case .addMissing(let pl, let m): return "missing:\(pl.id):\(m.id)"
            case .replaceTrack(let pls, let t): return "replace:\(pls.map(\.id).joined(separator: ",")):\(t.id)"
            }
        }
    }

    enum SearchSource: String, CaseIterable, Identifiable {
        case soundcloud = "SoundCloud"
        case youtube = "YouTube Music"
        case local = "Медиатека"

        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    let mode: Mode
    var onCompleted: (() -> Void)? = nil

    @StateObject private var preview = TrackPreviewPlayerController()
    @Namespace private var sourcePillNS

    @State private var query: String
    @State private var source: SearchSource = .soundcloud
    @State private var remoteResults: [RemoteTrack] = []
    @State private var localMatches: [Track] = []
    @State private var isSearching = false
    @State private var isApplying = false
    @State private var searchError: String?
    @State private var searchToken = UUID()
    @State private var searchTask: Task<Void, Never>?
    @State private var localMatchTask: Task<Void, Never>?

    private var originalTitle: String {
        switch mode {
        case .addMissing(_, let m): return m.originalTitle
        case .replaceTrack(_, let t): return t.displayTitle
        }
    }

    private var originalArtist: String {
        switch mode {
        case .addMissing(_, let m): return m.originalArtist
        case .replaceTrack(_, let t): return t.displayArtist
        }
    }

    private var originalDurationSec: Double {
        switch mode {
        case .addMissing(_, let m): return m.durationSec
        case .replaceTrack(_, let t): return t.duration
        }
    }

    private var navigationTitleText: String {
        switch mode {
        case .addMissing: return "Найти вручную"
        case .replaceTrack: return "Заменить трек"
        }
    }

    private func scheduleLocalMatchesUpdate(immediate: Bool = false) {
        localMatchTask?.cancel()
        guard source == .local else { return }
        if immediate {
            updateLocalMatches()
            return
        }
        localMatchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, source == .local else { return }
            updateLocalMatches()
        }
    }

    private func updateLocalMatches() {
        guard source == .local else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            localMatches = []
            return
        }
        localMatches = container.tracks.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.artist.localizedCaseInsensitiveContains(q) ||
            $0.displayTitle.localizedCaseInsensitiveContains(q) ||
            $0.displayArtist.localizedCaseInsensitiveContains(q)
        }
    }

    init(mode: Mode, onCompleted: (() -> Void)? = nil) {
        self.mode = mode
        self.onCompleted = onCompleted
        let initialQuery: String
        switch mode {
        case .addMissing(_, let m):
            let a = m.originalArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = m.originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            initialQuery = a.isEmpty ? t : "\(a) \(t)"
        case .replaceTrack(_, let t):
            let a = t.displayArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = t.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            initialQuery = a.isEmpty ? title : "\(a) \(title)"
        }
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientTopGlowBackground(topGlowOpacity: 0.18)

                VStack(spacing: 12) {
                    referenceCard
                        .padding(.horizontal, 16)
                        .padding(.top, 6)

                    searchControls
                        .padding(.horizontal, 16)

                    if isSearching {
                        Spacer()
                        ProgressView("Ищем в \(source.rawValue)...")
                            .tint(theme.accentColor)
                            .foregroundStyle(theme.secondaryTextColor)
                        Spacer()
                    } else if let err = searchError {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.title2)
                                .foregroundStyle(theme.dangerColor)
                            Text(err)
                                .font(.subheadline)
                                .foregroundStyle(theme.secondaryTextColor)
                                .multilineTextAlignment(.center)
                            Button("Повторить") { runSearch() }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding()
                        Spacer()
                    } else if source == .local {
                        localResultsView
                    } else {
                        remoteResultsView
                    }
                }
            }
            .navigationTitle(navigationTitleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") {
                        preview.stop(resumeMainIfPaused: true)
                        dismiss()
                    }
                }
            }
            .onAppear {
                if source == .local {
                    scheduleLocalMatchesUpdate(immediate: true)
                } else {
                    runSearch()
                }
            }
            .onChange(of: query) { _, _ in
                scheduleLocalMatchesUpdate()
            }
            .onChange(of: container.tracks.count) { _, _ in
                scheduleLocalMatchesUpdate()
            }
            .onDisappear {
                searchTask?.cancel()
                searchTask = nil
                localMatchTask?.cancel()
                localMatchTask = nil
                preview.stop(resumeMainIfPaused: true)
            }
        }
    }

    private var referenceCard: some View {
        HStack(spacing: 12) {
            Image(systemName: mode.isReplace ? "arrow.triangle.2.circlepath" : "exclamationmark.magnifyingglass")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(theme.accentColor)
                .frame(width: 38, height: 38)
                .background(theme.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(originalTitle)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(theme.primaryTextColor)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(originalArtist.isEmpty ? "Исполнитель не указан" : originalArtist)
                        .lineLimit(1)
                    if originalDurationSec > 0 {
                        Text("•")
                        Text(formatDuration(originalDurationSec))
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(theme.secondaryTextColor)
            }

            Spacer(minLength: 4)
        }
        .padding(12)
        .liquidGlass(cornerRadius: 14)
    }

    private var searchControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Запрос для поиска...", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { runSearch() }

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }

                Button("Найти") {
                    runSearch()
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(theme.onAccentColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(theme.accentColor, in: Capsule())
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlass(cornerRadius: 14)

            // Quick query helper chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if !originalArtist.isEmpty && !originalTitle.isEmpty {
                        quickChip("Артист + трек") {
                            query = "\(originalArtist) \(originalTitle)"
                            runSearch()
                        }
                    }
                    if !originalTitle.isEmpty {
                        quickChip("Только название") {
                            query = originalTitle
                            runSearch()
                        }
                    }
                }
            }

            // Sliding Liquid Glass source segmented control
            HStack(spacing: 4) {
                ForEach(SearchSource.allCases) { item in
                    let active = (source == item)
                    Button {
                        theme.triggerHaptic(.light)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) {
                            source = item
                        }
                        if item == .local {
                            searchTask?.cancel()
                            searchTask = nil
                            isSearching = false
                            searchError = nil
                            scheduleLocalMatchesUpdate(immediate: true)
                        } else {
                            localMatchTask?.cancel()
                            runSearch()
                        }
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 12, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? theme.primaryTextColor : theme.secondaryTextColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background {
                                if active {
                                    Capsule()
                                        .fill(Color.white.opacity(0.14))
                                        .overlay(
                                            Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.5)
                                        )
                                        .matchedGeometryEffect(id: "manualSearchSourcePill", in: sourcePillNS)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .liquidGlassCapsule()
        }
    }

    private func quickChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            theme.triggerHaptic(.light)
            action()
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.primaryTextColor)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .liquidGlassCapsule()
        }
        .buttonStyle(.pressScale)
    }

    private var remoteResultsView: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 10) {
                if remoteResults.isEmpty {
                    Text("Ничего не найдено. Попробуйте «Только название» или выберите YouTube Music.")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryTextColor)
                        .multilineTextAlignment(.center)
                        .padding(.top, 36)
                        .padding(.horizontal, 24)
                } else {
                    ForEach(remoteResults) { remote in
                        remoteRow(remote)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private var localResultsView: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 10) {
                if localMatches.isEmpty {
                    Text("В медиатеке совпадений не найдено")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryTextColor)
                        .padding(.top, 36)
                } else {
                    ForEach(localMatches) { track in
                        localRow(track)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private func remoteRow(_ remote: RemoteTrack) -> some View {
        let isPreviewing = (preview.previewingID == remote.id)
        let isLoadingPreview = (preview.loadingID == remote.id)
        let badgeText = remote.sourceID == "soundcloud" ? "SC • AAC/MP3" : "YT"

        return HStack(spacing: 10) {
            CachedRemoteThumbnailView(
                url: remote.artworkURL,
                size: 46,
                cornerRadius: 8,
                accentColor: theme.accentColor
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(remote.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.primaryTextColor)
                    .lineLimit(1)

                Text(remote.artist)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(badgeText)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.accentColor.opacity(0.14), in: Capsule())

                    if remote.duration > 0 {
                        Text(formatDuration(remote.duration))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(theme.secondaryTextColor)

                        if originalDurationSec > 0 {
                            let diff = Int(abs(remote.duration - originalDurationSec).rounded())
                            Text(diff <= 6 ? "≈ оригинал" : "Δ \(diff)с")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(diff <= 6 ? theme.offlineGreen : .orange)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                preview.togglePreview(remote: remote)
            } label: {
                Group {
                    if isLoadingPreview {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: isPreviewing ? "stop.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(isPreviewing ? theme.accentColor : .white)
                    }
                }
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .frame(width: 42, height: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)

            Button {
                applySelection(remote: remote, localTrack: nil)
            } label: {
                Text(mode.isReplace ? "Заменить" : "Добавить")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(theme.onAccentColor)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(theme.accentColor, in: Capsule())
            }
            .buttonStyle(.pressScale)
            .disabled(isApplying)
        }
        .padding(10)
        .lplayCalmSurface(cornerRadius: 14)
    }

    private func localRow(_ track: Track) -> some View {
        let isPreviewing = (preview.previewingID == track.id)
        let isLoadingPreview = (preview.loadingID == track.id)

        return HStack(spacing: 10) {
            ArtworkView(track: track, cornerRadius: 8, size: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text(track.displayTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.primaryTextColor)
                    .lineLimit(1)

                Text(track.displayArtist)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(track.sourceBadge)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.accentColor.opacity(0.14), in: Capsule())

                    if track.duration > 0 {
                        Text(track.formattedDuration)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                preview.togglePreview(localTrack: track)
            } label: {
                Group {
                    if isLoadingPreview {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: isPreviewing ? "stop.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(isPreviewing ? theme.accentColor : .white)
                    }
                }
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .frame(width: 42, height: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)

            Button {
                applySelection(remote: nil, localTrack: track)
            } label: {
                Text(mode.isReplace ? "Заменить" : "Добавить")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(theme.onAccentColor)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(theme.accentColor, in: Capsule())
            }
            .buttonStyle(.pressScale)
            .disabled(isApplying)
        }
        .padding(10)
        .lplayCalmSurface(cornerRadius: 14)
    }

    private func runSearch() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, source != .local else { return }

        let token = UUID()
        searchToken = token
        isSearching = true
        searchError = nil
        let provider: RemoteMediaProvider = (source == .soundcloud)
            ? ProviderRegistry.shared.soundCloud
            : ProviderRegistry.shared.youtubeMusic

        searchTask = Task.detached(priority: .utility) {
            do {
                let page = try await provider.searchPage(query: q, cursor: nil)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard searchToken == token else { return }
                    remoteResults = page.tracks
                    isSearching = false
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard searchToken == token else { return }
                    searchError = error.localizedDescription
                    isSearching = false
                }
            }
        }
    }

    private func applySelection(remote: RemoteTrack?, localTrack: Track?) {
        guard !isApplying else { return }
        isApplying = true
        preview.stopAndCancelResume()
        theme.triggerHaptic(.medium)

        Task {
            switch mode {
            case .addMissing(let playlist, let missing):
                _ = await container.addMissingTrack(missing, toPlaylist: playlist, remote: remote, localTrack: localTrack)
            case .replaceTrack(let playlists, let oldTrack):
                _ = await container.replaceTrack(oldTrack, inPlaylists: playlists, remote: remote, localTrack: localTrack)
            }
            await MainActor.run {
                isApplying = false
                onCompleted?()
                dismiss()
            }
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private extension ManualPlaylistTrackSearchSheet.Mode {
    var isReplace: Bool {
        if case .replaceTrack = self { return true }
        return false
    }
}
