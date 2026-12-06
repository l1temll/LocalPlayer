import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine
import SwiftUI

@MainActor
final class AudioPlayerManager: ObservableObject {
    static let shared = AudioPlayerManager()

    @Published private(set) var queueItems: [QueueItem] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isLoadingStream: Bool = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isShuffle: Bool = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published var isAutoplayEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isAutoplayEnabled, forKey: "lp_autoplay_infinity")
        }
    }
    @Published var mixOnlineRecommendations: Bool = true {
        didSet {
            UserDefaults.standard.set(mixOnlineRecommendations, forKey: "lp_mix_online_recs")
        }
    }
    @Published var audioQualitySettings: AudioQualitySettings = ProviderRegistry.shared.audioQualitySettings {
        didSet {
            ProviderRegistry.shared.updateAudioQualitySettings(audioQualitySettings)
            prefetchedNext = nil
            let peak = audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi).preferredPeakBitRate
            player.currentItem?.preferredPeakBitRate = peak
        }
    }
    @Published private(set) var playbackBadge: String = ""
    @Published private(set) var lastError: String?
    @Published private(set) var activeWaveMode: WaveMode?
    @Published private(set) var discoveredTrackIDs: Set<String> = []
    @Published private(set) var currentArtworkImage: UIImage?
    @Published private(set) var artworkColors: [Color] = [Color(hex: "#FA243C").opacity(0.45), Color(white: 0.08)]

    var queue: [Track] {
        queueItems.map(\.track)
    }

    var currentTrack: Track? {
        guard queueItems.indices.contains(currentIndex) else { return nil }
        return queueItems[currentIndex].track
    }

    var onHistoryUpdated: (() -> Void)?
    var onLibraryDiscoveredTracks: (() -> Void)?

    private let player = AVPlayer()
    private var originalQueue: [QueueItem] = []
    private var queueGeneration = UUID()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var itemStatusObserver: NSKeyValueObservation?
    private var timeControlObserver: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?
    private var autoSkipTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var waveEnrichTask: Task<Void, Never>?
    private var prefetchedNext: (trackID: String, asset: AVURLAsset, badge: String, peakBitRate: Double)?

    private var consecutiveErrors: Int = 0
    private var pendingRestoreTime: Double?
    private var lastPersistedTime: Double = 0
    private var resolveBgTaskID: UIBackgroundTaskIdentifier = .invalid
    private var isRefillingWave: Bool = false
    private var wasPlayingBeforeInterruption: Bool = false

    private var trackStartedAt: TimeInterval = 0
    private var accumulatedListenTime: Double = 0
    private var lastTickTime: Date?
    private var activeTelemetryTrackID: String?

    private init() {
        if UserDefaults.standard.object(forKey: "lp_autoplay_infinity") != nil {
            self.isAutoplayEnabled = UserDefaults.standard.bool(forKey: "lp_autoplay_infinity")
        }
        if UserDefaults.standard.object(forKey: "lp_mix_online_recs") != nil {
            self.mixOnlineRecommendations = UserDefaults.standard.bool(forKey: "lp_mix_online_recs")
        }
        player.automaticallyWaitsToMinimizeStalling = true
        prepareAudioSessionCategory()
        configureRemoteCommands()
        observeAudioInterruptions()
        observePeriodicTime()
        observeTimeControlStatus()
        restoreSavedQueue()
    }

    // MARK: - Audio Session & Interruptions

    private func prepareAudioSessionCategory() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
        } catch {
            print("AVAudioSession category error: \(error)")
        }
    }

    private func activateAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            print("AVAudioSession activate error: \(error)")
        }
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func observeAudioInterruptions() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }

            let optionsVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsVal)

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying {
                        self.pause()
                    }
                case .ended:
                    let shouldResume = self.wasPlayingBeforeInterruption && options.contains(.shouldResume)
                    self.wasPlayingBeforeInterruption = false
                    if shouldResume {
                        self.play()
                    }
                @unknown default:
                    break
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let reasonVal = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonVal) else { return }

            if reason == .oldDeviceUnavailable {
                Task { @MainActor [weak self] in
                    self?.pause()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.prepareAudioSessionCategory()
                if self.isPlaying {
                    self.activateAudioSession()
                }
                self.updateNowPlayingInfo()
            }
        }
    }

    private func observePeriodicTime() {
        let interval = CMTime(seconds: 0.4, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 {
                    self.currentTime = sec
                }
                if let itemDur = self.player.currentItem?.duration.seconds, itemDur.isFinite && itemDur > 0 {
                    self.duration = itemDur
                }
                if self.isPlaying {
                    let now = Date()
                    if let last = self.lastTickTime {
                        let dt = now.timeIntervalSince(last)
                        if dt > 0 && dt < 2.0 {
                            self.accumulatedListenTime += dt
                        }
                    }
                    self.lastTickTime = now

                    if abs(self.currentTime - self.lastPersistedTime) >= 5.0 {
                        self.lastPersistedTime = self.currentTime
                        self.persistQueueState()
                    }

                    if self.duration > 0 && (self.duration - self.currentTime) <= 15.0 {
                        self.prefetchUpcomingTrackIfNeeded()
                    }
                }
            }
        }
    }

    // MARK: - Queue & Playback Control

    func playQueue(_ tracks: [Track], startIndex: Int = 0, waveMode: WaveMode? = nil) {
        guard !tracks.isEmpty else { return }
        flushListeningEvent(wasSkipped: true)
        ThemeManager.shared.triggerHaptic(.light)
        queueGeneration = UUID()
        consecutiveErrors = 0
        pendingRestoreTime = nil
        autoSkipTask?.cancel()

        self.activeWaveMode = waveMode
        let items = tracks.map { QueueItem(track: $0) }
        self.originalQueue = items

        if isShuffle && waveMode == nil {
            let safeIdx = min(max(0, startIndex), items.count - 1)
            let chosen = items[safeIdx]
            var rest = items
            rest.remove(at: safeIdx)
            rest.shuffle()
            self.queueItems = [chosen] + rest
            self.currentIndex = 0
        } else {
            self.queueItems = items
            self.currentIndex = min(max(0, startIndex), items.count - 1)
        }

        persistQueueState()
        loadAndPlayCurrent(autoPlay: true)

        if waveMode == .myWave && NetworkMonitor.shared.isConnected && mixOnlineRecommendations {
            enrichMyWaveOnline(generation: queueGeneration, seed: currentTrack)
        }
    }

    func playQueueItem(at index: Int) {
        guard queueItems.indices.contains(index) else { return }
        flushListeningEvent(wasSkipped: true)
        ThemeManager.shared.triggerHaptic(.light)
        consecutiveErrors = 0
        pendingRestoreTime = nil
        autoSkipTask?.cancel()
        currentIndex = index
        persistQueueState()
        loadAndPlayCurrent(autoPlay: true)

        if waveMode == .myWave && NetworkMonitor.shared.isConnected && mixOnlineRecommendations {
            enrichMyWaveOnline(generation: queueGeneration, seed: currentTrack)
        }
    }

    func enqueueNext(_ track: Track) {
        ThemeManager.shared.triggerHaptic(.light)
        if queueItems.isEmpty {
            playQueue([track])
            return
        }
        let item = QueueItem(track: track)
        let insertIdx = min(currentIndex + 1, queueItems.count)
        queueItems.insert(item, at: insertIdx)
        originalQueue.append(item)
        persistQueueState()
    }

    func removeFromQueue(at offsets: IndexSet) {
        guard !queueItems.isEmpty else { return }
        let wasPlaying = isPlaying
        let removedCurrent = offsets.contains(currentIndex)
        let removedIDs = Set(offsets.compactMap { queueItems.indices.contains($0) ? queueItems[$0].id : nil })
        let currentItemID = queueItems.indices.contains(currentIndex) ? queueItems[currentIndex].id : nil

        queueItems.remove(atOffsets: offsets)
        originalQueue.removeAll { removedIDs.contains($0.id) }

        if queueItems.isEmpty {
            stop()
            return
        }
        if removedCurrent {
            currentIndex = min(currentIndex, queueItems.count - 1)
            pendingRestoreTime = nil
            loadAndPlayCurrent(autoPlay: wasPlaying)
        } else if let cid = currentItemID, let newIdx = queueItems.firstIndex(where: { $0.id == cid }) {
            currentIndex = newIdx
        }
        persistQueueState()
    }

    func removeTrack(id trackID: String) {
        guard queueItems.contains(where: { $0.track.id == trackID }) || originalQueue.contains(where: { $0.track.id == trackID }) else {
            return
        }
        let wasPlaying = isPlaying
        let wasPlayingCurrent = (currentTrack?.id == trackID)
        let currentItemID = queueItems.indices.contains(currentIndex) ? queueItems[currentIndex].id : nil

        queueItems.removeAll { $0.track.id == trackID }
        originalQueue.removeAll { $0.track.id == trackID }
        if prefetchedNext?.trackID == trackID {
            prefetchedNext = nil
        }

        if queueItems.isEmpty {
            stop()
            return
        }

        if wasPlayingCurrent {
            currentIndex = min(currentIndex, queueItems.count - 1)
            pendingRestoreTime = nil
            loadAndPlayCurrent(autoPlay: wasPlaying)
        } else if let cid = currentItemID, let newIdx = queueItems.firstIndex(where: { $0.id == cid }) {
            currentIndex = newIdx
        } else {
            currentIndex = min(currentIndex, queueItems.count - 1)
        }
        persistQueueState()
    }

    func moveInQueue(from source: IndexSet, to destination: Int) {
        let currentItemID = queueItems.indices.contains(currentIndex) ? queueItems[currentIndex].id : nil
        queueItems.move(fromOffsets: source, toOffset: destination)
        if !isShuffle {
            originalQueue = queueItems
        }
        if let cid = currentItemID, let newIdx = queueItems.firstIndex(where: { $0.id == cid }) {
            currentIndex = newIdx
        }
        persistQueueState()
    }

    func refreshTrackMetadata(trackID: String) {
        guard let updated = DatabaseManager.shared.fetchTrack(id: trackID) else { return }
        for idx in queueItems.indices where queueItems[idx].track.id == trackID {
            queueItems[idx].track = updated
        }
        for idx in originalQueue.indices where originalQueue[idx].track.id == trackID {
            originalQueue[idx].track = updated
        }
        if currentTrack?.id == trackID {
            updateNowPlayingInfo()
        }
    }

    func retryCurrentTrack() {
        guard currentTrack != nil else { return }
        consecutiveErrors = 0
        autoSkipTask?.cancel()
        loadAndPlayCurrent(autoPlay: true)
    }

    func togglePlayPause() {
        ThemeManager.shared.triggerHaptic(.medium)
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        if player.currentItem == nil, currentTrack != nil {
            loadAndPlayCurrent(autoPlay: true)
            return
        }
        activateAudioSession()
        player.play()
        isPlaying = true
        lastTickTime = Date()
        updateNowPlayingInfo()
    }

    func pause() {
        autoSkipTask?.cancel()
        endResolveBackgroundTask()
        player.pause()
        isPlaying = false
        lastTickTime = nil
        updateNowPlayingInfo()
        persistQueueState()
    }

    func stop() {
        flushListeningEvent(wasSkipped: false)
        queueGeneration = UUID()
        loadTask?.cancel()
        autoSkipTask?.cancel()
        prefetchTask?.cancel()
        prefetchedNext = nil
        endResolveBackgroundTask()
        player.pause()
        player.replaceCurrentItem(with: nil)
        deactivateAudioSession()
        isPlaying = false
        isLoadingStream = false
        wasPlayingBeforeInterruption = false
        currentTime = 0
        duration = 0
        queueItems = []
        originalQueue = []
        currentIndex = 0
        currentArtworkImage = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? FileManager.default.removeItem(at: StorageManager.shared.queueStateURL)
    }

    func seek(to seconds: Double) {
        let target = max(0, min(seconds, max(duration, 0)))
        if player.currentItem == nil {
            currentTime = target
            pendingRestoreTime = target
            updateNowPlayingInfo()
            persistQueueState()
            return
        }
        let cm = CMTime(seconds: target, preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.currentTime = target
                self?.updateNowPlayingInfo()
                self?.persistQueueState()
            }
        }
    }

    func nextTrack(userInitiated: Bool = true) {
        guard !queueItems.isEmpty else { return }
        autoSkipTask?.cancel()
        if userInitiated {
            ThemeManager.shared.triggerHaptic(.light)
            consecutiveErrors = 0
            pendingRestoreTime = nil
        }
        flushListeningEvent(wasSkipped: userInitiated)

        if !userInitiated && repeatMode == .one {
            seek(to: 0)
            play()
            return
        }

        if currentIndex + 1 < queueItems.count {
            currentIndex += 1
            persistQueueState()
            loadAndPlayCurrent(autoPlay: true)
            if (activeWaveMode != nil || isAutoplayEnabled) && (queueItems.count - currentIndex) <= 4 {
                refillEndlessWave(advanceOnFinish: false)
            }
        } else if repeatMode == .all {
            currentIndex = 0
            persistQueueState()
            loadAndPlayCurrent(autoPlay: true)
        } else if activeWaveMode != nil || isAutoplayEnabled {
            refillEndlessWave(advanceOnFinish: true)
        } else {
            pause()
            seek(to: 0)
        }
    }

    private func enrichMyWaveOnline(generation: UUID, seed: Track?) {
        waveEnrichTask?.cancel()
        waveEnrichTask = Task { [weak self] in
            guard let self = self else { return }
            let allTracks = DatabaseManager.shared.fetchAllTracks()
            let profile = RecommendationEngine.shared.buildTasteProfile(allTracks: allTracks, seedTrack: seed)
            let remoteDiscoveries = await RecommendationEngine.shared.fetchOnlineDiscoveries(profile: profile, limit: 16)
            guard !Task.isCancelled, !remoteDiscoveries.isEmpty else { return }

            let stored = DatabaseManager.shared.batchUpsertTracks(remoteDiscoveries.map { $0.toTrack() })
            await MainActor.run {
                guard self.queueGeneration == generation, !self.queueItems.isEmpty else { return }
                self.onLibraryDiscoveredTracks?()

                let existingIDs = Set(self.queueItems.map(\.track.id))
                let freshOnly = stored.filter { !existingIDs.contains($0.id) }
                guard !freshOnly.isEmpty else { return }

                for t in freshOnly { self.discoveredTrackIDs.insert(t.id) }

                var insertAt = min(self.currentIndex + 2, self.queueItems.count)
                for track in freshOnly {
                    let item = QueueItem(track: track)
                    if insertAt <= self.queueItems.count {
                        self.queueItems.insert(item, at: insertAt)
                        self.originalQueue.append(item)
                        insertAt = min(insertAt + 2, self.queueItems.count)
                    } else {
                        self.queueItems.append(item)
                        self.originalQueue.append(item)
                    }
                }
                self.persistQueueState()
            }
        }
    }

    private func refillEndlessWave(advanceOnFinish: Bool = true) {
        guard !isRefillingWave else { return }
        isRefillingWave = true

        let generation = queueGeneration
        let mode = activeWaveMode ?? .myWave
        let seed = currentTrack
        let isOnline = NetworkMonitor.shared.isConnected

        Task {
            defer {
                Task { @MainActor [weak self] in
                    self?.isRefillingWave = false
                }
            }

            var storedOnline: [Track] = []
            if isOnline && mixOnlineRecommendations {
                let allTracksNow = DatabaseManager.shared.fetchAllTracks()
                let profile = RecommendationEngine.shared.buildTasteProfile(allTracks: allTracksNow, seedTrack: seed)
                let discoveries = await RecommendationEngine.shared.fetchOnlineDiscoveries(profile: profile, limit: 14)
                if !discoveries.isEmpty {
                    storedOnline = DatabaseManager.shared.batchUpsertTracks(discoveries.map { $0.toTrack() })
                    await MainActor.run {
                        self.onLibraryDiscoveredTracks?()
                    }
                }
            }

            await MainActor.run {
                guard self.queueGeneration == generation, !self.queueItems.isEmpty else { return }

                let allTracks = DatabaseManager.shared.fetchAllTracks()
                let localFresh = RecommendationEngine.shared.buildQueue(
                    mode: mode,
                    allTracks: allTracks,
                    seedTrack: seed,
                    offlineOnly: !NetworkMonitor.shared.isConnected,
                    limit: 24
                )

                let existingQueueIDs = Set(self.queueItems.suffix(30).map(\.track.id))
                let onlineFiltered = storedOnline.filter { !existingQueueIDs.contains($0.id) }
                let localFiltered = localFresh.filter { !existingQueueIDs.contains($0.id) }

                for t in onlineFiltered { self.discoveredTrackIDs.insert(t.id) }

                // Interleave 50/50 online discoveries + library favorites
                var blended: [Track] = []
                var seen = Set<String>()
                let maxCount = max(onlineFiltered.count, localFiltered.count)
                for idx in 0..<maxCount {
                    if idx < onlineFiltered.count {
                        let t = onlineFiltered[idx]
                        if seen.insert(t.id).inserted { blended.append(t) }
                    }
                    if idx < localFiltered.count {
                        let t = localFiltered[idx]
                        if seen.insert(t.id).inserted { blended.append(t) }
                    }
                }

                let finalTracks = blended.isEmpty ? localFresh : blended
                let additions = finalTracks.map { QueueItem(track: $0) }
                if !additions.isEmpty {
                    self.queueItems.append(contentsOf: additions)
                    self.originalQueue.append(contentsOf: additions)
                    if advanceOnFinish {
                        let nextIdx = self.currentIndex + 1
                        if self.queueItems.indices.contains(nextIdx) {
                            self.currentIndex = nextIdx
                            self.persistQueueState()
                            self.loadAndPlayCurrent(autoPlay: true)
                        }
                    } else {
                        self.persistQueueState()
                    }
                } else if advanceOnFinish {
                    self.pause()
                }
            }
        }
    }

    func previousTrack() {
        guard !queueItems.isEmpty else { return }
        ThemeManager.shared.triggerHaptic(.light)
        consecutiveErrors = 0
        pendingRestoreTime = nil
        autoSkipTask?.cancel()

        if currentTime > 3.5 {
            seek(to: 0)
            return
        }
        flushListeningEvent(wasSkipped: true)
        if currentIndex > 0 {
            currentIndex -= 1
        } else if repeatMode == .all {
            currentIndex = queueItems.count - 1
        } else {
            seek(to: 0)
            return
        }
        persistQueueState()
        loadAndPlayCurrent(autoPlay: true)

        if waveMode == .myWave && NetworkMonitor.shared.isConnected && mixOnlineRecommendations {
            enrichMyWaveOnline(generation: queueGeneration, seed: currentTrack)
        }
    }

    func toggleShuffle() {
        ThemeManager.shared.triggerHaptic(.light)
        isShuffle.toggle()
        guard queueItems.indices.contains(currentIndex) else { return }
        let currentItem = queueItems[currentIndex]

        if isShuffle {
            var rest = queueItems.filter { $0.id != currentItem.id }
            rest.shuffle()
            queueItems = [currentItem] + rest
            currentIndex = 0
        } else if !originalQueue.isEmpty {
            queueItems = originalQueue
            currentIndex = queueItems.firstIndex(where: { $0.id == currentItem.id }) ?? 0
        }
        persistQueueState()
    }

    func cycleRepeatMode() {
        ThemeManager.shared.triggerHaptic(.light)
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        persistQueueState()
    }

    // MARK: - Artwork & Dynamic Color Refresh

    private func applyArtworkAndExtractColors(_ img: UIImage, for trackID: String) {
        let fallback = ThemeManager.shared.accentColor
        self.currentArtworkImage = img
        self.updateNowPlayingInfo()

        Task.detached(priority: .utility) {
            let extracted = ArtworkColorExtractor.extractColors(from: img, fallbackAccent: fallback)
            await MainActor.run { [weak self] in
                guard let self = self, self.currentTrack?.id == trackID else { return }
                self.artworkColors = extracted
            }
        }
    }

    func refreshCurrentArtwork(for track: Track) {
        let fallback = ThemeManager.shared.accentColor
        if let rel = track.relativeArtworkPath,
           let img = StorageManager.shared.loadArtwork(relativePath: rel) {
            applyArtworkAndExtractColors(img, for: track.id)
            return
        }
        self.currentArtworkImage = nil
        self.artworkColors = [fallback.opacity(0.45), Color(white: 0.08)]

        guard let artStr = track.artworkRemoteURL,
              let url = URL(string: artStr),
              NetworkMonitor.shared.isConnected else { return }

        Task {
            if let (data, _) = try? await URLSession.shared.data(from: url) {
                let relPath = await Task.detached(priority: .utility) { () -> String? in
                    guard let rel = StorageManager.shared.saveDownsampledArtwork(data: data, trackID: track.id) else {
                        return nil
                    }
                    DatabaseManager.shared.updateArtworkPath(trackID: track.id, relativeArtworkPath: rel)
                    return rel
                }.value

                if let relPath = relPath,
                   let img = StorageManager.shared.loadArtwork(relativePath: relPath) {
                    await MainActor.run {
                        guard self.currentTrack?.id == track.id else { return }
                        self.applyArtworkAndExtractColors(img, for: track.id)
                    }
                }
            }
        }
    }

    // MARK: - Prefetch Next Track

    private func prefetchUpcomingTrackIfNeeded() {
        let nextIdx = currentIndex + 1
        guard queueItems.indices.contains(nextIdx) else { return }
        let nextTrack = queueItems[nextIdx].track
        if nextTrack.isAvailableOffline || !nextTrack.canStream { return }
        if prefetchedNext?.trackID == nextTrack.id || prefetchTask != nil { return }
        guard NetworkMonitor.shared.isConnected,
              let provider = ProviderRegistry.shared.provider(for: nextTrack.sourceID) else { return }

        prefetchTask = Task {
            defer {
                Task { @MainActor [weak self] in
                    self?.prefetchTask = nil
                }
            }
            do {
                let remoteURL = nextTrack.remoteURL.flatMap { URL(string: $0) }
                let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
                let resolved = try await provider.resolvePlaybackAsset(trackID: nextTrack.remoteID, remoteURL: remoteURL, preferredQuality: streamTier)
                try Task.checkCancellation()

                await MainActor.run {
                    let kbpsSuffix = resolved.bitrateKbps.map { " \($0)k" } ?? ""
                    let peak = streamTier.preferredPeakBitRate
                    switch resolved.kind {
                    case .remoteDirect(let url, let headers, let fmt):
                        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        self.prefetchedNext = (nextTrack.id, asset, "Поток • \(nextTrack.sourceBadge) \(fmt)\(kbpsSuffix)", peak)
                    case .remoteHLS(let url, let headers, _):
                        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        self.prefetchedNext = (nextTrack.id, asset, "Поток • \(nextTrack.sourceBadge) HLS\(kbpsSuffix)", peak)
                    default:
                        break
                    }
                }
            } catch {
                // Ignore prefetch errors
            }
        }
    }

    // MARK: - Loading Current Track

    private func loadAndPlayCurrent(autoPlay: Bool = true) {
        loadTask?.cancel()
        clearItemObservers()
        lastError = nil
        currentTime = pendingRestoreTime ?? 0

        guard queueItems.indices.contains(currentIndex) else { return }
        let queuedTrack = queueItems[currentIndex].track
        let track = DatabaseManager.shared.fetchTrack(id: queuedTrack.id) ?? queuedTrack
        queueItems[currentIndex].track = track
        duration = track.duration
        refreshCurrentArtwork(for: track)

        startTelemetry(for: track.id)

        if let relAudio = track.relativeAudioPath {
            let fileURL = StorageManager.shared.resolveAudioURL(relativePath: relAudio)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let fmt = track.format.isEmpty ? fileURL.pathExtension.uppercased() : track.format
                playbackBadge = "Офлайн • \(fmt)"
                attachAndPlay(asset: AVURLAsset(url: fileURL), track: track, autoPlay: autoPlay)
                return
            }
        }

        if track.hlsBookmarkData != nil || track.hlsRelativePath != nil,
           let resolved = StorageManager.shared.resolveHLSAsset(
               bookmarkData: track.hlsBookmarkData,
               fallbackRelativePath: track.hlsRelativePath
           ) {
            if resolved.refreshedBookmark != nil || (track.hlsRelativePath == nil && resolved.relativePath != nil) {
                let tid = track.id
                let bm = resolved.refreshedBookmark
                let rel = resolved.relativePath
                Task.detached(priority: .utility) {
                    DatabaseManager.shared.updateDownloadState(
                        trackID: tid,
                        state: .downloaded,
                        hlsBookmarkData: bm,
                        hlsRelativePath: rel
                    )
                }
            }
            playbackBadge = track.format.isEmpty ? "Офлайн • HLS" : "Офлайн • \(track.format)"
            attachAndPlay(asset: AVURLAsset(url: resolved.url), track: track, autoPlay: autoPlay)
            return
        }

        if let cached = prefetchedNext, cached.trackID == track.id {
            prefetchedNext = nil
            playbackBadge = cached.badge
            attachAndPlay(asset: cached.asset, track: track, autoPlay: autoPlay, preferredPeakBitRate: cached.peakBitRate)
            return
        }

        guard track.canStream else {
            lastError = "Локальный файл отсутствует на устройстве"
            isPlaying = false
            return
        }

        guard NetworkMonitor.shared.isConnected else {
            lastError = "Нет интернета и трек не скачан офлайн"
            isPlaying = false
            if autoPlay, let nextOffline = findNextOfflineIndex(after: currentIndex) {
                currentIndex = nextOffline
                loadAndPlayCurrent(autoPlay: true)
            }
            return
        }

        guard let provider = ProviderRegistry.shared.provider(for: track.sourceID) else {
            lastError = "Провайдер \(track.sourceID) не найден"
            return
        }

        if !autoPlay {
            playbackBadge = "Готово"
            player.replaceCurrentItem(with: nil)
            updateNowPlayingInfo()
            return
        }

        isLoadingStream = true
        playbackBadge = "Загрузка потока..."
        updateNowPlayingInfo()
        beginResolveBackgroundTask()

        loadTask = Task {
            do {
                let remoteURL = track.remoteURL.flatMap { URL(string: $0) }
                let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
                let playbackAsset = try await provider.resolvePlaybackAsset(trackID: track.remoteID, remoteURL: remoteURL, preferredQuality: streamTier)
                try Task.checkCancellation()

                await MainActor.run {
                    self.isLoadingStream = false
                    let kbpsSuffix = playbackAsset.bitrateKbps.map { " \($0)k" } ?? ""
                    let peak = streamTier.preferredPeakBitRate
                    switch playbackAsset.kind {
                    case .remoteDirect(let url, let headers, let fmt):
                        self.playbackBadge = "Поток • \(track.sourceBadge) \(fmt)\(kbpsSuffix)"
                        let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                    case .remoteHLS(let url, let headers, _):
                        self.playbackBadge = "Поток • \(track.sourceBadge) HLS\(kbpsSuffix)"
                        let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                    case .localFile(let url):
                        self.playbackBadge = "Офлайн"
                        self.attachAndPlay(asset: AVURLAsset(url: url), track: track, autoPlay: true)
                    case .localHLSBookmark(let data):
                        if let resolved = StorageManager.shared.resolveHLSBookmark(data) {
                            self.playbackBadge = "Офлайн • HLS"
                            self.attachAndPlay(asset: AVURLAsset(url: resolved.url), track: track, autoPlay: true)
                        } else {
                            self.endResolveBackgroundTask()
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    self.isLoadingStream = false
                    self.handlePlaybackFailure(message: error.localizedDescription)
                }
            }
        }
    }

    private func beginResolveBackgroundTask() {
        endResolveBackgroundTask()
        resolveBgTaskID = UIApplication.shared.beginBackgroundTask(withName: "ResolvePlaybackStream") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endResolveBackgroundTask()
            }
        }
    }

    private func endResolveBackgroundTask() {
        guard resolveBgTaskID != .invalid else { return }
        let idToEnd = resolveBgTaskID
        resolveBgTaskID = .invalid
        UIApplication.shared.endBackgroundTask(idToEnd)
    }

    private func handlePlaybackFailure(message: String) {
        endResolveBackgroundTask()
        lastError = message
        playbackBadge = "Ошибка"
        consecutiveErrors += 1

        guard queueItems.count > 1 && consecutiveErrors < 3 else {
            isPlaying = false
            return
        }

        autoSkipTask?.cancel()
        autoSkipTask = Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.nextTrack(userInitiated: false)
            }
        }
    }

    private func findNextOfflineIndex(after idx: Int) -> Int? {
        guard queueItems.count > 1 else { return nil }
        for offset in 1..<queueItems.count {
            let candidateIdx = (idx + offset) % queueItems.count
            let candidate = queueItems[candidateIdx].track
            if candidate.isAvailableOffline && StorageManager.shared.verifyAudioExistsOnDisk(for: candidate) {
                return candidateIdx
            }
        }
        return nil
    }

    private func observeTimeControlStatus() {
        timeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                switch status {
                case .waitingToPlayAtSpecifiedRate:
                    if self.isPlaying {
                        self.isLoadingStream = true
                    }
                case .playing:
                    self.isLoadingStream = false
                    self.lastError = nil
                    self.consecutiveErrors = 0
                    self.endResolveBackgroundTask()
                    self.updateNowPlayingInfo()
                case .paused:
                    self.isLoadingStream = false
                @unknown default:
                    break
                }
            }
        }
    }

    private func attachAndPlay(asset: AVURLAsset, track: Track, autoPlay: Bool, preferredPeakBitRate: Double = 0) {
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 12.0
        item.preferredPeakBitRate = preferredPeakBitRate

        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            let st = observedItem.status
            let errMsg = observedItem.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if st == .failed {
                    self.isLoadingStream = false
                    self.handlePlaybackFailure(message: errMsg ?? "Не удалось загрузить аудиопоток")
                } else if st == .readyToPlay {
                    self.lastError = nil
                    if let restoreSec = self.pendingRestoreTime, restoreSec > 0.5 {
                        self.pendingRestoreTime = nil
                        self.seek(to: restoreSec)
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.consecutiveErrors = 0
                self?.nextTrack(userInitiated: false)
            }
        }

        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notif in
            let err = notif.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor [weak self] in
                self?.handlePlaybackFailure(message: err?.localizedDescription ?? "Ошибка воспроизведения")
            }
        }

        player.replaceCurrentItem(with: item)
        if autoPlay {
            play()
        } else {
            player.pause()
            isPlaying = false
            updateNowPlayingInfo()
        }
    }

    private func clearItemObservers() {
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        if let obs = failObserver {
            NotificationCenter.default.removeObserver(obs)
            failObserver = nil
        }
    }

    // MARK: - Listening Telemetry

    private func startTelemetry(for trackID: String) {
        activeTelemetryTrackID = trackID
        trackStartedAt = Date().timeIntervalSince1970
        accumulatedListenTime = 0
        lastTickTime = Date()
    }

    private func flushListeningEvent(wasSkipped: Bool) {
        guard let tid = activeTelemetryTrackID, accumulatedListenTime >= 2.0 else { return }
        let total = duration > 0 ? duration : max(accumulatedListenTime, 1)
        let ratio = min(max(accumulatedListenTime / total, 0), 1.0)
        DatabaseManager.shared.recordListeningEvent(
            trackID: tid,
            startedAt: trackStartedAt,
            listenedDuration: accumulatedListenTime,
            completionRatio: ratio,
            wasSkipped: wasSkipped && ratio < 0.75
        )
        activeTelemetryTrackID = nil
        accumulatedListenTime = 0
        onHistoryUpdated?()
    }

    // MARK: - Remote Command Center & Lock Screen Info

    private func configureRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()

        cc.playCommand.isEnabled = true
        cc.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.play() }
            return .success
        }

        cc.pauseCommand.isEnabled = true
        cc.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.pause() }
            return .success
        }

        cc.togglePlayPauseCommand.isEnabled = true
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.togglePlayPause() }
            return .success
        }

        cc.nextTrackCommand.isEnabled = true
        cc.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.nextTrack(userInitiated: true) }
            return .success
        }

        cc.previousTrackCommand.isEnabled = true
        cc.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.previousTrack() }
            return .success
        }

        cc.changePlaybackPositionCommand.isEnabled = true
        cc.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in
                self?.seek(to: posEvent.positionTime)
            }
            return .success
        }
    }

    func updateNowPlayingInfo() {
        guard let track = currentTrack else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if !track.album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = track.album
        }
        if let uiImage = currentArtworkImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: uiImage.size) { _ in uiImage }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - Full Queue & Position Persistence

    private func persistQueueState() {
        let state = PersistedQueueState(
            queueIDs: queueItems.map(\.track.id),
            originalQueueIDs: originalQueue.map(\.track.id),
            currentIndex: currentIndex,
            currentTime: currentTime,
            isShuffle: isShuffle,
            repeatMode: repeatMode
        )
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: StorageManager.shared.queueStateURL, options: .atomic)
    }

    private func restoreSavedQueue() {
        guard let data = try? Data(contentsOf: StorageManager.shared.queueStateURL),
              let state = try? JSONDecoder().decode(PersistedQueueState.self, from: data),
              !state.queueIDs.isEmpty else { return }

        let allTracks = DatabaseManager.shared.fetchAllTracks()
        let trackMap = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.id, $0) })

        let restoredItems = state.queueIDs.compactMap { trackMap[$0] }.map { QueueItem(track: $0) }
        guard !restoredItems.isEmpty else { return }

        let restoredOriginal = state.originalQueueIDs.compactMap { trackMap[$0] }.map { QueueItem(track: $0) }
        self.queueItems = restoredItems
        self.originalQueue = restoredOriginal.isEmpty ? restoredItems : restoredOriginal
        self.currentIndex = min(max(0, state.currentIndex), restoredItems.count - 1)
        self.isShuffle = state.isShuffle
        self.repeatMode = state.repeatMode
        self.pendingRestoreTime = state.currentTime

        if let cur = currentTrack {
            self.duration = cur.duration
            self.currentTime = min(state.currentTime, max(cur.duration, 0))
            self.playbackBadge = cur.isAvailableOffline ? "Офлайн" : "Готово"
            refreshCurrentArtwork(for: cur)
        }
    }
}
