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
    @Published var crossfadeEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(crossfadeEnabled, forKey: "lp_crossfade_enabled")
        }
    }
    @Published var crossfadeSeconds: Double = 3.0 {
        didSet {
            let clamped = min(max(crossfadeSeconds.rounded(), 1.0), 10.0)
            if clamped != crossfadeSeconds {
                crossfadeSeconds = clamped
            }
            UserDefaults.standard.set(clamped, forKey: "lp_crossfade_seconds")
        }
    }
    @Published var audioQualitySettings: AudioQualitySettings = ProviderRegistry.shared.audioQualitySettings {
        didSet {
            ProviderRegistry.shared.updateAudioQualitySettings(audioQualitySettings)
            invalidateAllPrefetch()
            let peak = audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi).preferredPeakBitRate
            activePlayer.currentItem?.preferredPeakBitRate = peak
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

    // Dual AVPlayer architecture for seamless crossfade
    private let primaryPlayer = AVPlayer()
    private let secondaryPlayer = AVPlayer()
    private var usingPrimaryPlayer = true
    private var activePlayer: AVPlayer { usingPrimaryPlayer ? primaryPlayer : secondaryPlayer }
    private var inactivePlayer: AVPlayer { usingPrimaryPlayer ? secondaryPlayer : primaryPlayer }

    private let effectsEngine = AudioEffectsEngine.shared
    private var isUsingEffectsEngine = false

    private var originalQueue: [QueueItem] = []
    private var queueGeneration = UUID()
    private var timeObserverPrimary: Any?
    private var timeObserverSecondary: Any?
    private var engineTimeTask: Task<Void, Never>?

    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var itemStatusObserver: NSKeyValueObservation?
    private var timeControlObserverPrimary: NSKeyValueObservation?
    private var timeControlObserverSecondary: NSKeyValueObservation?

    private var loadTask: Task<Void, Never>?
    private var autoSkipTask: Task<Void, Never>?
    private var waveEnrichTask: Task<Void, Never>?
    private var avFadeTask: Task<Void, Never>?
    private var crossfadeTask: Task<Void, Never>?
    private var isCrossfading = false
    private var crossfadedFromTrackID: String?
    private var fadeGeneration = UUID()

    // 4-Track Prefetch Window
    private struct PrefetchedEntry {
        let trackID: String
        let item: AVPlayerItem
        let badge: String
        let createdAt: Date
    }
    private var prefetchedCache: [String: PrefetchedEntry] = [:]
    private var prefetchTasks: [String: Task<Void, Never>] = [:]
    private let maxPrefetchWindow = 4
    private let maxConcurrentPrefetch = 2
    private let prefetchTTL: TimeInterval = 20 * 60

    private var consecutiveErrors: Int = 0
    private var pendingRestoreTime: Double?
    private var lastPersistedTime: Double = 0
    private var resolveBgTaskID: UIBackgroundTaskIdentifier = .invalid
    private var isRefillingWave: Bool = false
    private var wasPlayingBeforeInterruption: Bool = false
    private var scFallbackStreamAttemptedKeys: Set<String> = []
    private var currentLoadIsOfflineHLS: Bool = false
    private var brokenHLSRecoveredKeys: Set<String> = []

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
        if UserDefaults.standard.object(forKey: "lp_crossfade_enabled") != nil {
            self.crossfadeEnabled = UserDefaults.standard.bool(forKey: "lp_crossfade_enabled")
        }
        if UserDefaults.standard.object(forKey: "lp_crossfade_seconds") != nil {
            let stored = UserDefaults.standard.double(forKey: "lp_crossfade_seconds")
            self.crossfadeSeconds = min(max(stored, 1.0), 10.0)
        }

        primaryPlayer.automaticallyWaitsToMinimizeStalling = true
        secondaryPlayer.automaticallyWaitsToMinimizeStalling = true

        effectsEngine.onTrackFinished = { [weak self] in
            guard let self = self, self.isUsingEffectsEngine, !self.isCrossfading else { return }
            self.consecutiveErrors = 0
            self.nextTrack(userInitiated: false)
        }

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
        DownloadManager.shared.stopBackgroundAudioKeepAlive(deactivateSession: false)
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
        let interval = CMTime(seconds: 0.12, preferredTimescale: 600)
        timeObserverPrimary = primaryPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self = self, self.usingPrimaryPlayer, !self.isUsingEffectsEngine else { return }
                self.handleTimeTick(seconds: time.seconds, player: self.primaryPlayer)
            }
        }
        timeObserverSecondary = secondaryPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self = self, !self.usingPrimaryPlayer, !self.isUsingEffectsEngine else { return }
                self.handleTimeTick(seconds: time.seconds, player: self.secondaryPlayer)
            }
        }
        engineTimeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                await MainActor.run { [weak self] in
                    guard let self = self, self.isUsingEffectsEngine else { return }
                    let sec = self.effectsEngine.currentTime()
                    let dur = self.effectsEngine.duration
                    if dur.isFinite && dur > 0 { self.duration = dur }
                    self.handleTimeTick(seconds: sec, player: nil)
                }
            }
        }
    }

    private func handleTimeTick(seconds sec: Double, player: AVPlayer?) {
        if sec.isFinite && sec >= 0 {
            currentTime = sec
        }
        if let p = player, let itemDur = p.currentItem?.duration.seconds, itemDur.isFinite && itemDur > 0 {
            duration = itemDur
        }
        if isPlaying {
            let now = Date()
            if let last = lastTickTime {
                let dt = now.timeIntervalSince(last)
                if dt > 0 && dt < 2.0 {
                    accumulatedListenTime += dt
                }
            }
            lastTickTime = now

            if abs(currentTime - lastPersistedTime) >= 5.0 {
                lastPersistedTime = currentTime
                persistQueueState()
            }

            checkCrossfadeTrigger()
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
        cancelCrossfade()
        invalidateAllPrefetch()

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
        cancelCrossfade()
        currentIndex = index
        persistQueueState()
        loadAndPlayCurrent(autoPlay: true)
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
        schedulePrefetchWindow()
    }

    func removeFromQueue(at offsets: IndexSet) {
        let wasPlayingCurrent = offsets.contains(currentIndex)
        let currentItemID = queueItems.indices.contains(currentIndex) ? queueItems[currentIndex].id : nil
        let removedTrackIDs = offsets.compactMap { queueItems.indices.contains($0) ? queueItems[$0].track.id : nil }

        queueItems.remove(atOffsets: offsets)
        originalQueue.removeAll { item in !queueItems.contains(where: { $0.id == item.id }) }
        for tid in removedTrackIDs {
            prefetchedCache.removeValue(forKey: tid)
            prefetchTasks.removeValue(forKey: tid)?.cancel()
        }

        if queueItems.isEmpty {
            stop()
            return
        }

        if wasPlayingCurrent {
            currentIndex = min(currentIndex, queueItems.count - 1)
            pendingRestoreTime = nil
            loadAndPlayCurrent(autoPlay: isPlaying)
        } else if let cid = currentItemID, let newIdx = queueItems.firstIndex(where: { $0.id == cid }) {
            currentIndex = newIdx
        }
        persistQueueState()
        schedulePrefetchWindow()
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
        prefetchedCache.removeValue(forKey: trackID)
        prefetchTasks.removeValue(forKey: trackID)?.cancel()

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
        schedulePrefetchWindow()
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
        schedulePrefetchWindow()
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
        if isUsingEffectsEngine {
            activateAudioSession()
            effectsEngine.play(fadeDuration: 0.25)
            isPlaying = true
            lastTickTime = Date()
            updateNowPlayingInfo()
            return
        }

        if activePlayer.currentItem == nil, currentTrack != nil {
            loadAndPlayCurrent(autoPlay: true)
            return
        }
        activateAudioSession()
        fadeAVPlayerVolume(activePlayer, from: 0.0, to: 1.0, duration: 0.25, pauseAfterFade: false)
        let targetRate = currentEffectiveAVPlayerRate()
        activePlayer.play()
        if targetRate != 1.0 {
            activePlayer.rate = targetRate
        }
        isPlaying = true
        lastTickTime = Date()
        updateNowPlayingInfo()
    }

    func pause() {
        autoSkipTask?.cancel()
        cancelCrossfade()
        endResolveBackgroundTask()
        isPlaying = false
        lastTickTime = nil

        if isUsingEffectsEngine {
            effectsEngine.pause(fadeDuration: 0.25)
        } else {
            fadeAVPlayerVolume(activePlayer, from: activePlayer.volume, to: 0.0, duration: 0.25, pauseAfterFade: true)
        }
        updateNowPlayingInfo()
        persistQueueState()
    }

    func stop() {
        flushListeningEvent(wasSkipped: false)
        queueGeneration = UUID()
        loadTask?.cancel()
        autoSkipTask?.cancel()
        waveEnrichTask?.cancel()
        cancelCrossfade()
        avFadeTask?.cancel()
        invalidateAllPrefetch()
        endResolveBackgroundTask()
        effectsEngine.stop()
        isUsingEffectsEngine = false
        primaryPlayer.pause()
        primaryPlayer.replaceCurrentItem(with: nil)
        secondaryPlayer.pause()
        secondaryPlayer.replaceCurrentItem(with: nil)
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
        if isUsingEffectsEngine {
            effectsEngine.seek(to: target)
            currentTime = target
            updateNowPlayingInfo()
            persistQueueState()
            return
        }
        if activePlayer.currentItem == nil {
            currentTime = target
            pendingRestoreTime = target
            updateNowPlayingInfo()
            persistQueueState()
            return
        }
        let cm = CMTime(seconds: target, preferredTimescale: 600)
        activePlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.currentTime = target
                self?.updateNowPlayingInfo()
                self?.persistQueueState()
            }
        }
    }

    func syncEffectsStateIfNeeded() {
        guard let track = currentTrack else { return }
        let wantsEngine = shouldUseEffectsEngine(for: track)
        if wantsEngine != isUsingEffectsEngine {
            let resumeTime = currentTime
            let wasPlaying = isPlaying
            pendingRestoreTime = resumeTime
            loadAndPlayCurrent(autoPlay: wasPlaying)
        } else if !isUsingEffectsEngine {
            let rate = currentEffectiveAVPlayerRate()
            activePlayer.currentItem?.audioTimePitchAlgorithm = abs(rate - 1.0) > 0.01 ? .varispeed : .timeDomain
            if isPlaying {
                activePlayer.rate = rate
            }
        }
        updateNowPlayingInfo()
    }

    private func shouldUseEffectsEngine(for track: Track) -> Bool {
        guard effectsEngine.config.isEffectActive,
              let rel = track.relativeAudioPath else {
            return false
        }
        let fileURL = StorageManager.shared.resolveAudioURL(relativePath: rel)
        return FileManager.default.fileExists(atPath: fileURL.path) && effectsEngine.canOpenFile(fileURL)
    }

    private func currentEffectiveAVPlayerRate() -> Float {
        guard effectsEngine.config.isEffectActive else { return 1.0 }
        return min(max(effectsEngine.config.speedRate, 0.6), 1.5)
    }

    private func fadeAVPlayerVolume(_ player: AVPlayer, from start: Float, to end: Float, duration: Double, pauseAfterFade: Bool) {
        avFadeTask?.cancel()
        let token = UUID()
        fadeGeneration = token
        player.volume = start
        let steps = max(Int(duration * 24), 4)
        let stepNs = UInt64((duration / Double(steps)) * 1_000_000_000)

        avFadeTask = Task { @MainActor [weak self] in
            for s in 1...steps {
                try? await Task.sleep(nanoseconds: stepNs)
                guard let self = self, !Task.isCancelled, self.fadeGeneration == token else { return }
                let t = Float(s) / Float(steps)
                player.volume = start + (end - start) * t
            }
            guard let self = self, !Task.isCancelled, self.fadeGeneration == token else { return }
            player.volume = end
            if pauseAfterFade {
                player.pause()
                player.volume = 1.0
            }
        }
    }

    // MARK: - Crossfade Logic

    private func cancelCrossfade() {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        isCrossfading = false
        crossfadedFromTrackID = nil
        primaryPlayer.volume = 1.0
        secondaryPlayer.volume = 1.0
        effectsEngine.setMasterVolume(1.0)
    }

    private func checkCrossfadeTrigger() {
        guard crossfadeEnabled,
              repeatMode != .one,
              !isCrossfading,
              duration > crossfadeSeconds + 3.0 else { return }
        let remaining = duration - currentTime
        guard remaining > 0.2 && remaining <= crossfadeSeconds else { return }
        guard let cur = currentTrack, crossfadedFromTrackID != cur.id else { return }
        guard let nextIdx = resolveNextTrackIndex() else { return }

        crossfadedFromTrackID = cur.id
        beginCrossfade(toIndex: nextIdx, duration: min(crossfadeSeconds, max(remaining, 1.0)))
    }

    private func resolveNextTrackIndex() -> Int? {
        if currentIndex + 1 < queueItems.count {
            return currentIndex + 1
        }
        if repeatMode == .all && !queueItems.isEmpty {
            return 0
        }
        return nil
    }

    private func beginCrossfade(toIndex nextIdx: Int, duration fadeDuration: Double) {
        guard queueItems.indices.contains(nextIdx) else { return }
        let nextTrack = queueItems[nextIdx].track
        let nextRelURL: URL? = nextTrack.relativeAudioPath.map { StorageManager.shared.resolveAudioURL(relativePath: $0) }
        let nextWantsEngine = effectsEngine.config.isEffectActive && nextRelURL != nil &&
            FileManager.default.fileExists(atPath: nextRelURL!.path) && effectsEngine.canOpenFile(nextRelURL!)

        // Case 1: Both current and next use AudioEffectsEngine
        if isUsingEffectsEngine && nextWantsEngine, let fileURL = nextRelURL {
            isCrossfading = true
            flushListeningEvent(wasSkipped: false)
            currentIndex = nextIdx
            duration = nextTrack.duration
            currentTime = 0
            refreshCurrentArtwork(for: nextTrack)
            startTelemetry(for: nextTrack.id)
            let fmt = nextTrack.format.isEmpty ? fileURL.pathExtension.uppercased() : nextTrack.format
            playbackBadge = "Офлайн • \(fmt) • EQ"

            do {
                try effectsEngine.crossfadeTo(url: fileURL, duration: fadeDuration)
                persistQueueState()
                schedulePrefetchWindow()
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64((fadeDuration + 0.2) * 1_000_000_000))
                    self?.isCrossfading = false
                    self?.crossfadedFromTrackID = nil
                }
            } catch {
                isCrossfading = false
                loadAndPlayCurrent(autoPlay: true)
            }
            return
        }

        // Case 2: Resolve AVPlayerItem for next track (offline / prefetched / local HLS)
        var nextItem: AVPlayerItem?
        var nextBadge = ""

        if let fileURL = nextRelURL, FileManager.default.fileExists(atPath: fileURL.path), !nextWantsEngine {
            nextItem = AVPlayerItem(asset: AVURLAsset(url: fileURL))
            let fmt = nextTrack.format.isEmpty ? fileURL.pathExtension.uppercased() : nextTrack.format
            nextBadge = "Офлайн • \(fmt)"
        } else if let cached = validPrefetchedEntry(for: nextTrack.id) {
            nextItem = cached.item
            nextBadge = cached.badge
        } else if (nextTrack.hlsBookmarkData != nil || nextTrack.hlsRelativePath != nil),
                  let resolved = StorageManager.shared.resolveHLSAsset(bookmarkData: nextTrack.hlsBookmarkData, fallbackRelativePath: nextTrack.hlsRelativePath) {
            nextItem = AVPlayerItem(asset: AVURLAsset(url: resolved.url))
            nextBadge = nextTrack.format.isEmpty ? "Офлайн • HLS" : "Офлайн • \(nextTrack.format)"
        }

        // If next track isn't ready yet (or requires network resolve), skip crossfade and let normal transition handle it
        if nextWantsEngine, let fileURL = nextRelURL, !isUsingEffectsEngine {
            // Crossfade from AVPlayer -> AudioEffectsEngine
            isCrossfading = true
            let outgoingPlayer = activePlayer
            flushListeningEvent(wasSkipped: false)
            currentIndex = nextIdx
            duration = nextTrack.duration
            currentTime = 0
            refreshCurrentArtwork(for: nextTrack)
            startTelemetry(for: nextTrack.id)
            let fmt = nextTrack.format.isEmpty ? fileURL.pathExtension.uppercased() : nextTrack.format
            playbackBadge = "Офлайн • \(fmt) • EQ"

            do {
                try effectsEngine.loadAndPlay(url: fileURL, startTime: 0, autoPlay: true, fadeInDuration: fadeDuration)
                isUsingEffectsEngine = true
                runDualCrossfadeAVToEngine(outgoing: outgoingPlayer, duration: fadeDuration)
                persistQueueState()
                schedulePrefetchWindow()
            } catch {
                isCrossfading = false
                loadAndPlayCurrent(autoPlay: true)
            }
            return
        }

        guard let incomingItem = nextItem else { return }

        isCrossfading = true
        let wasFromEngine = isUsingEffectsEngine
        let outgoingPlayer = activePlayer
        let incomingPlayer = inactivePlayer

        flushListeningEvent(wasSkipped: false)
        currentIndex = nextIdx
        duration = nextTrack.duration
        currentTime = 0
        refreshCurrentArtwork(for: nextTrack)
        startTelemetry(for: nextTrack.id)
        playbackBadge = nextBadge

        incomingItem.preferredForwardBufferDuration = 15.0
        let rate = currentEffectiveAVPlayerRate()
        incomingItem.audioTimePitchAlgorithm = abs(rate - 1.0) > 0.01 ? .varispeed : .timeDomain

        usingPrimaryPlayer.toggle()
        isUsingEffectsEngine = false
        clearItemObservers()
        attachItemObservers(to: incomingItem)
        incomingPlayer.replaceCurrentItem(with: incomingItem)
        incomingPlayer.volume = 0.0
        incomingPlayer.play()
        if rate != 1.0 { incomingPlayer.rate = rate }

        let steps = max(Int(fadeDuration * 20), 6)
        let stepNs = UInt64((fadeDuration / Double(steps)) * 1_000_000_000)

        crossfadeTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: stepNs)
                if Task.isCancelled { return }
                let t = Float(step) / Float(steps)
                let smooth = t * t * (3 - 2 * t)
                if wasFromEngine {
                    self?.effectsEngine.setMasterVolume(1.0 - smooth)
                } else {
                    outgoingPlayer.volume = 1.0 - smooth
                }
                incomingPlayer.volume = smooth
            }
            guard let self = self, !Task.isCancelled else { return }
            if wasFromEngine {
                self.effectsEngine.stop()
                self.effectsEngine.setMasterVolume(1.0)
            } else {
                outgoingPlayer.pause()
                outgoingPlayer.replaceCurrentItem(with: nil)
                outgoingPlayer.volume = 1.0
            }
            incomingPlayer.volume = 1.0
            self.isCrossfading = false
            self.crossfadedFromTrackID = nil
            self.persistQueueState()
            self.schedulePrefetchWindow()
        }
    }

    private func runDualCrossfadeAVToEngine(outgoing: AVPlayer, duration fadeDuration: Double) {
        let steps = max(Int(fadeDuration * 20), 6)
        let stepNs = UInt64((fadeDuration / Double(steps)) * 1_000_000_000)
        crossfadeTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: stepNs)
                if Task.isCancelled { return }
                let t = Float(step) / Float(steps)
                let smooth = t * t * (3 - 2 * t)
                outgoing.volume = 1.0 - smooth
            }
            guard let self = self, !Task.isCancelled else { return }
            outgoing.pause()
            outgoing.replaceCurrentItem(with: nil)
            outgoing.volume = 1.0
            self.isCrossfading = false
            self.crossfadedFromTrackID = nil
        }
    }

    // MARK: - Next / Previous / Wave

    func nextTrack(userInitiated: Bool = true) {
        guard !queueItems.isEmpty else { return }
        autoSkipTask?.cancel()
        cancelCrossfade()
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
                self.schedulePrefetchWindow()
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
                        self.schedulePrefetchWindow()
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
        cancelCrossfade()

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
            let liveByID = Dictionary(uniqueKeysWithValues: queueItems.map { ($0.id, $0) })
            let restored = originalQueue.compactMap { liveByID[$0.id] }
            queueItems = restored.isEmpty ? queueItems : restored
            currentIndex = queueItems.firstIndex(where: { $0.id == currentItem.id }) ?? 0
        }
        persistQueueState()
        schedulePrefetchWindow()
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

    // MARK: - 4-Track Network Prefetch Window

    private func invalidateAllPrefetch() {
        for (_, task) in prefetchTasks {
            task.cancel()
        }
        prefetchTasks.removeAll()
        prefetchedCache.removeAll()
    }

    private func validPrefetchedEntry(for trackID: String) -> PrefetchedEntry? {
        guard let entry = prefetchedCache.removeValue(forKey: trackID) else { return nil }
        if Date().timeIntervalSince(entry.createdAt) >= prefetchTTL {
            return nil
        }
        return entry
    }

    private func schedulePrefetchWindow() {
        guard NetworkMonitor.shared.isConnected, !queueItems.isEmpty else { return }

        let upper = min(currentIndex + maxPrefetchWindow, queueItems.count - 1)
        let windowTracks: [Track]
        if currentIndex + 1 <= upper {
            windowTracks = (currentIndex + 1...upper).map { queueItems[$0].track }
        } else {
            windowTracks = []
        }
        let windowIDs = Set(windowTracks.map(\.id))

        // Cancel tasks outside the 4-track window
        for (tid, task) in prefetchTasks where !windowIDs.contains(tid) {
            task.cancel()
            prefetchTasks.removeValue(forKey: tid)
        }

        // Purge stale or out-of-window cached items
        let now = Date()
        for (tid, entry) in prefetchedCache {
            if !windowIDs.contains(tid) || now.timeIntervalSince(entry.createdAt) >= prefetchTTL {
                prefetchedCache.removeValue(forKey: tid)
            }
        }

        // Start up to maxConcurrentPrefetch (2) tasks in window order
        for track in windowTracks {
            if prefetchTasks.count >= maxConcurrentPrefetch { break }
            if track.isAvailableOffline || !track.canStream { continue }
            if prefetchedCache[track.id] != nil || prefetchTasks[track.id] != nil { continue }
            guard let provider = ProviderRegistry.shared.provider(for: track.sourceID) else { continue }

            let generation = queueGeneration
            let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
            let tid = track.id

            let task = Task { [weak self] in
                defer {
                    Task { @MainActor [weak self] in
                        self?.prefetchTasks.removeValue(forKey: tid)
                        self?.schedulePrefetchWindow()
                    }
                }
                do {
                    let remoteURL = track.remoteURL.flatMap { URL(string: $0) }
                    let resolved: PlaybackAsset
                    do {
                        resolved = try await provider.resolvePlaybackAsset(
                            trackID: track.remoteID,
                            remoteURL: remoteURL,
                            preferredQuality: streamTier
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let err {
                        if track.sourceID == "youtube",
                           let sc = await ProviderRegistry.shared.resolveSoundCloudFallbackAsset(for: track, preferredQuality: streamTier) {
                            resolved = sc
                        } else {
                            throw err
                        }
                    }
                    try Task.checkCancellation()

                    let avAsset: AVURLAsset
                    let badge: String
                    let kbpsSuffix = resolved.bitrateKbps.map { " \($0)k" } ?? ""

                    switch resolved.kind {
                    case .remoteDirect(let url, let headers, let fmt):
                        avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        badge = "Поток • \(track.sourceBadge) \(fmt)\(kbpsSuffix)"
                    case .remoteHLS(let url, let headers, _):
                        avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        badge = "Поток • \(track.sourceBadge) HLS\(kbpsSuffix)"
                    default:
                        return
                    }

                    // Warm up playable metadata and initial buffer
                    _ = try? await avAsset.load(.isPlayable)
                    try Task.checkCancellation()

                    await MainActor.run { [weak self] in
                        guard let self = self, self.queueGeneration == generation else { return }
                        let item = AVPlayerItem(asset: avAsset)
                        item.preferredForwardBufferDuration = 15.0
                        item.preferredPeakBitRate = streamTier.preferredPeakBitRate
                        self.prefetchedCache[tid] = PrefetchedEntry(
                            trackID: tid,
                            item: item,
                            badge: badge,
                            createdAt: Date()
                        )
                    }
                } catch {
                    // Ignore prefetch errors silently
                }
            }
            prefetchTasks[tid] = task
        }
    }

    // MARK: - Loading Current Track

    private func loadAndPlayCurrent(autoPlay: Bool = true) {
        loadTask?.cancel()
        avFadeTask?.cancel()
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

        // Start 4-track prefetch window immediately upon loading current track
        schedulePrefetchWindow()

        // 1. Local file (with AudioEffectsEngine if EQ/effects enabled, otherwise AVPlayer)
        if let relAudio = track.relativeAudioPath {
            let fileURL = StorageManager.shared.resolveAudioURL(relativePath: relAudio)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                currentLoadIsOfflineHLS = false
                let fmt = track.format.isEmpty ? fileURL.pathExtension.uppercased() : track.format
                if shouldUseEffectsEngine(for: track) {
                    activePlayer.pause()
                    activePlayer.replaceCurrentItem(with: nil)
                    isUsingEffectsEngine = true
                    playbackBadge = "Офлайн • \(fmt) • EQ"
                    do {
                        if autoPlay { activateAudioSession() }
                        let startAt = pendingRestoreTime ?? 0
                        pendingRestoreTime = nil
                        try effectsEngine.loadAndPlay(url: fileURL, startTime: startAt, autoPlay: autoPlay, fadeInDuration: autoPlay ? 0.2 : 0)
                        duration = effectsEngine.duration > 0 ? effectsEngine.duration : track.duration
                        isPlaying = autoPlay
                        isLoadingStream = false
                        updateNowPlayingInfo()
                        return
                    } catch {
                        isUsingEffectsEngine = false
                    }
                }

                effectsEngine.stop()
                isUsingEffectsEngine = false
                playbackBadge = "Офлайн • \(fmt)"
                attachAndPlay(asset: AVURLAsset(url: fileURL), track: track, autoPlay: autoPlay)
                return
            }
        }

        effectsEngine.stop()
        isUsingEffectsEngine = false

        // 2. Offline HLS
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
            currentLoadIsOfflineHLS = true
            attachAndPlay(asset: AVURLAsset(url: resolved.url), track: track, autoPlay: autoPlay)
            return
        }

        currentLoadIsOfflineHLS = false

        // 3. Instant pickup from 4-track pre-warmed cache
        if let cached = validPrefetchedEntry(for: track.id) {
            playbackBadge = cached.badge
            attachAndPlay(item: cached.item, track: track, autoPlay: autoPlay)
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
            activePlayer.replaceCurrentItem(with: nil)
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
                var usedSCFallback = false
                let playbackAsset: PlaybackAsset
                do {
                    playbackAsset = try await provider.resolvePlaybackAsset(trackID: track.remoteID, remoteURL: remoteURL, preferredQuality: streamTier)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let err {
                    if track.sourceID == "youtube",
                       let sc = await ProviderRegistry.shared.resolveSoundCloudFallbackAsset(for: track, preferredQuality: streamTier) {
                        playbackAsset = sc
                        usedSCFallback = true
                    } else {
                        throw err
                    }
                }
                try Task.checkCancellation()

                await MainActor.run {
                    self.isLoadingStream = false
                    let kbpsSuffix = playbackAsset.bitrateKbps.map { " \($0)k" } ?? ""
                    let badgeSource = usedSCFallback ? "SoundCloud" : track.sourceBadge
                    let peak = streamTier.preferredPeakBitRate
                    switch playbackAsset.kind {
                    case .remoteDirect(let url, let headers, let fmt):
                        self.playbackBadge = "Поток • \(badgeSource) \(fmt)\(kbpsSuffix)"
                        let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                    case .remoteHLS(let url, let headers, _):
                        self.playbackBadge = "Поток • \(badgeSource) HLS\(kbpsSuffix)"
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
        isPlaying = false
        consecutiveErrors += 1

        if consecutiveErrors < 4 && queueItems.count > 1 {
            let generation = queueGeneration
            autoSkipTask?.cancel()
            autoSkipTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self = self, self.queueGeneration == generation else { return }
                    self.nextTrack(userInitiated: false)
                }
            }
        }
    }

    private func findNextOfflineIndex(after idx: Int) -> Int? {
        guard !queueItems.isEmpty else { return nil }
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
        timeControlObserverPrimary = primaryPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor [weak self] in
                guard let self = self, self.usingPrimaryPlayer, !self.isUsingEffectsEngine else { return }
                self.handleTimeControlChange(status)
            }
        }
        timeControlObserverSecondary = secondaryPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor [weak self] in
                guard let self = self, !self.usingPrimaryPlayer, !self.isUsingEffectsEngine else { return }
                self.handleTimeControlChange(status)
            }
        }
    }

    private func handleTimeControlChange(_ status: AVPlayer.TimeControlStatus) {
        switch status {
        case .waitingToPlayAtSpecifiedRate:
            if isPlaying {
                isLoadingStream = true
            }
        case .playing:
            isLoadingStream = false
            lastError = nil
            consecutiveErrors = 0
            endResolveBackgroundTask()
            updateNowPlayingInfo()
        case .paused:
            isLoadingStream = false
        @unknown default:
            break
        }
    }

    private func attachAndPlay(asset: AVURLAsset, track: Track, autoPlay: Bool, preferredPeakBitRate: Double = 0) {
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 15.0
        item.preferredPeakBitRate = preferredPeakBitRate
        attachAndPlay(item: item, track: track, autoPlay: autoPlay)
    }

    private func attachAndPlay(item: AVPlayerItem, track: Track, autoPlay: Bool) {
        let rate = currentEffectiveAVPlayerRate()
        item.audioTimePitchAlgorithm = abs(rate - 1.0) > 0.01 ? .varispeed : .timeDomain
        attachItemObservers(to: item)

        inactivePlayer.pause()
        inactivePlayer.replaceCurrentItem(with: nil)
        activePlayer.volume = 1.0
        activePlayer.replaceCurrentItem(with: item)

        if autoPlay {
            play()
        } else {
            activePlayer.pause()
            isPlaying = false
            updateNowPlayingInfo()
        }
    }

    private func attachItemObservers(to item: AVPlayerItem) {
        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            let st = observedItem.status
            let errMsg = observedItem.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self = self, !self.isUsingEffectsEngine else { return }
                if st == .failed {
                    self.isLoadingStream = false
                    if self.recoverFromBrokenOfflineHLSIfNeeded() {
                        return
                    }
                    if !self.trySoundCloudFallbackAfterItemFailure() {
                        self.handlePlaybackFailure(message: errMsg ?? "Не удалось загрузить аудиопоток")
                    }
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
                guard let self = self, !self.isUsingEffectsEngine, !self.isCrossfading else { return }
                self.consecutiveErrors = 0
                self.nextTrack(userInitiated: false)
            }
        }

        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notif in
            let err = notif.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor [weak self] in
                guard let self = self, !self.isUsingEffectsEngine else { return }
                if self.recoverFromBrokenOfflineHLSIfNeeded() {
                    return
                }
                if !self.trySoundCloudFallbackAfterItemFailure() {
                    self.handlePlaybackFailure(message: err?.localizedDescription ?? "Ошибка воспроизведения")
                }
            }
        }
    }

    private func recoverFromBrokenOfflineHLSIfNeeded() -> Bool {
        guard currentLoadIsOfflineHLS, let track = currentTrack else { return false }
        currentLoadIsOfflineHLS = false

        let key = "\(queueGeneration.uuidString)::\(track.id)"
        guard !brokenHLSRecoveredKeys.contains(key) else { return false }
        brokenHLSRecoveredKeys.insert(key)

        // Remove broken .movpkg bookmark and reset download state
        StorageManager.shared.deleteAudio(for: track)
        DatabaseManager.shared.updateDownloadState(trackID: track.id, state: .notDownloaded, clearMediaPaths: true)
        var cleanedTrack = track
        cleanedTrack.relativeAudioPath = nil
        cleanedTrack.hlsBookmarkData = nil
        cleanedTrack.hlsRelativePath = nil
        cleanedTrack.downloadState = .notDownloaded
        queueItems[currentIndex].track = cleanedTrack
        onLibraryDiscoveredTracks?()

        if NetworkMonitor.shared.isConnected && cleanedTrack.canStream {
            DownloadManager.shared.enqueue([cleanedTrack])
            loadAndPlayCurrent(autoPlay: true)
            return true
        } else {
            handlePlaybackFailure(message: "Повреждённый HLS-кэш — перекачается при сети")
            return true
        }
    }

    private func trySoundCloudFallbackAfterItemFailure() -> Bool {
        guard let track = currentTrack,
              track.sourceID == "youtube",
              NetworkMonitor.shared.isConnected else {
            return false
        }
        let attemptKey = "\(queueGeneration.uuidString)::\(track.id)"
        guard !scFallbackStreamAttemptedKeys.contains(attemptKey) else { return false }
        scFallbackStreamAttemptedKeys.insert(attemptKey)

        let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
        let gen = queueGeneration
        isLoadingStream = true
        playbackBadge = "Переключение на SoundCloud..."

        loadTask?.cancel()
        loadTask = Task { [weak self] in
            let sc = await ProviderRegistry.shared.resolveSoundCloudFallbackAsset(for: track, preferredQuality: streamTier)
            await MainActor.run {
                guard let self = self, self.queueGeneration == gen, self.currentTrack?.id == track.id else { return }
                self.isLoadingStream = false
                guard let sc else {
                    self.handlePlaybackFailure(message: "YouTube 403 • не найдено на SoundCloud")
                    return
                }
                let kbpsSuffix = sc.bitrateKbps.map { " \($0)k" } ?? ""
                let peak = streamTier.preferredPeakBitRate
                switch sc.kind {
                case .remoteDirect(let url, let headers, let fmt):
                    self.playbackBadge = "Поток • SoundCloud \(fmt)\(kbpsSuffix)"
                    let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                    self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                case .remoteHLS(let url, let headers, _):
                    self.playbackBadge = "Поток • SoundCloud HLS\(kbpsSuffix)"
                    let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                    self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                default:
                    self.handlePlaybackFailure(message: "Ошибка потока")
                }
            }
        }
        return true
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
        let rate: Double = isPlaying ? Double(isUsingEffectsEngine ? effectsEngine.config.speedRate : currentEffectiveAVPlayerRate()) : 0.0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: rate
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
