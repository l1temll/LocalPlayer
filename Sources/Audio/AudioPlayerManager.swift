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
    @Published private(set) var shuffleMode: ShuffleMode = .off
    @Published private(set) var repeatMode: RepeatMode = .off

    var isShuffle: Bool {
        shuffleMode != .off
    }

    var currentQueueItem: QueueItem? {
        guard queueItems.indices.contains(currentIndex) else { return nil }
        return queueItems[currentIndex]
    }

    @Published var waveMoreDiscovery: Bool = false

    let progressStore = PlaybackProgressStore()

    private var currentTime: Double { progressStore.currentTime }
    private var duration: Double { progressStore.duration }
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
    @Published var soundCheckEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(soundCheckEnabled, forKey: "lp_sound_check_enabled")
            applySoundCheckToCurrentTrack()
        }
    }
    @Published private(set) var playbackBadge: String = ""
    @Published private(set) var lastError: String?
    @Published private(set) var activeWaveMode: WaveMode?
    @Published private(set) var discoveredTrackIDs: Set<String> = []
    @Published private(set) var currentArtworkImage: UIImage?
    @Published private(set) var artworkColors: [Color] = [Color(hex: "#FA243C").opacity(0.45), Color(white: 0.08)]
    @Published private(set) var currentPlaylistID: String?

    var queue: [Track] {
        queueItems.map(\.track)
    }

    var currentTrack: Track? {
        guard queueItems.indices.contains(currentIndex) else { return nil }
        return queueItems[currentIndex].track
    }

    var onHistoryUpdated: (() -> Void)?
    var onLibraryDiscoveredTracks: (() -> Void)?
    var onShowToast: ((String) -> Void)?

    // Dual AVPlayer architecture for seamless crossfade
    private let primaryPlayer = AVPlayer()
    private let secondaryPlayer = AVPlayer()
    private var usingPrimaryPlayer = true
    private var activePlayer: AVPlayer { usingPrimaryPlayer ? primaryPlayer : secondaryPlayer }
    private var inactivePlayer: AVPlayer { usingPrimaryPlayer ? secondaryPlayer : primaryPlayer }

    private let effectsEngine = AudioEffectsEngine.shared
    private(set) var isUsingEffectsEngine = false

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
    private var activeLoadToken = UUID()
    private var autoSkipTask: Task<Void, Never>?
    private var waveEnrichTask: Task<Void, Never>?
    private var refillWaveTask: Task<Void, Never>?
    private var refillWaveToken = UUID()
    private var artworkTask: Task<Void, Never>?
    private var avFadeTask: Task<Void, Never>?
    private var crossfadeTask: Task<Void, Never>?
    private var isCrossfading = false
    private var crossfadedFromTrackID: String?
    private var fadeGeneration = UUID()

    // Lightweight 3-Track Asset Cache + 2-Track Spotify-like Preload + 1-Track Near-End Warming
    private struct CachedResolvedAsset: Sendable {
        let trackID: String
        let asset: PlaybackAsset
        let badge: String
        let createdAt: Date
        let resolvedHLSURL: URL?

        init(trackID: String, asset: PlaybackAsset, badge: String, createdAt: Date, resolvedHLSURL: URL? = nil) {
            self.trackID = trackID
            self.asset = asset
            self.badge = badge
            self.createdAt = createdAt
            self.resolvedHLSURL = resolvedHLSURL
        }
    }
    private struct WarmedNextEntry {
        let trackID: String
        let item: AVPlayerItem
        let badge: String
        let createdAt: Date
    }
    private var prefetchedAssets: [String: CachedResolvedAsset] = [:]
    private var preloadedItems: [String: AVPlayerItem] = [:]
    private var preloadedBadges: [String: String] = [:]
    private var unplayableTrackIDs: Set<String> = []
    private var prefetchAttemptedIDs: [String: Date] = [:]
    private let prefetchAttemptRetryTTL: TimeInterval = 90
    private var prefetchDelayTask: Task<Void, Never>?
    private var activePrefetchTask: Task<Void, Never>?
    private var smartShuffleTask: Task<Void, Never>?
    private var sessionAdaptTask: Task<Void, Never>?
    private var persistQueueTask: Task<Void, Never>?
    private var warmedNextItem: WarmedNextEntry?
    private var warmingTask: Task<Void, Never>?
    private var consecutiveSkips: Int = 0
    private let maxPrefetchLookahead = 8
    private let maxConfirmedPrefetch = 3
    private let maxPreloadedItems = 2
    private let prefetchTTL: TimeInterval = 20 * 60
    private let prefetchResolveTimeout: TimeInterval = 7.0

    private var consecutiveErrors: Int = 0
    private var pendingRestoreTime: Double?
    private var resolveBgTaskID: UIBackgroundTaskIdentifier = .invalid
    private var transitionBgTaskID: UIBackgroundTaskIdentifier = .invalid
    private var transitionBgTaskTrackID: String?
    private var isAudioSessionActive: Bool = false
    private var isRefillingWave: Bool = false
    private var wasPlayingBeforeInterruption: Bool = false
    private var scFallbackStreamAttemptedKeys: Set<String> = []
    private var currentLoadIsOffline: Bool = false
    private var brokenOfflineRecoveredKeys: Set<String> = []
    private var cachedNowPlayingArtwork: (trackID: String, artwork: MPMediaItemArtwork)?
    private let persistQueueSerial = DispatchQueue(label: "dev.localplayer.queuepersist", qos: .utility)

    // Ultra-lightweight 2s Watchdog
    private var watchdogTask: Task<Void, Never>?
    private var lastObservedTime: Double = -1
    private var stalledSince: Date?
    private var watchdogReconnectStartedAt: Date?
    private var watchdogReconnectAttemptedKey: String?
    private var networkInterfaceChangedAt: Date?
    private var lastKnownIsWiFi: Bool = NetworkMonitor.shared.isWiFi
    private var networkCancellable: AnyCancellable?
    private var networkQualityCancellable: AnyCancellable?
    private var streamReadyTimeoutTask: Task<Void, Never>?
    private var currentTrackSoundCheckLinear: Float = 1.0
    private var lastOfflineToastAt: Date = .distantPast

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
        if UserDefaults.standard.object(forKey: "lp_sound_check_enabled") != nil {
            self.soundCheckEnabled = UserDefaults.standard.bool(forKey: "lp_sound_check_enabled")
        }

        primaryPlayer.automaticallyWaitsToMinimizeStalling = true
        secondaryPlayer.automaticallyWaitsToMinimizeStalling = true

        effectsEngine.onTrackFinished = { [weak self] in
            guard let self = self, self.isUsingEffectsEngine, !self.isCrossfading else { return }
            self.consecutiveErrors = 0
            self.nextTrack(userInitiated: false)
        }

        // Pre-warm AudioBeatStore and its non-isolated bridge on MainActor before any audio tap runs.
        _ = AudioBeatStore.shared

        prepareAudioSessionCategory()
        configureRemoteCommands()
        observeAudioInterruptions()
        observePeriodicTime()
        observeTimeControlStatus()
        observeNetworkInterfaceChanges()
        observeNetworkQualityChanges()
        restoreSavedQueueAsync()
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
            if !isAudioSessionActive || session.category != .playback {
                try session.setCategory(.playback, mode: .default, options: [])
            }
            try session.setActive(true)
            isAudioSessionActive = true
        } catch {
            isAudioSessionActive = false
            print("AVAudioSession activate error: \(error)")
        }
    }

    private func deactivateAudioSession() {
        isAudioSessionActive = false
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

            MainActor.assumeIsolated {
                guard let self = self else { return }
                switch type {
                case .began:
                    self.isAudioSessionActive = false
                    let wasPlaying = self.isPlaying
                    if wasPlaying {
                        self.pause(fadeDuration: 0)
                    }
                    self.wasPlayingBeforeInterruption = wasPlaying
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
                MainActor.assumeIsolated {
                    self?.pause(fadeDuration: 0)
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                let wasPlaying = self.isPlaying
                let resumeTime = self.currentTime
                self.isAudioSessionActive = false
                self.effectsEngine.resetAfterMediaServicesReset()
                self.primaryPlayer.pause()
                self.primaryPlayer.replaceCurrentItem(with: nil)
                self.secondaryPlayer.pause()
                self.secondaryPlayer.replaceCurrentItem(with: nil)
                self.prepareAudioSessionCategory()
                if self.currentTrack != nil {
                    self.pendingRestoreTime = resumeTime > 0.5 ? resumeTime : nil
                    self.loadAndPlayCurrent(autoPlay: wasPlaying)
                } else if wasPlaying {
                    self.activateAudioSession()
                }
                self.updateNowPlayingInfo()
            }
        }
    }

    private func observePeriodicTime() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserverPrimary = primaryPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let sec = time.seconds
            Task { @MainActor [weak self] in
                guard let self = self, self.usingPrimaryPlayer, !self.isUsingEffectsEngine else { return }
                self.handleTimeTick(seconds: sec, player: self.primaryPlayer)
            }
        }
        timeObserverSecondary = secondaryPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let sec = time.seconds
            Task { @MainActor [weak self] in
                guard let self = self, !self.usingPrimaryPlayer, !self.isUsingEffectsEngine else { return }
                self.handleTimeTick(seconds: sec, player: self.secondaryPlayer)
            }
        }
    }

    private func startEngineTimeTaskIfNeeded() {
        guard isUsingEffectsEngine, isPlaying, engineTimeTask == nil else { return }
        engineTimeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    guard let self = self, self.isUsingEffectsEngine, self.isPlaying else { return }
                    let sec = self.effectsEngine.currentTime()
                    let dur = self.effectsEngine.duration
                    self.handleTimeTick(
                        seconds: sec,
                        player: nil,
                        explicitDuration: (dur.isFinite && dur > 0) ? dur : nil
                    )
                }
            }
        }
    }

    private func stopEngineTimeTask() {
        engineTimeTask?.cancel()
        engineTimeTask = nil
    }

    private func handleTimeTick(seconds sec: Double, player: AVPlayer?, explicitDuration: Double? = nil) {
        let itemDur = explicitDuration ?? player?.currentItem?.duration.seconds
        let safeSec: Double? = (pendingRestoreTime == nil && sec.isFinite && sec >= 0) ? sec : nil
        progressStore.update(
            currentTime: safeSec,
            duration: (itemDur != nil && itemDur!.isFinite && itemDur! > 0) ? itemDur : nil
        )
        if isPlaying {
            let now = Date()
            if let last = lastTickTime {
                let dt = now.timeIntervalSince(last)
                if dt > 0 && dt < 2.0 {
                    accumulatedListenTime += dt
                }
            }
            lastTickTime = now
            checkCrossfadeTrigger()
        }
    }

    // MARK: - Queue & Playback Control

    func playQueue(
        _ tracks: [Track],
        startIndex: Int = 0,
        waveMode: WaveMode? = nil,
        shuffled: Bool = false,
        moreDiscovery: Bool? = nil,
        playlistID: String? = nil
    ) {
        guard !tracks.isEmpty else { return }
        flushListeningEvent(wasSkipped: true)
        ThemeManager.shared.triggerHaptic(.light)
        queueGeneration = UUID()
        consecutiveErrors = 0
        consecutiveSkips = 0
        pendingRestoreTime = nil
        autoSkipTask?.cancel()
        waveEnrichTask?.cancel()
        refillWaveTask?.cancel()
        refillWaveTask = nil
        refillWaveToken = UUID()
        isRefillingWave = false
        smartShuffleTask?.cancel()
        sessionAdaptTask?.cancel()
        cancelCrossfade()
        unplayableTrackIDs.removeAll()
        scFallbackStreamAttemptedKeys.removeAll()
        brokenOfflineRecoveredKeys.removeAll()
        invalidateAllPrefetch()
        resetWatchdogState()

        self.currentPlaylistID = playlistID
        if let moreDiscovery {
            self.waveMoreDiscovery = moreDiscovery
        }
        self.activeWaveMode = waveMode
        let items = tracks.map { QueueItem(track: $0) }
        self.originalQueue = items

        if shuffled {
            self.shuffleMode = .standard
            self.queueItems = items.shuffled()
            self.currentIndex = 0
        } else if shuffleMode != .off && waveMode == nil {
            let safeIdx = min(max(0, startIndex), items.count - 1)
            let chosen = items[safeIdx]
            var rest = items
            rest.remove(at: safeIdx)
            rest.shuffle()
            self.queueItems = [chosen] + rest
            self.currentIndex = 0
            if shuffleMode == .smart && NetworkMonitor.shared.isConnected {
                injectSmartShuffleRecommendations(seeds: tracks, generation: queueGeneration)
            }
        } else {
            if waveMode != nil {
                self.shuffleMode = .off
            }
            self.queueItems = items
            self.currentIndex = min(max(0, startIndex), items.count - 1)
        }

        persistQueueState()
        loadAndPlayCurrent(autoPlay: true)

        if waveMode == .myWave && NetworkQualityMonitor.shared.mode == .online && mixOnlineRecommendations {
            enrichMyWaveOnline(generation: queueGeneration, seed: currentTrack, moreDiscovery: self.waveMoreDiscovery)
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
        resetWatchdogState()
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
        if insertIdx == currentIndex + 1 {
            warmedNextItem = nil
        }
        persistQueueState()
        schedulePrefetchAfterStart(delaySeconds: 0.3)
    }

    func removeFromQueue(at offsets: IndexSet) {
        let wasPlayingCurrent = offsets.contains(currentIndex)
        let currentItemID = queueItems.indices.contains(currentIndex) ? queueItems[currentIndex].id : nil
        let removedTrackIDs = offsets.compactMap { queueItems.indices.contains($0) ? queueItems[$0].track.id : nil }

        queueItems.remove(atOffsets: offsets)
        originalQueue.removeAll { item in !queueItems.contains(where: { $0.id == item.id }) }
        for tid in removedTrackIDs {
            prefetchedAssets.removeValue(forKey: tid)
            preloadedItems.removeValue(forKey: tid)
            preloadedBadges.removeValue(forKey: tid)
            if warmedNextItem?.trackID == tid { warmedNextItem = nil }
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
        schedulePrefetchAfterStart(delaySeconds: 0.3)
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
        prefetchedAssets.removeValue(forKey: trackID)
        preloadedItems.removeValue(forKey: trackID)
        preloadedBadges.removeValue(forKey: trackID)
        if warmedNextItem?.trackID == trackID { warmedNextItem = nil }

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
        schedulePrefetchAfterStart(delaySeconds: 0.3)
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
        warmedNextItem = nil
        persistQueueState()
        schedulePrefetchAfterStart(delaySeconds: 0.3)
    }

    func refreshTrackMetadata(trackID: String) {
        Task.detached(priority: .utility) { [weak self] in
            guard let updated = DatabaseManager.shared.fetchTrack(id: trackID) else { return }
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                for idx in self.queueItems.indices where self.queueItems[idx].track.id == trackID {
                    self.queueItems[idx].track = updated
                }
                for idx in self.originalQueue.indices where self.originalQueue[idx].track.id == trackID {
                    self.originalQueue[idx].track = updated
                }
                if self.currentTrack?.id == trackID {
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    func replaceTrackInLiveQueue(oldTrackID: String, with newTrack: Track) {
        var didReplaceAny = false
        for idx in queueItems.indices where queueItems[idx].track.id == oldTrackID {
            queueItems[idx].track = newTrack
            queueItems[idx].isSmartRecommendation = false
            didReplaceAny = true
        }
        for idx in originalQueue.indices where originalQueue[idx].track.id == oldTrackID {
            originalQueue[idx].track = newTrack
            originalQueue[idx].isSmartRecommendation = false
            didReplaceAny = true
        }
        guard didReplaceAny else { return }

        prefetchedAssets.removeValue(forKey: oldTrackID)
        preloadedItems.removeValue(forKey: oldTrackID)
        preloadedBadges.removeValue(forKey: oldTrackID)
        unplayableTrackIDs.remove(oldTrackID)
        if warmedNextItem?.trackID == oldTrackID {
            warmedNextItem = nil
        }

        let isReplacingCurrent = currentTrack?.id == newTrack.id
        persistQueueState()
        if isReplacingCurrent {
            pendingRestoreTime = nil
            consecutiveErrors = 0
            cancelCrossfade()
            loadAndPlayCurrent(autoPlay: true)
        } else {
            schedulePrefetchAfterStart(delaySeconds: 0.3)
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
        wasPlayingBeforeInterruption = false
        if isUsingEffectsEngine {
            activateAudioSession()
            effectsEngine.play(fadeDuration: 0.25)
            isPlaying = true
            lastTickTime = Date()
            startWatchdogIfNeeded()
            startEngineTimeTaskIfNeeded()
            updateNowPlayingInfo()
            return
        }

        if activePlayer.currentItem == nil, currentTrack != nil {
            loadAndPlayCurrent(autoPlay: true)
            return
        }
        activateAudioSession()
        let targetVol = currentTrackSoundCheckLinear
        fadeAVPlayerVolume(activePlayer, from: 0.0, to: targetVol, duration: 0.25, pauseAfterFade: false)
        let targetRate = currentEffectiveAVPlayerRate()
        activePlayer.play()
        if targetRate != 1.0 {
            activePlayer.rate = targetRate
        }
        isPlaying = true
        lastTickTime = Date()
        stopEngineTimeTask()
        startWatchdogIfNeeded()
        updateNowPlayingInfo()
    }

    func pause() {
        pause(fadeDuration: 0.25)
    }

    func pause(fadeDuration: Double) {
        loadTask?.cancel()
        loadTask = nil
        activeLoadToken = UUID()
        isLoadingStream = false
        wasPlayingBeforeInterruption = false
        autoSkipTask?.cancel()
        streamReadyTimeoutTask?.cancel()
        streamReadyTimeoutTask = nil
        cancelCrossfade()
        endResolveBackgroundTask()
        endTransitionBackgroundTask()
        isPlaying = false
        lastTickTime = nil
        stopWatchdog()
        stopEngineTimeTask()
        resetWatchdogState()

        let safeFade = (fadeDuration.isFinite && fadeDuration > 0) ? fadeDuration : 0
        if isUsingEffectsEngine {
            effectsEngine.pause(fadeDuration: safeFade)
        } else if safeFade > 0 {
            fadeAVPlayerVolume(activePlayer, from: activePlayer.volume, to: 0.0, duration: safeFade, pauseAfterFade: true)
        } else {
            avFadeTask?.cancel()
            avFadeTask = nil
            fadeGeneration = UUID()
            activePlayer.pause()
            activePlayer.volume = currentTrackSoundCheckLinear
        }
        updateNowPlayingInfo()
        persistQueueState()
    }

    func stop() {
        flushListeningEvent(wasSkipped: false)
        queueGeneration = UUID()
        activeLoadToken = UUID()
        loadTask?.cancel()
        loadTask = nil
        autoSkipTask?.cancel()
        streamReadyTimeoutTask?.cancel()
        streamReadyTimeoutTask = nil
        waveEnrichTask?.cancel()
        refillWaveTask?.cancel()
        refillWaveTask = nil
        refillWaveToken = UUID()
        isRefillingWave = false
        artworkTask?.cancel()
        artworkTask = nil
        smartShuffleTask?.cancel()
        sessionAdaptTask?.cancel()
        persistQueueTask?.cancel()
        persistQueueTask = nil
        cancelCrossfade()
        avFadeTask?.cancel()
        avFadeTask = nil
        stopWatchdog()
        stopEngineTimeTask()
        unplayableTrackIDs.removeAll()
        scFallbackStreamAttemptedKeys.removeAll()
        brokenOfflineRecoveredKeys.removeAll()
        invalidateAllPrefetch()
        endResolveBackgroundTask()
        endTransitionBackgroundTask()
        resetWatchdogState()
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
        progressStore.reset()
        queueItems = []
        originalQueue = []
        currentIndex = 0
        currentPlaylistID = nil
        currentArtworkImage = nil
        cachedNowPlayingArtwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let qURL = StorageManager.shared.queueStateURL
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: qURL)
        }
    }

    func seek(to seconds: Double) {
        cancelCrossfade()
        let safeSeconds = seconds.isFinite ? seconds : 0
        let target = max(0, min(safeSeconds, max(duration, 0)))
        lastObservedTime = target
        stalledSince = nil
        if isUsingEffectsEngine {
            effectsEngine.seek(to: target)
            progressStore.setExact(currentTime: target)
            updateNowPlayingInfo()
            persistQueueState()
            return
        }
        if activePlayer.currentItem == nil {
            progressStore.setExact(currentTime: target)
            pendingRestoreTime = target
            updateNowPlayingInfo()
            persistQueueState()
            return
        }
        let token = activeLoadToken
        let trackID = currentTrack?.id
        let cm = CMTime(seconds: target, preferredTimescale: 600)
        activePlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            guard finished else { return }
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.activeLoadToken == token,
                      self.currentTrack?.id == trackID else { return }
                self.progressStore.setExact(currentTime: target)
                self.lastObservedTime = target
                self.stalledSince = nil
                self.updateNowPlayingInfo()
                self.persistQueueState()
            }
        }
    }

    func syncEffectsStateIfNeeded() {
        guard let track = currentTrack else { return }
        let fileURL = track.relativeAudioPath.map { StorageManager.shared.resolveAudioURL(relativePath: $0) }
        let hasReadableFile = fileURL.map { FileManager.default.isReadableFile(atPath: $0.path) } ?? false
        let wantsEffects = effectsEngine.config.isEffectActive && hasReadableFile
        let desiredRate = currentEffectiveAVPlayerRate()

        if wantsEffects != isUsingEffectsEngine {
            let resumeTime = currentTime
            let wasPlaying = isPlaying
            pendingRestoreTime = resumeTime
            loadAndPlayCurrent(autoPlay: wasPlaying)
        } else if !isUsingEffectsEngine {
            let desiredAlgo: AVAudioTimePitchAlgorithm = abs(desiredRate - 1.0) > 0.01 ? .varispeed : .timeDomain
            if let item = activePlayer.currentItem, item.audioTimePitchAlgorithm != desiredAlgo {
                item.audioTimePitchAlgorithm = desiredAlgo
            }
            if isPlaying && abs(activePlayer.rate - desiredRate) > 0.005 {
                activePlayer.rate = desiredRate
            }
        }
        updateNowPlayingInfo()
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
                player.volume = self.currentTrackSoundCheckLinear
            }
        }
    }

    func applySoundCheckToCurrentTrack() {
        guard let track = currentTrack else { return }
        updateSoundCheckParameters(for: track, isStream: !currentLoadIsOffline)
    }

    private func updateSoundCheckParameters(for track: Track, isStream: Bool) {
        let norm = LoudnessAnalyzer.normalizationGain(
            loudnessDB: track.loudnessDB,
            peakLinear: track.peakLinear,
            enabled: soundCheckEnabled,
            isStream: isStream
        )
        let avVol = min(max(norm.linear, 0.15), 1.0)
        currentTrackSoundCheckLinear = avVol

        if isUsingEffectsEngine {
            effectsEngine.setNormalizationGainDB(norm.gainDB)
        } else if !isCrossfading && avFadeTask == nil {
            activePlayer.volume = avVol
        }
    }

    private func scheduleLazyLoudnessAnalysisIfNeeded(for track: Track) {
        guard track.loudnessDB == nil, let rel = track.relativeAudioPath else { return }
        let trackID = track.id
        LoudnessAnalyzer.shared.analyzeTrackIfNeeded(trackID: trackID, relativeAudioPath: rel) { [weak self] tid, ldb, peak in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for idx in self.queueItems.indices where self.queueItems[idx].track.id == tid {
                    self.queueItems[idx].track.loudnessDB = ldb
                    self.queueItems[idx].track.peakLinear = peak
                }
                for idx in self.originalQueue.indices where self.originalQueue[idx].track.id == tid {
                    self.originalQueue[idx].track.loudnessDB = ldb
                    self.originalQueue[idx].track.peakLinear = peak
                }
                if self.currentTrack?.id == tid {
                    self.applySoundCheckToCurrentTrack()
                }
            }
        }
    }

    // MARK: - Crossfade Logic

    private func cancelCrossfade() {
        let wasCrossfading = isCrossfading
        crossfadeTask?.cancel()
        crossfadeTask = nil
        isCrossfading = false
        crossfadedFromTrackID = nil
        if wasCrossfading {
            if isUsingEffectsEngine {
                primaryPlayer.pause()
                primaryPlayer.replaceCurrentItem(with: nil)
                secondaryPlayer.pause()
                secondaryPlayer.replaceCurrentItem(with: nil)
            } else {
                inactivePlayer.pause()
                inactivePlayer.replaceCurrentItem(with: nil)
                effectsEngine.stop()
            }
        }
        primaryPlayer.volume = currentTrackSoundCheckLinear
        secondaryPlayer.volume = currentTrackSoundCheckLinear
        effectsEngine.setMasterVolume(1.0)
    }

    private func checkCrossfadeTrigger() {
        guard crossfadeEnabled,
              repeatMode != .one,
              !isCrossfading,
              duration > crossfadeSeconds + 3.0 else { return }
        let rawRemaining = duration - currentTime
        let effectiveRate = isUsingEffectsEngine ? Double(max(effectsEngine.config.speedRate, 0.6)) : 1.0
        let remaining = rawRemaining / effectiveRate
        guard remaining > 0.2 && remaining <= crossfadeSeconds else { return }
        guard let cur = currentTrack, crossfadedFromTrackID != cur.id else { return }
        guard let nextIdx = resolveNextTrackIndex() else { return }

        if beginCrossfade(toIndex: nextIdx, duration: min(crossfadeSeconds, max(remaining, 1.0))) {
            crossfadedFromTrackID = cur.id
        }
    }

    private func nextPlayableIndex(after idx: Int) -> Int? {
        guard !queueItems.isEmpty else { return nil }
        if idx + 1 < queueItems.count {
            for i in (idx + 1)..<queueItems.count {
                if !unplayableTrackIDs.contains(queueItems[i].track.id) {
                    return i
                }
            }
        }
        if repeatMode == .all {
            let upper = min(max(0, idx), queueItems.count)
            for i in 0..<upper {
                if !unplayableTrackIDs.contains(queueItems[i].track.id) {
                    return i
                }
            }
        }
        return nil
    }

    private func resolveNextTrackIndex() -> Int? {
        nextPlayableIndex(after: currentIndex)
    }

    @discardableResult
    private func beginCrossfade(toIndex nextIdx: Int, duration fadeDuration: Double) -> Bool {
        guard queueItems.indices.contains(nextIdx) else { return false }
        let nextTrack = queueItems[nextIdx].track
        let nextRelURL: URL? = nextTrack.relativeAudioPath.map { StorageManager.shared.resolveAudioURL(relativePath: $0) }
        let nextWantsEngine = effectsEngine.config.isEffectActive && nextRelURL != nil

        // Case 1: Both current and next use AudioEffectsEngine (only if local file exists)
        if isUsingEffectsEngine && effectsEngine.config.isEffectActive, let fileURL = nextRelURL {
            isCrossfading = true
            flushListeningEvent(wasSkipped: false)
            currentIndex = nextIdx
            progressStore.setExact(currentTime: 0, duration: nextTrack.duration)
            refreshCurrentArtwork(for: nextTrack)
            startTelemetry(for: nextTrack.id)
            let fmt = nextTrack.format.isEmpty ? fileURL.pathExtension.uppercased() : nextTrack.format
            playbackBadge = "Офлайн • \(fmt) • EQ"

            do {
                updateSoundCheckParameters(for: nextTrack, isStream: false)
                try effectsEngine.crossfadeTo(url: fileURL, duration: fadeDuration)
                currentLoadIsOffline = true
                scheduleLazyLoudnessAnalysisIfNeeded(for: nextTrack)
                startWatchdogIfNeeded()
                startEngineTimeTaskIfNeeded()
                updateNowPlayingInfo()
                persistQueueState()
                schedulePrefetchAfterStart()
                crossfadeTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64((fadeDuration + 0.2) * 1_000_000_000))
                    guard let self = self, !Task.isCancelled else { return }
                    self.isCrossfading = false
                    self.crossfadedFromTrackID = nil
                }
                return true
            } catch {
                isCrossfading = false
                loadAndPlayCurrent(autoPlay: true)
                return false
            }
        }

        // Case 2a: AVPlayer -> AudioEffectsEngine (check BEFORE consuming AVPlayerItem preloads)
        if nextWantsEngine, let fileURL = nextRelURL, !isUsingEffectsEngine {
            isCrossfading = true
            let outgoingPlayer = activePlayer
            let outgoingStartVol = outgoingPlayer.volume
            flushListeningEvent(wasSkipped: false)
            currentIndex = nextIdx
            progressStore.setExact(currentTime: 0, duration: nextTrack.duration)
            refreshCurrentArtwork(for: nextTrack)
            startTelemetry(for: nextTrack.id)
            let fmt = nextTrack.format.isEmpty ? fileURL.pathExtension.uppercased() : nextTrack.format
            playbackBadge = "Офлайн • \(fmt) • EQ"

            do {
                isUsingEffectsEngine = true
                updateSoundCheckParameters(for: nextTrack, isStream: false)
                try effectsEngine.loadAndPlay(url: fileURL, startTime: 0, autoPlay: true, fadeInDuration: fadeDuration)
                currentLoadIsOffline = true
                scheduleLazyLoudnessAnalysisIfNeeded(for: nextTrack)
                startWatchdogIfNeeded()
                startEngineTimeTaskIfNeeded()
                updateNowPlayingInfo()
                runDualCrossfadeAVToEngine(outgoing: outgoingPlayer, from: outgoingStartVol, duration: fadeDuration)
                persistQueueState()
                schedulePrefetchAfterStart()
                return true
            } catch {
                isUsingEffectsEngine = false
                isCrossfading = false
                loadAndPlayCurrent(autoPlay: true)
                return false
            }
        }

        // Case 2b: Resolve AVPlayerItem for next track (offline / warmed / cached asset / local HLS)
        var nextItem: AVPlayerItem?
        var nextBadge = ""
        var nextIsOffline = false

        if let fileURL = nextRelURL, !effectsEngine.config.isEffectActive {
            nextItem = AVPlayerItem(asset: AVURLAsset(url: fileURL))
            let fmt = nextTrack.format.isEmpty ? fileURL.pathExtension.uppercased() : nextTrack.format
            nextBadge = "Офлайн • \(fmt)"
            nextIsOffline = true
        } else if let preloaded = preloadedItems.removeValue(forKey: nextTrack.id), preloaded.status != .failed {
            nextItem = preloaded
            nextBadge = preloadedBadges.removeValue(forKey: nextTrack.id)
                ?? prefetchedAssets.removeValue(forKey: nextTrack.id)?.badge
                ?? "Поток • \(nextTrack.sourceBadge)"
        } else if let warmed = takeWarmedNextItem(for: nextTrack.id) {
            nextItem = warmed.item
            nextBadge = warmed.badge
        } else if let cachedAsset = validCachedAsset(for: nextTrack.id) {
            let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
            if let built = makePlayerItem(from: cachedAsset, preferredPeakBitRate: streamTier.preferredPeakBitRate) {
                nextItem = built
                nextBadge = cachedAsset.badge
            }
        } else if let rel = nextTrack.hlsRelativePath, !rel.isEmpty {
            let url = StorageManager.shared.resolveHomeRelativeURL(rel)
            nextItem = AVPlayerItem(asset: AVURLAsset(url: url))
            nextBadge = nextTrack.format.isEmpty ? "Офлайн • HLS" : "Офлайн • \(nextTrack.format)"
            nextIsOffline = true
        }

        guard let incomingItem = nextItem else { return false }

        isCrossfading = true
        let wasFromEngine = isUsingEffectsEngine
        let outgoingPlayer = activePlayer
        let outgoingStartVol = wasFromEngine ? Float(1.0) : outgoingPlayer.volume
        let incomingPlayer = inactivePlayer

        flushListeningEvent(wasSkipped: false)
        currentIndex = nextIdx
        progressStore.setExact(currentTime: 0, duration: nextTrack.duration)
        refreshCurrentArtwork(for: nextTrack)
        startTelemetry(for: nextTrack.id)
        playbackBadge = nextBadge
        currentLoadIsOffline = nextIsOffline
        // Flip backend flag BEFORE updating Sound Check so Engine -> AVPlayer configures AVPlayer volume cleanly
        isUsingEffectsEngine = false
        updateSoundCheckParameters(for: nextTrack, isStream: !nextIsOffline)
        if nextIsOffline {
            scheduleLazyLoudnessAnalysisIfNeeded(for: nextTrack)
        }
        AudioTapProcessor.attachTapIfSupported(to: incomingItem)

        incomingItem.preferredForwardBufferDuration = 15.0
        let rate = currentEffectiveAVPlayerRate()
        incomingItem.audioTimePitchAlgorithm = abs(rate - 1.0) > 0.01 ? .varispeed : .timeDomain

        usingPrimaryPlayer.toggle()
        stopEngineTimeTask()
        startWatchdogIfNeeded()
        clearItemObservers()
        attachItemObservers(to: incomingItem)
        incomingPlayer.replaceCurrentItem(with: incomingItem)
        incomingPlayer.volume = 0.0
        incomingPlayer.play()
        if rate != 1.0 { incomingPlayer.rate = rate }
        updateNowPlayingInfo()

        let targetIncomingVol = currentTrackSoundCheckLinear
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
                    outgoingPlayer.volume = outgoingStartVol * (1.0 - smooth)
                }
                incomingPlayer.volume = targetIncomingVol * smooth
            }
            guard let self = self, !Task.isCancelled else { return }
            if wasFromEngine {
                self.effectsEngine.stop()
                self.effectsEngine.setMasterVolume(1.0)
            } else {
                outgoingPlayer.pause()
                outgoingPlayer.replaceCurrentItem(with: nil)
                outgoingPlayer.volume = self.currentTrackSoundCheckLinear
            }
            incomingPlayer.volume = self.currentTrackSoundCheckLinear
            self.isCrossfading = false
            self.crossfadedFromTrackID = nil
            self.persistQueueState()
            self.schedulePrefetchAfterStart()
        }
        return true
    }

    private func runDualCrossfadeAVToEngine(outgoing: AVPlayer, from startVolume: Float, duration fadeDuration: Double) {
        let steps = max(Int(fadeDuration * 20), 6)
        let stepNs = UInt64((fadeDuration / Double(steps)) * 1_000_000_000)
        let safeStartVol = startVolume.isFinite ? min(max(startVolume, 0), 1) : 1.0
        crossfadeTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: stepNs)
                if Task.isCancelled { return }
                let t = Float(step) / Float(steps)
                let smooth = t * t * (3 - 2 * t)
                outgoing.volume = safeStartVol * (1.0 - smooth)
            }
            guard let self = self, !Task.isCancelled else { return }
            outgoing.pause()
            outgoing.replaceCurrentItem(with: nil)
            outgoing.volume = self.currentTrackSoundCheckLinear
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
            let isEarlySkip = accumulatedListenTime < 25.0 || (duration > 0 && (currentTime / duration) < 0.72)
            if isEarlySkip {
                consecutiveSkips += 1
                if consecutiveSkips >= 2 {
                    consecutiveSkips = 0
                    trimUpcomingDiscoveries(count: 3)
                }
            } else {
                consecutiveSkips = 0
            }
        } else {
            consecutiveSkips = 0
            if let finished = currentTrack,
               repeatMode != .one,
               (discoveredTrackIDs.contains(finished.id) || finished.isDiscovery),
               (activeWaveMode == .myWave || isAutoplayEnabled),
               NetworkMonitor.shared.isConnected {
                adaptSessionOnPositiveSignal(for: finished)
            }
        }
        flushListeningEvent(wasSkipped: userInitiated)

        if !userInitiated && repeatMode == .one {
            seek(to: 0)
            play()
            return
        }

        if NetworkQualityMonitor.shared.mode == .offlineOnly && (activeWaveMode == .myWave || isAutoplayEnabled) {
            if let offlineIdx = findNextOfflineIndex(after: currentIndex) {
                currentIndex = offlineIdx
                persistQueueState()
                loadAndPlayCurrent(autoPlay: true)
                if (queueItems.count - currentIndex) <= 4 {
                    refillEndlessWave(advanceOnFinish: false)
                }
            } else {
                refillEndlessWave(advanceOnFinish: true)
            }
            return
        }

        if let nextIdx = nextPlayableIndex(after: currentIndex) {
            currentIndex = nextIdx
            persistQueueState()
            loadAndPlayCurrent(autoPlay: true)
            if (activeWaveMode != nil || isAutoplayEnabled) && (queueItems.count - currentIndex) <= 4 {
                refillEndlessWave(advanceOnFinish: false)
            }
        } else if activeWaveMode != nil || isAutoplayEnabled {
            refillEndlessWave(advanceOnFinish: true)
        } else {
            pause()
            seek(to: 0)
        }
    }

    func notifyTrackLiked(_ track: Track) {
        discoveredTrackIDs.remove(track.id)
        for idx in queueItems.indices where queueItems[idx].track.id == track.id {
            queueItems[idx].track.isDiscovery = false
        }
        if (track.isDiscovery || activeWaveMode == .myWave), NetworkMonitor.shared.isConnected {
            adaptSessionOnPositiveSignal(for: track)
        }
    }

    func notifyTrackDisliked(_ track: Track) {
        trimUpcomingDiscoveries(count: 3)
    }

    func markTrackAddedToPlaylist(trackID: String) {
        discoveredTrackIDs.remove(trackID)
        for idx in queueItems.indices where queueItems[idx].track.id == trackID {
            queueItems[idx].track.isDiscovery = false
            queueItems[idx].isSmartRecommendation = false
        }
    }

    private func trimUpcomingDiscoveries(count: Int) {
        guard count > 0, currentIndex + 1 < queueItems.count else { return }
        var removed = 0
        var idx = currentIndex + 1
        var removedIDs: [String] = []
        while idx < queueItems.count && removed < count {
            let item = queueItems[idx]
            if discoveredTrackIDs.contains(item.track.id) || item.track.isDiscovery {
                removedIDs.append(item.track.id)
                queueItems.remove(at: idx)
                removed += 1
            } else {
                idx += 1
            }
        }
        guard !removedIDs.isEmpty else { return }
        let removedSet = Set(removedIDs)
        originalQueue.removeAll { removedSet.contains($0.track.id) }
        for tid in removedIDs {
            preloadedItems.removeValue(forKey: tid)
            preloadedBadges.removeValue(forKey: tid)
            prefetchedAssets.removeValue(forKey: tid)
            if warmedNextItem?.trackID == tid { warmedNextItem = nil }
        }
        persistQueueState()
    }

    private func adaptSessionOnPositiveSignal(for seed: Track) {
        guard NetworkMonitor.shared.isConnected, seed.sourceID == "soundcloud" else { return }
        let generation = queueGeneration
        let existingPairKeys = Set(queueItems.map { "\($0.track.sourceID):\($0.track.remoteID)" })
        let existingDedupKeys = Set(queueItems.map(\.track.dedupKey))
        let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)

        sessionAdaptTask?.cancel()
        sessionAdaptTask = Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            guard let related = try? await ProviderRegistry.shared.soundCloud.relatedPlayableTracks(trackID: seed.remoteID, limit: 15),
                  !related.isEmpty else { return }

            let feedback = DatabaseManager.shared.fetchAllFeedback()
            let dislikedPairs = Set(
                DatabaseManager.shared.fetchAllTracks()
                    .filter { feedback[$0.id] == .disliked }
                    .map { "\($0.sourceID):\($0.remoteID)" }
            )
            let seedScript = RecommendationEngine.shared.detectScript(for: seed)

            var seenDedup = existingDedupKeys
            let filtered = related.filter { rt in
                let pair = "\(rt.sourceID):\(rt.remoteID)"
                guard !existingPairKeys.contains(pair), !dislikedPairs.contains(pair) else { return false }
                if rt.duration > 0 && (rt.duration < 42 || rt.duration > 660) { return false }
                let resolved = ArtistResolver.resolve(remoteTrack: rt)
                if resolved.versionTag == "snippet" { return false }
                guard seenDedup.insert(resolved.dedupKey).inserted else { return false }
                if seedScript == .cyrillic {
                    let s = RecommendationEngine.shared.detectScript(title: resolved.cleanTitle, artist: resolved.canonicalArtist, genre: rt.genre)
                    if s != .cyrillic { return false }
                }
                return true
            }
            guard !filtered.isEmpty else { return }

            let validated = await self.filterPlayableDiscoveries(Array(filtered.prefix(6)), maxCount: 3, streamTier: streamTier)
            guard !Task.isCancelled, !validated.isEmpty else { return }

            let stored = DatabaseManager.shared.batchUpsertTracks(validated.map(\.track))
            var assetsByTrackID: [String: CachedResolvedAsset] = [:]
            for (idx, storedTrack) in stored.enumerated() where idx < validated.count {
                assetsByTrackID[storedTrack.id] = CachedResolvedAsset(
                    trackID: storedTrack.id,
                    asset: validated[idx].asset,
                    badge: validated[idx].badge,
                    createdAt: Date()
                )
            }

            await MainActor.run { [weak self] in
                guard let self = self, self.queueGeneration == generation, !self.queueItems.isEmpty else { return }
                let liveIDs = Set(self.queueItems.map(\.track.id))
                let liveDedupKeys = Set(self.queueItems.map(\.track.dedupKey))
                let fresh = stored.filter { !liveIDs.contains($0.id) && !liveDedupKeys.contains($0.dedupKey) }
                guard !fresh.isEmpty else { return }

                for (tid, entry) in assetsByTrackID {
                    self.prefetchedAssets[tid] = entry
                }
                for t in fresh {
                    self.discoveredTrackIDs.insert(t.id)
                }

                var insertAt = min(self.currentIndex + 2, self.queueItems.count)
                for track in fresh {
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
                self.schedulePrefetchAfterStart(delaySeconds: 0.8)
            }
        }
    }

    private struct ValidatedDiscovery: Sendable {
        let track: Track
        let asset: PlaybackAsset
        let badge: String
    }

    /// Pre-validates online discovery candidates using 2 concurrent workers and a 6s timeout per track.
    /// Never invokes YouTube fallback in background validation.
    nonisolated private func filterPlayableDiscoveries(
        _ candidates: [RemoteTrack],
        maxCount: Int,
        streamTier: AudioQualityTier
    ) async -> [ValidatedDiscovery] {
        guard !candidates.isEmpty, maxCount > 0 else { return [] }
        let maxWorkers = 2
        var orderedResults = Array<ValidatedDiscovery?>(repeating: nil, count: candidates.count)
        var nextIndex = 0
        var confirmedCount = 0

        await withTaskGroup(of: (Int, ValidatedDiscovery?).self) { group in
            let initial = min(maxWorkers, candidates.count)
            for _ in 0..<initial {
                let idx = nextIndex
                nextIndex += 1
                let rt = candidates[idx]
                group.addTask {
                    let res = await self.validateSingleDiscovery(rt, streamTier: streamTier)
                    return (idx, res)
                }
            }

            while let (idx, validated) = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let validated {
                    orderedResults[idx] = validated
                    confirmedCount += 1
                    if confirmedCount >= maxCount {
                        group.cancelAll()
                        break
                    }
                }
                if nextIndex < candidates.count && confirmedCount < maxCount {
                    let idx2 = nextIndex
                    nextIndex += 1
                    let rt2 = candidates[idx2]
                    group.addTask {
                        let res = await self.validateSingleDiscovery(rt2, streamTier: streamTier)
                        return (idx2, res)
                    }
                }
            }
        }

        return Array(orderedResults.compactMap { $0 }.prefix(maxCount))
    }

    nonisolated private func validateSingleDiscovery(
        _ rt: RemoteTrack,
        streamTier: AudioQualityTier
    ) async -> ValidatedDiscovery? {
        guard let provider = ProviderRegistry.shared.provider(for: rt.sourceID) else { return nil }
        do {
            let asset: PlaybackAsset = try await withThrowingTaskGroup(of: PlaybackAsset.self) { group in
                group.addTask {
                    try await provider.resolvePlaybackAsset(
                        trackID: rt.remoteID,
                        remoteURL: rt.remoteURL,
                        preferredQuality: streamTier
                    )
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: 6_000_000_000)
                    throw PrefetchTimeoutError.timedOut
                }
                guard let first = try await group.next() else {
                    throw PrefetchTimeoutError.timedOut
                }
                group.cancelAll()
                return first
            }
            let track = rt.toTrack(isDiscovery: true)
            let kbpsSuffix = asset.bitrateKbps.map { " \($0)k" } ?? ""
            let badge: String
            switch asset.kind {
            case .remoteDirect(_, _, let fmt):
                badge = "Поток • \(track.sourceBadge) \(fmt)\(kbpsSuffix)"
            case .remoteHLS:
                badge = "Поток • \(track.sourceBadge) HLS\(kbpsSuffix)"
            case .localFile:
                badge = "Офлайн"
            case .localHLSBookmark:
                badge = "Офлайн • HLS"
            }
            return ValidatedDiscovery(track: track, asset: asset, badge: badge)
        } catch {
            return nil
        }
    }

    private func blendWaveDiscoveries(
        online: [Track],
        familiar: [Track],
        moreDiscovery: Bool
    ) -> [Track] {
        guard !online.isEmpty else { return familiar }
        guard !familiar.isEmpty else { return online }

        // Normal My Wave: 75% new (3 online : 1 familiar)
        // "Больше нового": 95% new (19 online : 1 familiar)
        let onlinePerFamiliar = moreDiscovery ? 19 : 3
        var blended: [Track] = []
        var seen = Set<String>()
        var seenDedup = Set<String>()
        var oIdx = 0
        var fIdx = 0

        while oIdx < online.count {
            var streak = 0
            while streak < onlinePerFamiliar && oIdx < online.count {
                let t = online[oIdx]
                oIdx += 1
                if seen.insert(t.id).inserted && seenDedup.insert(t.dedupKey).inserted {
                    blended.append(t)
                    streak += 1
                }
            }
            if fIdx < familiar.count {
                let f = familiar[fIdx]
                fIdx += 1
                if seen.insert(f.id).inserted && seenDedup.insert(f.dedupKey).inserted {
                    blended.append(f)
                }
            }
        }
        return blended
    }

    private func enrichMyWaveOnline(generation: UUID, seed: Track?, moreDiscovery: Bool) {
        let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
        let targetOnlineCount = moreDiscovery ? 20 : 16
        waveEnrichTask?.cancel()
        waveEnrichTask = Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            let allTracks = DatabaseManager.shared.fetchAllTracks()
            let profile = RecommendationEngine.shared.buildTasteProfile(allTracks: allTracks, seedTrack: seed)
            let remoteDiscoveries = await RecommendationEngine.shared.fetchOnlineDiscoveries(
                profile: profile,
                limit: moreDiscovery ? 28 : 22
            )
            guard !Task.isCancelled, !remoteDiscoveries.isEmpty else { return }

            let headCandidates = Array(remoteDiscoveries.prefix(4))
            let validated = await self.filterPlayableDiscoveries(
                headCandidates,
                maxCount: 4,
                streamTier: streamTier
            )
            guard !Task.isCancelled else { return }

            var seenPairs = Set(validated.map { "\($0.track.sourceID):\($0.track.remoteID)" })
            var seenDedup = Set(validated.map(\.track.dedupKey))
            let remainingBudget = max(0, targetOnlineCount - validated.count)
            var tailTracks: [Track] = []
            tailTracks.reserveCapacity(remainingBudget)
            for rt in remoteDiscoveries.dropFirst(headCandidates.count) {
                if tailTracks.count >= remainingBudget { break }
                let pair = "\(rt.sourceID):\(rt.remoteID)"
                guard seenPairs.insert(pair).inserted else { continue }
                let track = rt.toTrack(isDiscovery: true)
                guard seenDedup.insert(track.dedupKey).inserted else { continue }
                tailTracks.append(track)
            }

            let combinedTracks = validated.map(\.track) + tailTracks
            guard !combinedTracks.isEmpty else { return }

            let stored = DatabaseManager.shared.batchUpsertTracks(combinedTracks)
            var assetsByTrackID: [String: CachedResolvedAsset] = [:]
            for (idx, storedTrack) in stored.enumerated() where idx < validated.count {
                assetsByTrackID[storedTrack.id] = CachedResolvedAsset(
                    trackID: storedTrack.id,
                    asset: validated[idx].asset,
                    badge: validated[idx].badge,
                    createdAt: Date()
                )
            }

            await MainActor.run { [weak self] in
                guard let self = self, self.queueGeneration == generation, !self.queueItems.isEmpty else { return }

                for (tid, entry) in assetsByTrackID {
                    self.prefetchedAssets[tid] = entry
                }

                let playedOrCurrentIDs = Set(self.queueItems.prefix(self.currentIndex + 1).map(\.track.id))
                let playedOrCurrentDedupKeys = Set(self.queueItems.prefix(self.currentIndex + 1).map(\.track.dedupKey))
                let freshOnline = stored.filter { !playedOrCurrentIDs.contains($0.id) && !playedOrCurrentDedupKeys.contains($0.dedupKey) }
                guard !freshOnline.isEmpty else { return }

                for t in freshOnline { self.discoveredTrackIDs.insert(t.id) }

                let existingTailFamiliar = self.queueItems
                    .dropFirst(self.currentIndex + 1)
                    .map(\.track)
                    .filter { !$0.isDiscovery && !self.discoveredTrackIDs.contains($0.id) }

                let blendedTail = self.blendWaveDiscoveries(
                    online: freshOnline,
                    familiar: existingTailFamiliar,
                    moreDiscovery: moreDiscovery
                )

                let head = Array(self.queueItems.prefix(self.currentIndex + 1))
                let tailItems = blendedTail.map { QueueItem(track: $0) }
                self.queueItems = head + tailItems
                self.originalQueue = self.queueItems
                self.persistQueueState()
                self.schedulePrefetchAfterStart(delaySeconds: 0.8)
            }
        }
    }

    private func refillEndlessWave(advanceOnFinish: Bool = true) {
        guard !isRefillingWave else { return }
        isRefillingWave = true

        let generation = queueGeneration
        let refillToken = UUID()
        refillWaveToken = refillToken
        let mode = activeWaveMode ?? .myWave
        let seed = currentTrack
        let isOnline = (NetworkQualityMonitor.shared.mode == .online)
        let allowMixOnline = mixOnlineRecommendations
        let moreDiscovery = waveMoreDiscovery
        let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
        let recentQueueIDs = Set(queueItems.suffix(30).map(\.track.id))
        let recentQueueDedupKeys = Set(queueItems.suffix(45).map(\.track.dedupKey))

        refillWaveTask?.cancel()
        refillWaveTask = Task.detached(priority: .utility) { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    guard let self = self, self.refillWaveToken == refillToken else { return }
                    self.isRefillingWave = false
                    self.refillWaveTask = nil
                }
            }

            var storedOnline: [Track] = []
            var assetsByTrackID: [String: CachedResolvedAsset] = [:]
            if isOnline && allowMixOnline {
                let allTracksNow = DatabaseManager.shared.fetchAllTracks()
                let profile = RecommendationEngine.shared.buildTasteProfile(allTracks: allTracksNow, seedTrack: seed)
                let discoveries = await RecommendationEngine.shared.fetchOnlineDiscoveries(
                    profile: profile,
                    limit: moreDiscovery ? 24 : 18
                )
                if !discoveries.isEmpty {
                    let headCandidates = Array(discoveries.prefix(4))
                    let validated = await self?.filterPlayableDiscoveries(
                        headCandidates,
                        maxCount: 4,
                        streamTier: streamTier
                    ) ?? []
                    let targetOnlineCount = moreDiscovery ? 19 : 15
                    var seenPairs = Set(validated.map { "\($0.track.sourceID):\($0.track.remoteID)" })
                    var seenDedup = Set(validated.map(\.track.dedupKey))
                    let remainingBudget = max(0, targetOnlineCount - validated.count)
                    var tailTracks: [Track] = []
                    tailTracks.reserveCapacity(remainingBudget)
                    for rt in discoveries.dropFirst(headCandidates.count) {
                        if tailTracks.count >= remainingBudget { break }
                        let pair = "\(rt.sourceID):\(rt.remoteID)"
                        guard seenPairs.insert(pair).inserted else { continue }
                        let track = rt.toTrack(isDiscovery: true)
                        guard seenDedup.insert(track.dedupKey).inserted else { continue }
                        tailTracks.append(track)
                    }

                    let combinedOnline = validated.map(\.track) + tailTracks
                    if !combinedOnline.isEmpty {
                        storedOnline = DatabaseManager.shared.batchUpsertTracks(combinedOnline)
                        for (idx, storedTrack) in storedOnline.enumerated() where idx < validated.count {
                            assetsByTrackID[storedTrack.id] = CachedResolvedAsset(
                                trackID: storedTrack.id,
                                asset: validated[idx].asset,
                                badge: validated[idx].badge,
                                createdAt: Date()
                            )
                        }
                    }
                }
            }

            let allTracks = DatabaseManager.shared.fetchAllTracks()
            let candidatePool: [Track]
            if !isOnline {
                candidatePool = allTracks.filter {
                    $0.isAvailableOffline && StorageManager.shared.verifyAudioExistsOnDisk(for: $0)
                }
            } else {
                candidatePool = allTracks
            }
            let localFresh = RecommendationEngine.shared.buildQueue(
                mode: mode,
                allTracks: candidatePool,
                seedTrack: seed,
                offlineOnly: !isOnline,
                limit: 24,
                moreDiscovery: moreDiscovery
            )

            await MainActor.run { [weak self] in
                guard let self = self, self.queueGeneration == generation, !self.queueItems.isEmpty else { return }

                for (tid, entry) in assetsByTrackID {
                    self.prefetchedAssets[tid] = entry
                }

                let existingQueueIDs = recentQueueIDs.union(self.queueItems.suffix(30).map(\.track.id))
                let existingQueueDedupKeys = recentQueueDedupKeys.union(self.queueItems.suffix(45).map(\.track.dedupKey))
                let onlineFiltered = storedOnline.filter { !existingQueueIDs.contains($0.id) && !existingQueueDedupKeys.contains($0.dedupKey) }
                let localFiltered = localFresh.filter { !existingQueueIDs.contains($0.id) && !existingQueueDedupKeys.contains($0.dedupKey) }

                for t in onlineFiltered { self.discoveredTrackIDs.insert(t.id) }

                let blended = self.blendWaveDiscoveries(
                    online: onlineFiltered,
                    familiar: localFiltered,
                    moreDiscovery: moreDiscovery
                )

                let finalTracks = blended.isEmpty ? localFresh : blended
                let additions = finalTracks.map { QueueItem(track: $0) }
                if !additions.isEmpty {
                    self.queueItems.append(contentsOf: additions)
                    self.originalQueue.append(contentsOf: additions)
                    if advanceOnFinish {
                        if let nextIdx = self.nextPlayableIndex(after: self.currentIndex) {
                            self.currentIndex = nextIdx
                            self.persistQueueState()
                            self.loadAndPlayCurrent(autoPlay: true)
                        }
                    } else {
                        self.persistQueueState()
                        self.schedulePrefetchAfterStart(delaySeconds: 0.8)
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
        let nextMode: ShuffleMode
        if activeWaveMode == nil {
            switch shuffleMode {
            case .off: nextMode = .standard
            case .standard: nextMode = .smart
            case .smart: nextMode = .off
            }
        } else {
            nextMode = (shuffleMode == .off) ? .standard : .off
        }
        setShuffleMode(nextMode)
    }

    func setShuffleMode(_ mode: ShuffleMode) {
        shuffleMode = mode
        smartShuffleTask?.cancel()
        guard queueItems.indices.contains(currentIndex) else { return }
        let currentItem = queueItems[currentIndex]

        switch mode {
        case .standard:
            removeSmartRecommendationsFromQueue()
            if queueItems.indices.contains(currentIndex) {
                let head = Array(queueItems[...currentIndex])
                let tailStart = currentIndex + 1
                let tail = tailStart < queueItems.count ? Array(queueItems[tailStart...]).shuffled() : []
                queueItems = head + tail
            }
        case .smart:
            let seedTracks = originalQueue.filter { !$0.isSmartRecommendation }.map(\.track)
            if currentIndex + 1 < queueItems.count && !queueItems.contains(where: \.isSmartRecommendation) {
                let head = Array(queueItems[...currentIndex])
                let tail = Array(queueItems[(currentIndex + 1)...]).shuffled()
                queueItems = head + tail
            }
            if NetworkMonitor.shared.isConnected {
                injectSmartShuffleRecommendations(
                    seeds: seedTracks.isEmpty ? queueItems.map(\.track) : seedTracks,
                    generation: queueGeneration
                )
            }
        case .off:
            removeSmartRecommendationsFromQueue()
            if !originalQueue.isEmpty {
                let liveByID = Dictionary(uniqueKeysWithValues: queueItems.map { ($0.id, $0) })
                var restored = originalQueue.compactMap { liveByID[$0.id] }
                let restoredIDs = Set(restored.map(\.id))
                for item in queueItems where !restoredIDs.contains(item.id) {
                    restored.append(item)
                }
                queueItems = restored.isEmpty ? queueItems : restored
                currentIndex = queueItems.firstIndex(where: { $0.id == currentItem.id }) ?? 0
            }
        }
        warmedNextItem = nil
        preloadedItems.removeAll()
        preloadedBadges.removeAll()
        persistQueueState()
        schedulePrefetchAfterStart(delaySeconds: 0.8)
    }

    private func removeSmartRecommendationsFromQueue() {
        let currentItemID = queueItems.indices.contains(currentIndex) ? queueItems[currentIndex].id : nil
        let removedIDs = queueItems.filter(\.isSmartRecommendation).map(\.track.id)
        queueItems.removeAll { $0.isSmartRecommendation }
        originalQueue.removeAll { $0.isSmartRecommendation }
        for tid in removedIDs {
            preloadedItems.removeValue(forKey: tid)
            preloadedBadges.removeValue(forKey: tid)
        }
        if let cid = currentItemID, let newIdx = queueItems.firstIndex(where: { $0.id == cid }) {
            currentIndex = newIdx
        } else if !queueItems.isEmpty {
            currentIndex = min(currentIndex, queueItems.count - 1)
        } else {
            currentIndex = 0
        }
    }

    private func injectSmartShuffleRecommendations(seeds: [Track], generation: UUID) {
        let streamableSeeds = seeds.filter(\.canStream)
        guard !streamableSeeds.isEmpty else { return }

        let pickedSeeds = Array(streamableSeeds.shuffled().prefix(4))
        let existingPairKeys = Set(seeds.map { "\($0.sourceID):\($0.remoteID)" } + queueItems.map { "\($0.track.sourceID):\($0.track.remoteID)" })
        let existingDedupKeys = Set(seeds.map(\.dedupKey) + queueItems.map(\.track.dedupKey))
        let seedArtistsNormalized = Set(seeds.flatMap { [$0.effectiveArtistKey] + $0.featuredArtistKeys }.filter { !$0.isEmpty })
        let dominantScript = RecommendationEngine.shared.detectScript(
            title: pickedSeeds.map(\.displayTitle).joined(separator: " "),
            artist: pickedSeeds.map(\.displayArtist).joined(separator: " "),
            genre: ""
        )
        let desiredRecs = max(2, min(10, (queueItems.count - currentIndex) / 3 + 2))
        let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)

        smartShuffleTask?.cancel()
        smartShuffleTask = Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            var candidates: [RemoteTrack] = []

            await withTaskGroup(of: [RemoteTrack].self) { group in
                for seed in pickedSeeds {
                    group.addTask {
                        if seed.sourceID == "soundcloud" {
                            return (try? await ProviderRegistry.shared.soundCloud.relatedPlayableTracks(trackID: seed.remoteID, limit: 20)) ?? []
                        }
                        guard let provider = ProviderRegistry.shared.provider(for: seed.sourceID) else { return [] }
                        return (try? await provider.relatedTracks(trackID: seed.remoteID)) ?? []
                    }
                }
                for await batch in group {
                    candidates.append(contentsOf: batch)
                }
            }

            guard !Task.isCancelled, !candidates.isEmpty else { return }

            let feedback = DatabaseManager.shared.fetchAllFeedback()
            let dislikedPairs = Set(
                DatabaseManager.shared.fetchAllTracks()
                    .filter { feedback[$0.id] == .disliked }
                    .map { "\($0.sourceID):\($0.remoteID)" }
            )

            var seenPairs = Set<String>()
            var seenDedupKeys = existingDedupKeys
            let filtered = candidates.filter { rt in
                let pair = "\(rt.sourceID):\(rt.remoteID)"
                guard !existingPairKeys.contains(pair),
                      !dislikedPairs.contains(pair),
                      seenPairs.insert(pair).inserted else { return false }
                if rt.duration > 0 && (rt.duration < 42 || rt.duration > 660) { return false }
                let resolved = ArtistResolver.resolve(remoteTrack: rt)
                if resolved.versionTag == "snippet" { return false }
                guard seenDedupKeys.insert(resolved.dedupKey).inserted else { return false }
                if dominantScript == .cyrillic {
                    let s = RecommendationEngine.shared.detectScript(title: resolved.cleanTitle, artist: resolved.canonicalArtist, genre: rt.genre)
                    let rtArtists = Set(([resolved.artistKey] + resolved.featuredArtistKeys).filter { !$0.isEmpty })
                    if s != .cyrillic && rtArtists.isDisjoint(with: seedArtistsNormalized) {
                        return false
                    }
                }
                return true
            }
            guard !filtered.isEmpty else { return }

            let validated = await self.filterPlayableDiscoveries(
                Array(filtered.prefix(desiredRecs * 2)),
                maxCount: desiredRecs,
                streamTier: streamTier
            )
            guard !Task.isCancelled, !validated.isEmpty else { return }

            let stored = DatabaseManager.shared.batchUpsertTracks(validated.map(\.track))
            var assetsByTrackID: [String: CachedResolvedAsset] = [:]
            for (idx, storedTrack) in stored.enumerated() where idx < validated.count {
                assetsByTrackID[storedTrack.id] = CachedResolvedAsset(
                    trackID: storedTrack.id,
                    asset: validated[idx].asset,
                    badge: validated[idx].badge,
                    createdAt: Date()
                )
            }

            await MainActor.run { [weak self] in
                guard let self = self,
                      self.queueGeneration == generation,
                      self.shuffleMode == .smart,
                      self.queueItems.indices.contains(self.currentIndex) else { return }

                for (tid, entry) in assetsByTrackID {
                    self.prefetchedAssets[tid] = entry
                }

                let head = Array(self.queueItems[...self.currentIndex])
                let existingNormalTail = Array(self.queueItems[(self.currentIndex + 1)...]).filter { !$0.isSmartRecommendation }
                let existingIDs = Set(self.queueItems.map(\.track.id))
                let recs = stored.filter { !existingIDs.contains($0.id) }
                guard !recs.isEmpty else { return }

                var newTail: [QueueItem] = []
                var recIdx = 0
                for (offset, item) in existingNormalTail.enumerated() {
                    newTail.append(item)
                    if (offset + 1) % 3 == 0 && recIdx < recs.count {
                        newTail.append(QueueItem(track: recs[recIdx], isSmartRecommendation: true))
                        recIdx += 1
                    }
                }
                if existingNormalTail.count < 3 && recIdx < recs.count {
                    newTail.append(QueueItem(track: recs[recIdx], isSmartRecommendation: true))
                }

                self.queueItems = head + newTail
                self.persistQueueState()
                self.schedulePrefetchAfterStart(delaySeconds: 0.8)
            }
        }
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

    private func applyCachedArtworkInBackground(_ img: UIImage, for trackID: String) {
        let fallback = ThemeManager.shared.accentColor
        self.currentArtworkImage = img
        if let cachedColors = ArtworkColorExtractor.cachedColors(for: trackID) {
            self.artworkColors = cachedColors
        }

        artworkTask?.cancel()
        artworkTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let extracted = ArtworkColorExtractor.extractColors(from: img, trackID: trackID, fallbackAccent: fallback)
            guard !Task.isCancelled else { return }
            let mediaArtwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            await MainActor.run { [weak self] in
                guard let self = self, !Task.isCancelled, self.currentTrack?.id == trackID else { return }
                self.artworkColors = extracted
                self.cachedNowPlayingArtwork = (trackID, mediaArtwork)
                self.updateNowPlayingInfo()
            }
        }
    }

    func refreshCurrentArtwork(for track: Track) {
        let trackID = track.id
        let relPath = track.relativeArtworkPath
        let artRemote = track.artworkRemoteURL
        let fallback = ThemeManager.shared.accentColor

        artworkTask?.cancel()
        artworkTask = nil

        if let rel = relPath, let cachedImg = StorageManager.shared.cachedArtwork(relativePath: rel) {
            applyCachedArtworkInBackground(cachedImg, for: trackID)
            return
        }

        self.currentArtworkImage = nil
        self.cachedNowPlayingArtwork = nil
        self.artworkColors = ArtworkColorExtractor.cachedColors(for: trackID) ?? [Color(red: 0.18, green: 0.18, blue: 0.24), Color(white: 0.08)]

        let isConnected = NetworkMonitor.shared.isConnected
        artworkTask = Task.detached(priority: .utility) { [weak self] in
            var resolvedImg: UIImage?
            if let rel = relPath {
                resolvedImg = StorageManager.shared.loadArtwork(relativePath: rel)
            }
            if resolvedImg == nil, isConnected, let artStr = artRemote, let url = URL(string: artStr) {
                if let (data, _) = try? await URLSession.shared.data(from: url),
                   let savedRel = StorageManager.shared.saveDownsampledArtwork(data: data, trackID: trackID) {
                    DatabaseManager.shared.updateArtworkPath(trackID: trackID, relativeArtworkPath: savedRel)
                    resolvedImg = StorageManager.shared.loadArtwork(relativePath: savedRel)
                }
            }
            guard !Task.isCancelled, let img = resolvedImg else { return }
            let extracted = ArtworkColorExtractor.extractColors(from: img, trackID: trackID, fallbackAccent: fallback)
            guard !Task.isCancelled else { return }
            let mediaArtwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            await MainActor.run { [weak self] in
                guard let self = self, !Task.isCancelled, self.currentTrack?.id == trackID else { return }
                self.currentArtworkImage = img
                self.artworkColors = extracted
                self.cachedNowPlayingArtwork = (trackID, mediaArtwork)
                self.updateNowPlayingInfo()
            }
        }
    }

    // MARK: - Lightweight 3-Track Asset Prefetch & 1-Track Near-End Warming

    private enum PrefetchTimeoutError: Error {
        case timedOut
    }

    private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(seconds, 0.1) * 1_000_000_000))
                throw PrefetchTimeoutError.timedOut
            }
            guard let result = try await group.next() else {
                throw PrefetchTimeoutError.timedOut
            }
            group.cancelAll()
            return result
        }
    }

    private func invalidateAllPrefetch() {
        prefetchDelayTask?.cancel()
        prefetchDelayTask = nil
        activePrefetchTask?.cancel()
        activePrefetchTask = nil
        warmingTask?.cancel()
        warmingTask = nil
        prefetchedAssets.removeAll()
        preloadedItems.removeAll()
        preloadedBadges.removeAll()
        prefetchAttemptedIDs.removeAll()
        warmedNextItem = nil
    }

    private func validCachedAsset(for trackID: String) -> CachedResolvedAsset? {
        guard let entry = prefetchedAssets.removeValue(forKey: trackID) else { return nil }
        if Date().timeIntervalSince(entry.createdAt) >= prefetchTTL {
            return nil
        }
        return entry
    }

    private func takeWarmedNextItem(for trackID: String) -> WarmedNextEntry? {
        guard let warmed = warmedNextItem, warmed.trackID == trackID else { return nil }
        warmedNextItem = nil
        if Date().timeIntervalSince(warmed.createdAt) >= prefetchTTL {
            return nil
        }
        return warmed
    }

    private func upcomingTracksForPrefetch(limit: Int) -> [Track] {
        guard !queueItems.isEmpty else { return [] }
        var result: [Track] = []
        var idx = currentIndex + 1
        while idx < queueItems.count && result.count < limit {
            let t = queueItems[idx].track
            if !unplayableTrackIDs.contains(t.id) {
                result.append(t)
            }
            idx += 1
        }
        if repeatMode == .all && result.count < limit {
            var wrapIdx = 0
            while wrapIdx < currentIndex && result.count < limit {
                let t = queueItems[wrapIdx].track
                if !unplayableTrackIDs.contains(t.id) && !result.contains(where: { $0.id == t.id }) {
                    result.append(t)
                }
                wrapIdx += 1
            }
        }
        return result
    }

    private func prunePreloadedItemsBehindCurrent() {
        let upcomingIDs = Set(upcomingTracksForPrefetch(limit: maxPrefetchLookahead).map(\.id))
        for key in Array(preloadedItems.keys) where !upcomingIDs.contains(key) {
            preloadedItems.removeValue(forKey: key)
            preloadedBadges.removeValue(forKey: key)
        }
        while preloadedItems.count > maxPreloadedItems {
            let orderedUpcoming = upcomingTracksForPrefetch(limit: maxPrefetchLookahead).map(\.id)
            if let lastKey = preloadedItems.keys.max(by: {
                (orderedUpcoming.firstIndex(of: $0) ?? Int.max) < (orderedUpcoming.firstIndex(of: $1) ?? Int.max)
            }) {
                preloadedItems.removeValue(forKey: lastKey)
                preloadedBadges.removeValue(forKey: lastKey)
            } else {
                break
            }
        }
    }

    private func schedulePrefetchAfterStart(delaySeconds: TimeInterval = 0.8) {
        prefetchDelayTask?.cancel()
        activePrefetchTask?.cancel()
        activePrefetchTask = nil

        guard !queueItems.isEmpty else { return }

        let generation = queueGeneration
        prefetchDelayTask = Task { [weak self] in
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self = self, self.queueGeneration == generation else { return }
                self.startSequentialAssetPrefetch(generation: generation)
            }
        }
    }

    private func startSequentialAssetPrefetch(generation: UUID) {
        guard !queueItems.isEmpty else { return }

        let targets = upcomingTracksForPrefetch(limit: maxPrefetchLookahead)
        let targetIDs = Set(targets.map(\.id))
        let now = Date()

        for (tid, entry) in prefetchedAssets {
            if !targetIDs.contains(tid) || now.timeIntervalSince(entry.createdAt) >= prefetchTTL {
                prefetchedAssets.removeValue(forKey: tid)
            }
        }
        prunePreloadedItemsBehindCurrent()

        guard !targets.isEmpty else { return }

        let isConnected = NetworkMonitor.shared.isConnected
        let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
        let timeoutSeconds = prefetchResolveTimeout
        let initialConfirmedSnapshot = prefetchedAssets
        let initialPreloadedIDs = Set(preloadedItems.keys)

        activePrefetchTask?.cancel()
        activePrefetchTask = Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            var confirmedCount = 0
            var preloadedNetworkCount = initialPreloadedIDs.count

            for track in targets {
                if Task.isCancelled || confirmedCount >= self.maxConfirmedPrefetch { break }
                let stillSameGen = await MainActor.run { [weak self] () -> Bool in
                    self?.queueGeneration == generation
                }
                if !stillSameGen { return }

                // Offline check via FileManager / HLS bookmark
                if track.isAvailableOffline {
                    var offlineExists = false
                    if let rel = track.relativeAudioPath {
                        let url = StorageManager.shared.resolveAudioURL(relativePath: rel)
                        offlineExists = FileManager.default.fileExists(atPath: url.path)
                    } else if track.hlsBookmarkData != nil || track.hlsRelativePath != nil {
                        offlineExists = StorageManager.shared.resolveHLSAsset(
                            bookmarkData: track.hlsBookmarkData,
                            fallbackRelativePath: track.hlsRelativePath
                        ) != nil
                    }
                    if offlineExists {
                        confirmedCount += 1
                        continue
                    } else if !track.canStream {
                        await self.markTrackUnplayableInPrefetch(trackID: track.id, generation: generation)
                        continue
                    }
                }

                guard isConnected, track.canStream else { continue }

                // Reuse already-cached PlaybackAsset if still fresh, and pre-warm AVPlayerItem if needed
                if let existing = initialConfirmedSnapshot[track.id],
                   now.timeIntervalSince(existing.createdAt) < self.prefetchTTL {
                    confirmedCount += 1
                    if preloadedNetworkCount < self.maxPreloadedItems && !initialPreloadedIDs.contains(track.id) {
                        await self.warmAVPlayerItemFromCached(existing, trackID: track.id, streamTier: streamTier, generation: generation)
                        preloadedNetworkCount += 1
                    }
                    continue
                }

                let alreadyAttempted = await MainActor.run { [weak self] () -> Bool in
                    guard let self = self else { return true }
                    let now = Date()
                    if let lastAttempt = self.prefetchAttemptedIDs[track.id],
                       now.timeIntervalSince(lastAttempt) < self.prefetchAttemptRetryTTL {
                        return true
                    }
                    self.prefetchAttemptedIDs[track.id] = now
                    return false
                }
                if alreadyAttempted { continue }

                guard let provider = ProviderRegistry.shared.provider(for: track.sourceID) else { continue }

                var resolvedAsset: (asset: PlaybackAsset, badgeOverride: String?)?
                do {
                    let remoteURL = track.remoteURL.flatMap { URL(string: $0) }
                    let asset = try await withThrowingTaskGroup(of: PlaybackAsset.self) { group in
                        group.addTask {
                            try await provider.resolvePlaybackAsset(
                                trackID: track.remoteID,
                                remoteURL: remoteURL,
                                preferredQuality: streamTier
                            )
                        }
                        group.addTask {
                            try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                            throw PrefetchTimeoutError.timedOut
                        }
                        guard let first = try await group.next() else {
                            throw PrefetchTimeoutError.timedOut
                        }
                        group.cancelAll()
                        return first
                    }
                    resolvedAsset = (asset, nil)
                } catch is CancellationError {
                    return
                } catch {
                    // SoundCloud-only reupload fallback (up to 2 SC alternatives). NEVER invoke YouTube fallback here.
                    if track.sourceID == "soundcloud" {
                        let scAlts = await SoundCloudTrackMatcher.shared.findBestPlayableAlternatives(
                            title: track.title,
                            artist: track.artist,
                            durationSec: track.duration,
                            excludingRemoteID: track.remoteID
                        )
                        for alt in scAlts.prefix(2) {
                            if Task.isCancelled { return }
                            if let altAsset = try? await withThrowingTaskGroup(of: PlaybackAsset.self, body: { group in
                                group.addTask {
                                    try await ProviderRegistry.shared.soundCloud.resolvePlaybackAsset(
                                        trackID: alt.remoteID,
                                        remoteURL: alt.remoteURL,
                                        preferredQuality: streamTier
                                    )
                                }
                                group.addTask {
                                    try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                                    throw PrefetchTimeoutError.timedOut
                                }
                                guard let first = try await group.next() else {
                                    throw PrefetchTimeoutError.timedOut
                                }
                                group.cancelAll()
                                return first
                            }) {
                                resolvedAsset = (altAsset, "SC")
                                break
                            }
                        }
                    }
                }

                if Task.isCancelled { return }

                guard let finalResolved = resolvedAsset else {
                    await self.markTrackUnplayableInPrefetch(trackID: track.id, generation: generation)
                    continue
                }

                confirmedCount += 1
                let kbpsSuffix = finalResolved.asset.bitrateKbps.map { " \($0)k" } ?? ""
                let badgeSource = finalResolved.badgeOverride ?? track.sourceBadge
                let badge: String
                switch finalResolved.asset.kind {
                case .remoteDirect(_, _, let fmt):
                    badge = "Поток • \(badgeSource) \(fmt)\(kbpsSuffix)"
                case .remoteHLS:
                    badge = "Поток • \(badgeSource) HLS\(kbpsSuffix)"
                case .localFile:
                    badge = "Офлайн"
                case .localHLSBookmark:
                    badge = "Офлайн • HLS"
                }

                var resolvedBookmarkURL: URL?
                if case .localHLSBookmark(let data) = finalResolved.asset.kind {
                    resolvedBookmarkURL = StorageManager.shared.resolveHLSBookmark(data)?.url
                }

                let cached = CachedResolvedAsset(
                    trackID: track.id,
                    asset: finalResolved.asset,
                    badge: badge,
                    createdAt: Date(),
                    resolvedHLSURL: resolvedBookmarkURL
                )

                var warmedAsset: AVURLAsset?
                if preloadedNetworkCount < self.maxPreloadedItems {
                    switch finalResolved.asset.kind {
                    case .remoteDirect(let url, let headers, _), .remoteHLS(let url, let headers, _):
                        let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        _ = try? await avAsset.load(.isPlayable, .duration)
                        warmedAsset = avAsset
                    default:
                        break
                    }
                }

                if Task.isCancelled { return }
                let assetToPreload = warmedAsset
                let didPreload: Bool = await MainActor.run { [weak self] in
                    guard let self = self, self.queueGeneration == generation else { return false }
                    self.prefetchedAssets[track.id] = cached
                    if let avAsset = assetToPreload,
                       self.preloadedItems.count < self.maxPreloadedItems,
                       self.preloadedItems[track.id] == nil {
                        let item = AVPlayerItem(asset: avAsset)
                        item.preferredForwardBufferDuration = 8.0
                        item.preferredPeakBitRate = streamTier.preferredPeakBitRate
                        self.preloadedItems[track.id] = item
                        self.preloadedBadges[track.id] = badge
                        return true
                    }
                    return false
                }
                if didPreload {
                    preloadedNetworkCount += 1
                }
            }

            await MainActor.run { [weak self] in
                self?.activePrefetchTask = nil
            }
        }
    }

    nonisolated private func warmAVPlayerItemFromCached(
        _ cached: CachedResolvedAsset,
        trackID: String,
        streamTier: AudioQualityTier,
        generation: UUID
    ) async {
        let avAsset: AVURLAsset
        switch cached.asset.kind {
        case .remoteDirect(let url, let headers, _), .remoteHLS(let url, let headers, _):
            avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        default:
            return
        }
        _ = try? await avAsset.load(.isPlayable, .duration)
        if Task.isCancelled { return }
        await MainActor.run { [weak self] in
            guard let self = self,
                  self.queueGeneration == generation,
                  self.preloadedItems.count < self.maxPreloadedItems,
                  self.preloadedItems[trackID] == nil else { return }
            let item = AVPlayerItem(asset: avAsset)
            item.preferredForwardBufferDuration = 8.0
            item.preferredPeakBitRate = streamTier.preferredPeakBitRate
            self.preloadedItems[trackID] = item
            self.preloadedBadges[trackID] = cached.badge
        }
    }

    nonisolated private func markTrackUnplayableInPrefetch(trackID: String, generation: UUID) async {
        await MainActor.run { [weak self] in
            guard let self = self, self.queueGeneration == generation else { return }
            self.unplayableTrackIDs.insert(trackID)
            if self.discoveredTrackIDs.contains(trackID) {
                var idx = self.queueItems.count - 1
                while idx > self.currentIndex {
                    if self.queueItems[idx].track.id == trackID {
                        self.queueItems.remove(at: idx)
                    }
                    idx -= 1
                }
                self.originalQueue.removeAll { $0.track.id == trackID }
                self.persistQueueState()
            }
        }
    }

    private func makePlayerItem(from cached: CachedResolvedAsset, preferredPeakBitRate: Double) -> AVPlayerItem? {
        let avAsset: AVURLAsset
        switch cached.asset.kind {
        case .remoteDirect(let url, let headers, _), .remoteHLS(let url, let headers, _):
            avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        case .localFile(let url):
            avAsset = AVURLAsset(url: url)
        case .localHLSBookmark:
            guard let resolvedURL = cached.resolvedHLSURL else { return nil }
            avAsset = AVURLAsset(url: resolvedURL)
        }
        let item = AVPlayerItem(asset: avAsset)
        item.preferredForwardBufferDuration = 15.0
        item.preferredPeakBitRate = preferredPeakBitRate
        return item
    }

    private func warmNextTrackItemIfNeeded() {
        guard repeatMode != .one,
              NetworkMonitor.shared.isConnected,
              let nextIdx = resolveNextTrackIndex(),
              queueItems.indices.contains(nextIdx) else { return }
        let nextTrack = queueItems[nextIdx].track
        guard !nextTrack.isAvailableOffline, nextTrack.canStream else { return }
        if preloadedItems[nextTrack.id] != nil { return }
        if warmedNextItem?.trackID == nextTrack.id { return }
        guard warmingTask == nil else { return }

        let generation = queueGeneration
        let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)

        if let cached = prefetchedAssets[nextTrack.id], Date().timeIntervalSince(cached.createdAt) < prefetchTTL {
            if let item = makePlayerItem(from: cached, preferredPeakBitRate: streamTier.preferredPeakBitRate) {
                warmedNextItem = WarmedNextEntry(trackID: nextTrack.id, item: item, badge: cached.badge, createdAt: Date())
            }
            return
        }

        let now = Date()
        if let lastAttempt = prefetchAttemptedIDs[nextTrack.id],
           now.timeIntervalSince(lastAttempt) < prefetchAttemptRetryTTL {
            return
        }
        guard let provider = ProviderRegistry.shared.provider(for: nextTrack.sourceID) else { return }
        prefetchAttemptedIDs[nextTrack.id] = now

        let timeoutSeconds = prefetchResolveTimeout
        warmingTask = Task.detached(priority: .utility) { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.warmingTask = nil
                }
            }
            do {
                let remoteURL = nextTrack.remoteURL.flatMap { URL(string: $0) }
                let asset = try await withThrowingTaskGroup(of: PlaybackAsset.self) { group in
                    group.addTask {
                        try await provider.resolvePlaybackAsset(
                            trackID: nextTrack.remoteID,
                            remoteURL: remoteURL,
                            preferredQuality: streamTier
                        )
                    }
                    group.addTask {
                        try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                        throw PrefetchTimeoutError.timedOut
                    }
                    guard let first = try await group.next() else {
                        throw PrefetchTimeoutError.timedOut
                    }
                    group.cancelAll()
                    return first
                }
                if Task.isCancelled { return }
                let kbpsSuffix = asset.bitrateKbps.map { " \($0)k" } ?? ""
                let badge: String
                switch asset.kind {
                case .remoteDirect(_, _, let fmt): badge = "Поток • \(nextTrack.sourceBadge) \(fmt)\(kbpsSuffix)"
                case .remoteHLS: badge = "Поток • \(nextTrack.sourceBadge) HLS\(kbpsSuffix)"
                default: return
                }
                let cached = CachedResolvedAsset(trackID: nextTrack.id, asset: asset, badge: badge, createdAt: Date())
                await MainActor.run { [weak self] in
                    guard let self = self, self.queueGeneration == generation else { return }
                    self.prefetchedAssets[nextTrack.id] = cached
                    if let item = self.makePlayerItem(from: cached, preferredPeakBitRate: streamTier.preferredPeakBitRate) {
                        self.warmedNextItem = WarmedNextEntry(trackID: nextTrack.id, item: item, badge: badge, createdAt: Date())
                    }
                }
            } catch {
                // Ignore warming errors silently
            }
        }
    }

    // MARK: - Loading Current Track

    private func loadAndPlayCurrent(autoPlay: Bool = true, forceStream: Bool = false) {
        loadTask?.cancel()
        streamReadyTimeoutTask?.cancel()
        streamReadyTimeoutTask = nil
        prefetchDelayTask?.cancel()
        activePrefetchTask?.cancel()
        activePrefetchTask = nil
        warmingTask?.cancel()
        warmingTask = nil
        avFadeTask?.cancel()
        clearItemObservers()
        lastError = nil

        guard queueItems.indices.contains(currentIndex) else { return }
        let queuedTrack = queueItems[currentIndex].track
        let generation = queueGeneration
        let loadToken = UUID()
        activeLoadToken = loadToken

        progressStore.setExact(currentTime: pendingRestoreTime ?? 0, duration: queuedTrack.duration)
        refreshCurrentArtwork(for: queuedTrack)
        startTelemetry(for: queuedTrack.id)
        resetWatchdogState()
        prunePreloadedItemsBehindCurrent()

        let wantsEffects = effectsEngine.config.isEffectActive
        if !forceStream,
           !wantsEffects,
           queuedTrack.relativeAudioPath == nil,
           let preloaded = preloadedItems.removeValue(forKey: queuedTrack.id),
           preloaded.status != .failed {
            let badge = preloadedBadges.removeValue(forKey: queuedTrack.id)
                ?? prefetchedAssets.removeValue(forKey: queuedTrack.id)?.badge
                ?? "Поток • \(queuedTrack.sourceBadge)"
            prefetchedAssets.removeValue(forKey: queuedTrack.id)
            effectsEngine.stop()
            isUsingEffectsEngine = false
            currentLoadIsOffline = false
            playbackBadge = badge
            endResolveBackgroundTask()
            attachAndPlay(item: preloaded, track: queuedTrack, autoPlay: autoPlay)
            schedulePrefetchAfterStart()
            return
        }

        if !forceStream,
           !wantsEffects,
           queuedTrack.relativeAudioPath == nil,
           let warmed = takeWarmedNextItem(for: queuedTrack.id) {
            effectsEngine.stop()
            isUsingEffectsEngine = false
            currentLoadIsOffline = false
            playbackBadge = warmed.badge
            endResolveBackgroundTask()
            attachAndPlay(item: warmed.item, track: queuedTrack, autoPlay: autoPlay)
            schedulePrefetchAfterStart()
            return
        }

        let effectsActive = wantsEffects
        loadTask = Task.detached(priority: .utility) { [weak self] in
            let freshTrack = forceStream ? queuedTrack : (DatabaseManager.shared.fetchTrack(id: queuedTrack.id) ?? queuedTrack)
            var resolvedLocalFileURL: URL?
            var resolvedAudioFile: AVAudioFile?
            var resolvedCanUseEffects = false
            var resolvedHLSURL: URL?
            var preparedTapMix: AVMutableAudioMix?

            if !forceStream {
                if let relAudio = freshTrack.relativeAudioPath {
                    let fileURL = StorageManager.shared.resolveAudioURL(relativePath: relAudio)
                    if FileManager.default.fileExists(atPath: fileURL.path) {
                        resolvedLocalFileURL = fileURL
                        if effectsActive {
                            resolvedAudioFile = try? AVAudioFile(forReading: fileURL)
                            resolvedCanUseEffects = (resolvedAudioFile != nil)
                        }
                        if !resolvedCanUseEffects {
                            preparedTapMix = await AudioTapProcessor.buildAudioMix(for: AVURLAsset(url: fileURL))
                        }
                    }
                }
                if resolvedLocalFileURL == nil,
                   (freshTrack.hlsBookmarkData != nil || freshTrack.hlsRelativePath != nil),
                   let resolved = StorageManager.shared.resolveHLSAsset(
                       bookmarkData: freshTrack.hlsBookmarkData,
                       fallbackRelativePath: freshTrack.hlsRelativePath
                   ) {
                    resolvedHLSURL = resolved.url
                    preparedTapMix = await AudioTapProcessor.buildAudioMix(for: AVURLAsset(url: resolved.url))
                    if resolved.refreshedBookmark != nil || (freshTrack.hlsRelativePath == nil && resolved.relativePath != nil) {
                        DatabaseManager.shared.updateDownloadState(
                            trackID: freshTrack.id,
                            state: .downloaded,
                            hlsBookmarkData: resolved.refreshedBookmark,
                            hlsRelativePath: resolved.relativePath
                        )
                    }
                }
            }

            if Task.isCancelled { return }
            let finalPreparedMix = preparedTapMix
            let finalAudioFile = resolvedAudioFile
            await MainActor.run { [weak self] in
                guard let self = self,
                      self.queueGeneration == generation,
                      self.activeLoadToken == loadToken,
                      self.queueItems.indices.contains(self.currentIndex),
                      self.queueItems[self.currentIndex].track.id == freshTrack.id else {
                    if let self = self, self.activeLoadToken == loadToken {
                        self.endResolveBackgroundTask()
                    }
                    return
                }

                if self.queueItems[self.currentIndex].track != freshTrack {
                    self.queueItems[self.currentIndex].track = freshTrack
                }
                self.continueLoadingResolvedTrack(
                    freshTrack,
                    autoPlay: autoPlay,
                    localFileURL: resolvedLocalFileURL,
                    audioFile: finalAudioFile,
                    canUseEffectsEngine: resolvedCanUseEffects,
                    hlsURL: resolvedHLSURL,
                    preparedMix: finalPreparedMix,
                    generation: generation,
                    loadToken: loadToken
                )
            }
        }
    }

    private func continueLoadingResolvedTrack(
        _ track: Track,
        autoPlay: Bool,
        localFileURL: URL?,
        audioFile: AVAudioFile? = nil,
        canUseEffectsEngine: Bool,
        hlsURL: URL?,
        preparedMix: AVMutableAudioMix? = nil,
        generation: UUID,
        loadToken: UUID
    ) {
        // 1. Local file (pass directly to AVPlayer without decoding check; or AudioEffectsEngine when EQ active)
        if let fileURL = localFileURL {
            currentLoadIsOffline = true
            let fmt = track.format.isEmpty ? fileURL.pathExtension.uppercased() : track.format
            if canUseEffectsEngine {
                activePlayer.pause()
                activePlayer.replaceCurrentItem(with: nil)
                isUsingEffectsEngine = true
                playbackBadge = "Офлайн • \(fmt) • EQ"
                do {
                    if autoPlay { activateAudioSession() }
                    let startAt = pendingRestoreTime ?? 0
                    pendingRestoreTime = nil
                    updateSoundCheckParameters(for: track, isStream: false)
                    if let audioFile {
                        try effectsEngine.loadAndPlay(file: audioFile, url: fileURL, startTime: startAt, autoPlay: autoPlay, fadeInDuration: autoPlay ? 0.2 : 0)
                    } else {
                        try effectsEngine.loadAndPlay(url: fileURL, startTime: startAt, autoPlay: autoPlay, fadeInDuration: autoPlay ? 0.2 : 0)
                    }
                    scheduleLazyLoudnessAnalysisIfNeeded(for: track)
                    let dur = effectsEngine.duration > 0 ? effectsEngine.duration : track.duration
                    progressStore.setExact(currentTime: startAt, duration: dur)
                    isPlaying = autoPlay
                    if autoPlay {
                        startWatchdogIfNeeded()
                        startEngineTimeTaskIfNeeded()
                    } else {
                        stopWatchdog()
                        stopEngineTimeTask()
                    }
                    isLoadingStream = false
                    endResolveBackgroundTask()
                    if autoPlay { endTransitionBackgroundTask() }
                    updateNowPlayingInfo()
                    schedulePrefetchAfterStart()
                    return
                } catch {
                    isUsingEffectsEngine = false
                }
            }

            effectsEngine.stop()
            isUsingEffectsEngine = false
            playbackBadge = "Офлайн • \(fmt)"
            let item = AVPlayerItem(asset: AVURLAsset(url: fileURL))
            item.preferredForwardBufferDuration = 15.0
            if let preparedMix { item.audioMix = preparedMix }
            endResolveBackgroundTask()
            attachAndPlay(item: item, track: track, autoPlay: autoPlay)
            schedulePrefetchAfterStart()
            return
        }

        effectsEngine.stop()
        isUsingEffectsEngine = false

        // 2. Offline HLS
        if let hlsURL {
            currentLoadIsOffline = true
            playbackBadge = track.format.isEmpty ? "Офлайн • HLS" : "Офлайн • \(track.format)"
            let item = AVPlayerItem(asset: AVURLAsset(url: hlsURL))
            item.preferredForwardBufferDuration = 15.0
            if let preparedMix { item.audioMix = preparedMix }
            endResolveBackgroundTask()
            attachAndPlay(item: item, track: track, autoPlay: autoPlay)
            schedulePrefetchAfterStart()
            return
        }

        currentLoadIsOffline = false

        // 3. Cached resolved PlaybackAsset (from 3-track prefetch)
        if let cachedAsset = validCachedAsset(for: track.id) {
            let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
            if let item = makePlayerItem(from: cachedAsset, preferredPeakBitRate: streamTier.preferredPeakBitRate) {
                playbackBadge = cachedAsset.badge
                endResolveBackgroundTask()
                attachAndPlay(item: item, track: track, autoPlay: autoPlay)
                schedulePrefetchAfterStart()
                return
            }
        }

        guard track.canStream else {
            lastError = "Локальный файл отсутствует на устройстве"
            isPlaying = false
            stopWatchdog()
            stopEngineTimeTask()
            endResolveBackgroundTask()
            endTransitionBackgroundTask()
            return
        }

        guard NetworkQualityMonitor.shared.mode == .online else {
            lastError = NetworkQualityMonitor.shared.isEDGEOr2G
                ? "EDGE / 2G — включаем офлайн-режим"
                : "Нет интернета и трек не скачан офлайн"
            isPlaying = false
            stopWatchdog()
            stopEngineTimeTask()
            endResolveBackgroundTask()
            endTransitionBackgroundTask()
            if autoPlay && (activeWaveMode == .myWave || isAutoplayEnabled) {
                switchMyWaveToOfflineFallback(showToast: true)
            } else if autoPlay, let nextOffline = findNextOfflineIndex(after: currentIndex) {
                currentIndex = nextOffline
                loadAndPlayCurrent(autoPlay: true)
            }
            return
        }

        guard let provider = ProviderRegistry.shared.provider(for: track.sourceID) else {
            lastError = "Провайдер \(track.sourceID) не найден"
            endResolveBackgroundTask()
            endTransitionBackgroundTask()
            return
        }

        if !autoPlay {
            playbackBadge = "Готово"
            activePlayer.replaceCurrentItem(with: nil)
            endResolveBackgroundTask()
            endTransitionBackgroundTask()
            updateNowPlayingInfo()
            return
        }

        resolveAndAttachOnlineTrack(track, provider: provider, timeoutSeconds: nil, generation: generation, loadToken: loadToken)
    }

    private func resolveAndAttachOnlineTrack(
        _ track: Track,
        provider: any RemoteMediaProvider,
        timeoutSeconds: TimeInterval?,
        generation: UUID,
        loadToken: UUID
    ) {
        isLoadingStream = true
        playbackBadge = "Загрузка потока..."
        updateNowPlayingInfo()
        beginResolveBackgroundTask()
        startStreamReadyTimeoutIfNeeded(generation: generation, loadToken: loadToken)

        let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
        let remoteURL = track.remoteURL.flatMap { URL(string: $0) }

        loadTask = Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            do {
                let (playbackAsset, fallbackBadgeOverride): (PlaybackAsset, String?) = try await {
                    do {
                        let resolved: PlaybackAsset
                        if let timeout = timeoutSeconds {
                            resolved = try await self.withTimeout(seconds: timeout) {
                                try await provider.resolvePlaybackAsset(trackID: track.remoteID, remoteURL: remoteURL, preferredQuality: streamTier)
                            }
                        } else {
                            resolved = try await provider.resolvePlaybackAsset(trackID: track.remoteID, remoteURL: remoteURL, preferredQuality: streamTier)
                        }
                        return (resolved, nil)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let err {
                        if track.sourceID == "youtube" {
                            let sc: PlaybackAsset?
                            if let timeout = timeoutSeconds {
                                sc = try await self.withTimeout(seconds: timeout) {
                                    await ProviderRegistry.shared.resolveSoundCloudFallbackAsset(for: track, preferredQuality: streamTier)
                                }
                            } else {
                                sc = await ProviderRegistry.shared.resolveSoundCloudFallbackAsset(for: track, preferredQuality: streamTier)
                            }
                            if let sc {
                                return (sc, "SoundCloud")
                            }
                        } else if track.sourceID == "soundcloud" {
                            let alt: (asset: PlaybackAsset, sourceLabel: String)?
                            if let timeout = timeoutSeconds {
                                alt = try await self.withTimeout(seconds: timeout) {
                                    await ProviderRegistry.shared.resolveAlternativePlaybackAsset(for: track, preferredQuality: streamTier)
                                }
                            } else {
                                alt = await ProviderRegistry.shared.resolveAlternativePlaybackAsset(for: track, preferredQuality: streamTier)
                            }
                            if let alt {
                                return (alt.asset, alt.sourceLabel)
                            }
                        }
                        throw err
                    }
                }()
                try Task.checkCancellation()

                var resolvedBookmarkURL: URL?
                if case .localHLSBookmark(let data) = playbackAsset.kind {
                    resolvedBookmarkURL = StorageManager.shared.resolveHLSBookmark(data)?.url
                }

                await MainActor.run { [weak self] in
                    guard let self = self,
                          self.queueGeneration == generation,
                          self.activeLoadToken == loadToken,
                          self.currentTrack?.id == track.id else {
                        if let self = self, self.activeLoadToken == loadToken {
                            self.endResolveBackgroundTask()
                        }
                        return
                    }
                    self.isLoadingStream = false
                    let kbpsSuffix = playbackAsset.bitrateKbps.map { " \($0)k" } ?? ""
                    let badgeSource = fallbackBadgeOverride ?? track.sourceBadge
                    let peak = streamTier.preferredPeakBitRate
                    switch playbackAsset.kind {
                    case .remoteDirect(let url, let headers, let fmt):
                        self.playbackBadge = "Поток • \(badgeSource) \(fmt)\(kbpsSuffix)"
                        let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                        self.schedulePrefetchAfterStart()
                    case .remoteHLS(let url, let headers, _):
                        self.playbackBadge = "Поток • \(badgeSource) HLS\(kbpsSuffix)"
                        let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                        self.schedulePrefetchAfterStart()
                    case .localFile(let url):
                        self.playbackBadge = "Офлайн"
                        self.endResolveBackgroundTask()
                        self.attachAndPlay(asset: AVURLAsset(url: url), track: track, autoPlay: true)
                    case .localHLSBookmark:
                        if let resolvedURL = resolvedBookmarkURL {
                            self.playbackBadge = "Офлайн • HLS"
                            self.endResolveBackgroundTask()
                            self.attachAndPlay(asset: AVURLAsset(url: resolvedURL), track: track, autoPlay: true)
                        } else {
                            self.endResolveBackgroundTask()
                            self.endTransitionBackgroundTask()
                        }
                    }
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self = self, self.activeLoadToken == loadToken else { return }
                    self.endResolveBackgroundTask()
                }
                return
            } catch {
                await MainActor.run { [weak self] in
                    guard let self = self,
                          self.queueGeneration == generation,
                          self.activeLoadToken == loadToken else {
                        if let self = self, self.activeLoadToken == loadToken {
                            self.endResolveBackgroundTask()
                        }
                        return
                    }
                    self.isLoadingStream = false
                    if self.activeWaveMode == .myWave && self.isNetworkFailureError(error) {
                        NetworkQualityMonitor.shared.reportStreamingTimeoutOrFailure(durationSeconds: 90)
                        self.switchMyWaveToOfflineFallback(showToast: true)
                        return
                    }
                    if timeoutSeconds != nil {
                        self.endResolveBackgroundTask()
                        self.jumpToNearestOfflineOrNext()
                    } else {
                        self.handlePlaybackFailure(message: error.localizedDescription)
                    }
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

    private func beginTransitionBackgroundTaskIfNeeded(for trackID: String) {
        guard transitionBgTaskTrackID != trackID, transitionBgTaskID == .invalid else { return }
        transitionBgTaskTrackID = trackID
        transitionBgTaskID = UIApplication.shared.beginBackgroundTask(withName: "TrackTransition") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endTransitionBackgroundTask()
            }
        }
    }

    private func endTransitionBackgroundTask() {
        transitionBgTaskTrackID = nil
        guard transitionBgTaskID != .invalid else { return }
        let idToEnd = transitionBgTaskID
        transitionBgTaskID = .invalid
        UIApplication.shared.endBackgroundTask(idToEnd)
    }

    // MARK: - Ultra-Lightweight Watchdog (2s interval, in-memory time comparison)

    private func observeNetworkQualityChanges() {
        networkQualityCancellable = NetworkQualityMonitor.shared.$mode
            .dropFirst()
            .sink { [weak self] newMode in
                guard let self else { return }
                if newMode == .offlineOnly {
                    self.waveEnrichTask?.cancel()
                    self.smartShuffleTask?.cancel()
                    self.sessionAdaptTask?.cancel()
                    self.prefetchDelayTask?.cancel()
                    self.activePrefetchTask?.cancel()
                    self.warmingTask?.cancel()

                    if self.activeWaveMode == .myWave,
                       !self.currentLoadIsOffline,
                       (self.isLoadingStream || self.stalledSince != nil || self.lastError != nil) {
                        self.switchMyWaveToOfflineFallback(showToast: true)
                    }
                } else if newMode == .online {
                    if self.activeWaveMode == .myWave && self.isPlaying && (self.queueItems.count - self.currentIndex) <= 3 {
                        self.refillEndlessWave(advanceOnFinish: false)
                    }
                }
            }
    }

    private func isNetworkFailureError(_ error: Error?) -> Bool {
        guard let nsErr = error as NSError?, nsErr.domain == NSURLErrorDomain else {
            return false
        }
        switch nsErr.code {
        case NSURLErrorTimedOut,
             NSURLErrorNotConnectedToInternet,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorCannotConnectToHost,
             NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorDataNotAllowed,
             NSURLErrorInternationalRoamingOff,
             NSURLErrorCallIsActive:
            return true
        default:
            return false
        }
    }

    private func startStreamReadyTimeoutIfNeeded(generation: UUID, loadToken: UUID) {
        streamReadyTimeoutTask?.cancel()
        streamReadyTimeoutTask = nil
        guard activeWaveMode == .myWave,
              !currentLoadIsOffline,
              NetworkQualityMonitor.shared.autoOfflineOnPoorNetwork else { return }

        var initialBufferedEnd: Double = 0
        if let first = activePlayer.currentItem?.loadedTimeRanges.first?.timeRangeValue {
            let end = first.start.seconds + first.duration.seconds
            if end.isFinite { initialBufferedEnd = end }
        }
        let baselineBufferedEnd = initialBufferedEnd

        streamReadyTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.queueGeneration == generation,
                      self.activeLoadToken == loadToken,
                      self.activeWaveMode == .myWave,
                      !self.currentLoadIsOffline else { return }
                let isReady = (self.activePlayer.currentItem?.status == .readyToPlay)
                    && (self.activePlayer.timeControlStatus == .playing)
                guard !isReady else { return }

                if let first = self.activePlayer.currentItem?.loadedTimeRanges.first?.timeRangeValue {
                    let bufferedEnd = first.start.seconds + first.duration.seconds
                    if bufferedEnd.isFinite && bufferedEnd > baselineBufferedEnd + 0.5 {
                        self.startStreamReadyTimeoutIfNeeded(generation: generation, loadToken: loadToken)
                        return
                    }
                }

                NetworkQualityMonitor.shared.reportStreamingTimeoutOrFailure(durationSeconds: 90)
                self.switchMyWaveToOfflineFallback(showToast: true)
            }
        }
    }

    private func switchMyWaveToOfflineFallback(showToast: Bool) {
        loadTask?.cancel()
        streamReadyTimeoutTask?.cancel()
        streamReadyTimeoutTask = nil
        waveEnrichTask?.cancel()
        isLoadingStream = false
        endResolveBackgroundTask()

        if showToast && Date().timeIntervalSince(lastOfflineToastAt) > 12.0 {
            lastOfflineToastAt = Date()
            onShowToast?("Нет сети / EDGE — играем офлайн-треки")
        }

        if let offlineIdx = findNextOfflineIndex(after: currentIndex) {
            consecutiveErrors = 0
            pendingRestoreTime = nil
            currentIndex = offlineIdx
            persistQueueState()
            loadAndPlayCurrent(autoPlay: true)
            return
        }

        let generation = queueGeneration
        let seed = currentTrack
        let recentIDs = Set(queueItems.suffix(25).map(\.track.id))
        let recentDedupKeys = Set(queueItems.suffix(35).map(\.track.dedupKey))
        let moreDiscovery = waveMoreDiscovery

        Task.detached(priority: .utility) { [weak self] in
            let allTracks = DatabaseManager.shared.fetchAllTracks()
            let verifiedOffline = allTracks.filter {
                $0.isAvailableOffline && StorageManager.shared.verifyAudioExistsOnDisk(for: $0)
            }
            guard !verifiedOffline.isEmpty else {
                await MainActor.run { [weak self] in
                    guard let self, self.queueGeneration == generation else { return }
                    self.isPlaying = false
                    self.lastError = "Нет сети и нет скачанных треков"
                    self.stopWatchdog()
                    self.stopEngineTimeTask()
                    self.endTransitionBackgroundTask()
                }
                return
            }

            let recommended = RecommendationEngine.shared.buildQueue(
                mode: .myWave,
                allTracks: verifiedOffline,
                seedTrack: seed,
                offlineOnly: true,
                limit: 30,
                moreDiscovery: moreDiscovery
            )
            let nonRecent = recommended.filter { !recentIDs.contains($0.id) && !recentDedupKeys.contains($0.dedupKey) }
            let picked = nonRecent.isEmpty ? (recommended.isEmpty ? verifiedOffline : recommended) : nonRecent

            await MainActor.run { [weak self] in
                guard let self, self.queueGeneration == generation else { return }
                let additions = picked.map { QueueItem(track: $0) }
                let startAt = self.queueItems.count
                self.queueItems.append(contentsOf: additions)
                self.originalQueue.append(contentsOf: additions)
                self.consecutiveErrors = 0
                self.pendingRestoreTime = nil
                self.currentIndex = startAt
                self.persistQueueState()
                self.loadAndPlayCurrent(autoPlay: true)
            }
        }
    }

    private func observeNetworkInterfaceChanges() {
        networkCancellable = NetworkMonitor.shared.$isWiFi
            .dropFirst()
            .sink { [weak self] newIsWiFi in
                guard let self = self else { return }
                if newIsWiFi != self.lastKnownIsWiFi {
                    self.lastKnownIsWiFi = newIsWiFi
                    if self.isPlaying && !self.currentLoadIsOffline {
                        self.networkInterfaceChangedAt = Date()
                    }
                }
            }
    }

    private func resetWatchdogState() {
        lastObservedTime = -1
        stalledSince = nil
        watchdogReconnectStartedAt = nil
        watchdogReconnectAttemptedKey = nil
        networkInterfaceChangedAt = nil
    }

    private func startWatchdogIfNeeded() {
        guard isPlaying, watchdogTask == nil else { return }
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    self?.runWatchdogTick()
                }
            }
        }
    }

    private func stopWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
    }

    private func runWatchdogTick() {
        guard isPlaying, let track = currentTrack else {
            lastObservedTime = -1
            stalledSince = nil
            watchdogReconnectStartedAt = nil
            return
        }

        // Near-end warming (12s) and background transition task (10s)
        if duration > 15.0 {
            let remaining = duration - currentTime
            if remaining > 0.5 && remaining <= 12.0 {
                warmNextTrackItemIfNeeded()
            }
            if remaining > 0.5 && remaining <= 10.0 {
                beginTransitionBackgroundTaskIfNeeded(for: track.id)
            }
        }

        if lastObservedTime < 0 {
            lastObservedTime = currentTime
            stalledSince = nil
            return
        }

        if abs(currentTime - lastObservedTime) > 0.15 {
            lastObservedTime = currentTime
            stalledSince = nil
            watchdogReconnectStartedAt = nil
            watchdogReconnectAttemptedKey = nil
            networkInterfaceChangedAt = nil
            return
        }

        let now = Date()
        if stalledSince == nil {
            stalledSince = now
        }
        let stallElapsed = now.timeIntervalSince(stalledSince!)

        if let reconnectStarted = watchdogReconnectStartedAt {
            if now.timeIntervalSince(reconnectStarted) >= 6.0 {
                watchdogReconnectStartedAt = nil
                stalledSince = nil
                jumpToNearestOfflineOrNext()
            }
            return
        }

        let recentInterfaceSwitch = !currentLoadIsOffline && (networkInterfaceChangedAt.map { now.timeIntervalSince($0) <= 15.0 } ?? false)
        let shouldReconnectForInterface = recentInterfaceSwitch && stallElapsed >= 2.0
        let shouldReconnectForStall = stallElapsed >= 8.0
        guard shouldReconnectForInterface || shouldReconnectForStall else { return }

        if !currentLoadIsOffline && !NetworkMonitor.shared.isConnected {
            stalledSince = nil
            jumpToNearestOfflineOrNext()
            return
        }

        let attemptKey = "\(queueGeneration.uuidString)::\(track.id)::\(currentIndex)"
        if watchdogReconnectAttemptedKey == attemptKey {
            stalledSince = nil
            jumpToNearestOfflineOrNext()
            return
        }

        watchdogReconnectAttemptedKey = attemptKey
        watchdogReconnectStartedAt = now
        networkInterfaceChangedAt = nil
        performFastWatchdogReconnect(for: track, resumeTime: currentTime)
    }

    private func performFastWatchdogReconnect(for track: Track, resumeTime: Double) {
        if currentLoadIsOffline {
            if isUsingEffectsEngine {
                effectsEngine.seek(to: resumeTime)
                effectsEngine.play(fadeDuration: 0)
            } else {
                let cm = CMTime(seconds: resumeTime, preferredTimescale: 600)
                activePlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.activePlayer.play()
                    }
                }
            }
            return
        }

        guard let provider = ProviderRegistry.shared.provider(for: track.sourceID) else {
            jumpToNearestOfflineOrNext()
            return
        }

        loadTask?.cancel()
        prefetchedAssets.removeValue(forKey: track.id)
        pendingRestoreTime = resumeTime
        let generation = queueGeneration
        let loadToken = UUID()
        activeLoadToken = loadToken
        resolveAndAttachOnlineTrack(track, provider: provider, timeoutSeconds: 7.0, generation: generation, loadToken: loadToken)
    }

    private func jumpToNearestOfflineOrNext() {
        guard !queueItems.isEmpty else { return }
        if let offlineIdx = findNextOfflineIndex(after: currentIndex) {
            consecutiveErrors = 0
            pendingRestoreTime = nil
            currentIndex = offlineIdx
            persistQueueState()
            loadAndPlayCurrent(autoPlay: true)
        } else if queueItems.count > 1 {
            nextTrack(userInitiated: false)
        } else {
            isLoadingStream = false
            endResolveBackgroundTask()
            endTransitionBackgroundTask()
            lastError = "Поток не отвечает"
        }
    }

    private func handlePlaybackFailure(message: String) {
        endResolveBackgroundTask()
        lastError = message
        isLoadingStream = false
        if playbackBadge == "Загрузка потока..." {
            playbackBadge = ""
        }
        if let cur = currentTrack {
            unplayableTrackIDs.insert(cur.id)
        }
        consecutiveErrors += 1

        if (!NetworkMonitor.shared.isConnected || consecutiveErrors >= 3) && consecutiveErrors <= 8 {
            if let offlineIdx = findNextOfflineIndex(after: currentIndex) {
                consecutiveErrors = 0
                pendingRestoreTime = nil
                currentIndex = offlineIdx
                persistQueueState()
                loadAndPlayCurrent(autoPlay: true)
                return
            }
        }

        if queueItems.count > 1 && NetworkMonitor.shared.isConnected && consecutiveErrors <= 8 {
            let generation = queueGeneration
            autoSkipTask?.cancel()
            autoSkipTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self = self, self.queueGeneration == generation else { return }
                    self.nextTrack(userInitiated: false)
                }
            }
        } else {
            isPlaying = false
            stopWatchdog()
            stopEngineTimeTask()
            endTransitionBackgroundTask()
        }
    }

    private func findNextOfflineIndex(after idx: Int) -> Int? {
        guard !queueItems.isEmpty else { return nil }
        for offset in 1..<queueItems.count {
            let candidateIdx = (idx + offset) % queueItems.count
            let candidate = queueItems[candidateIdx].track
            if candidate.isAvailableOffline {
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
            streamReadyTimeoutTask?.cancel()
            streamReadyTimeoutTask = nil
            isLoadingStream = false
            lastError = nil
            consecutiveErrors = 0
            watchdogReconnectStartedAt = nil
            endResolveBackgroundTask()
            endTransitionBackgroundTask()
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
        avFadeTask?.cancel()
        avFadeTask = nil
        fadeGeneration = UUID()
        stopEngineTimeTask()
        updateSoundCheckParameters(for: track, isStream: !currentLoadIsOffline)
        if currentLoadIsOffline {
            scheduleLazyLoudnessAnalysisIfNeeded(for: track)
        }
        AudioTapProcessor.attachTapIfSupported(to: item)
        let rate = currentEffectiveAVPlayerRate()
        item.audioTimePitchAlgorithm = abs(rate - 1.0) > 0.01 ? .varispeed : .timeDomain
        attachItemObservers(to: item)

        inactivePlayer.pause()
        inactivePlayer.replaceCurrentItem(with: nil)
        activePlayer.volume = currentTrackSoundCheckLinear
        activePlayer.replaceCurrentItem(with: item)

        if autoPlay {
            play()
            startStreamReadyTimeoutIfNeeded(generation: queueGeneration, loadToken: activeLoadToken)
        } else {
            activePlayer.pause()
            isPlaying = false
            stopWatchdog()
            endTransitionBackgroundTask()
            updateNowPlayingInfo()
        }
    }

    private func attachItemObservers(to item: AVPlayerItem) {
        clearItemObservers()
        itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            let st = observedItem.status
            let itemErr = observedItem.error
            Task { @MainActor [weak self] in
                guard let self = self,
                      !self.isUsingEffectsEngine,
                      self.activePlayer.currentItem === observedItem else { return }
                if st == .failed {
                    self.streamReadyTimeoutTask?.cancel()
                    self.streamReadyTimeoutTask = nil
                    self.isLoadingStream = false
                    if self.recoverFromBrokenOfflineTrackIfNeeded() {
                        return
                    }
                    if self.activeWaveMode == .myWave && !self.currentLoadIsOffline && self.isNetworkFailureError(itemErr) {
                        NetworkQualityMonitor.shared.reportStreamingTimeoutOrFailure(durationSeconds: 90)
                        self.switchMyWaveToOfflineFallback(showToast: true)
                        return
                    }
                    if !self.trySoundCloudFallbackAfterItemFailure(failedError: itemErr) {
                        self.handlePlaybackFailure(message: self.humanReadableItemError(itemErr, fallback: "Не удалось загрузить аудиопоток"))
                    }
                } else if st == .readyToPlay {
                    self.streamReadyTimeoutTask?.cancel()
                    self.streamReadyTimeoutTask = nil
                    self.lastError = nil
                    if let restoreSec = self.pendingRestoreTime {
                        self.pendingRestoreTime = nil
                        if restoreSec > 0.5 {
                            self.seek(to: restoreSec)
                        }
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor [weak self] in
                guard let self = self,
                      let item = item,
                      !self.isUsingEffectsEngine,
                      !self.isCrossfading,
                      self.activePlayer.currentItem === item else { return }
                self.consecutiveErrors = 0
                self.nextTrack(userInitiated: false)
            }
        }

        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak item] notif in
            let err = notif.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor [weak self] in
                guard let self = self,
                      let item = item,
                      !self.isUsingEffectsEngine,
                      self.activePlayer.currentItem === item else { return }
                if self.recoverFromBrokenOfflineTrackIfNeeded() {
                    return
                }
                if !self.trySoundCloudFallbackAfterItemFailure(failedError: err) {
                    self.handlePlaybackFailure(message: self.humanReadableItemError(err, fallback: "Ошибка воспроизведения"))
                }
            }
        }
    }

    private func recoverFromBrokenOfflineTrackIfNeeded() -> Bool {
        guard currentLoadIsOffline, let track = currentTrack else { return false }
        currentLoadIsOffline = false

        let key = "\(queueGeneration.uuidString)::\(track.id)"
        guard !brokenOfflineRecoveredKeys.contains(key) else { return false }
        brokenOfflineRecoveredKeys.insert(key)

        var cleanedTrack = track
        cleanedTrack.relativeAudioPath = nil
        cleanedTrack.hlsBookmarkData = nil
        cleanedTrack.hlsRelativePath = nil
        cleanedTrack.downloadState = .notDownloaded
        cleanedTrack.fileSize = 0
        queueItems[currentIndex].track = cleanedTrack
        for idx in originalQueue.indices where originalQueue[idx].track.id == track.id {
            originalQueue[idx].track = cleanedTrack
        }

        let trackToDelete = track
        Task.detached(priority: .utility) { [weak self] in
            StorageManager.shared.deleteAudio(for: trackToDelete)
            DatabaseManager.shared.updateDownloadState(trackID: trackToDelete.id, state: .notDownloaded, clearMediaPaths: true)
            await MainActor.run { [weak self] in
                self?.onLibraryDiscoveredTracks?()
            }
        }

        if cleanedTrack.canStream && NetworkMonitor.shared.isConnected {
            loadAndPlayCurrent(autoPlay: true, forceStream: true)
            return true
        } else {
            if queueItems.count > 1 {
                nextTrack(userInitiated: false)
            } else {
                handlePlaybackFailure(message: "Повреждённый локальный файл")
            }
            return true
        }
    }

    private func humanReadableItemError(_ error: Error?, fallback: String) -> String {
        guard let error = error else { return fallback }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorUnsupportedURL {
            return "Поток не поддерживается iOS (DRM)"
        }
        return error.localizedDescription
    }

    private func trySoundCloudFallbackAfterItemFailure(failedError: Error? = nil) -> Bool {
        guard let track = currentTrack, NetworkMonitor.shared.isConnected else {
            return false
        }

        let streamTier = ProviderRegistry.shared.audioQualitySettings.effectiveStreamingTier(isWiFi: NetworkMonitor.shared.isWiFi)
        let gen = queueGeneration

        if track.sourceID == "soundcloud" {
            let nonHLSKey = "\(queueGeneration.uuidString)::\(track.id)::sc_nonhls"
            let altKey = "\(queueGeneration.uuidString)::\(track.id)::sc_alt"
            let canTrySameTrackMP3 = playbackBadge.contains("HLS") && !scFallbackStreamAttemptedKeys.contains(nonHLSKey)
            let canTryAlternate = !scFallbackStreamAttemptedKeys.contains(altKey)
            guard canTrySameTrackMP3 || canTryAlternate else { return false }

            if canTrySameTrackMP3 {
                scFallbackStreamAttemptedKeys.insert(nonHLSKey)
            } else {
                scFallbackStreamAttemptedKeys.insert(altKey)
            }

            isLoadingStream = true
            playbackBadge = "Подбор рабочего потока..."

            loadTask?.cancel()
            loadTask = Task.detached(priority: .utility) { [weak self] in
                var resolved: (asset: PlaybackAsset, label: String)?
                var didTryAlternate = false
                if canTrySameTrackMP3 {
                    if let direct = await ProviderRegistry.shared.soundCloud.resolveFallbackNonHLSAACAsset(
                        trackID: track.remoteID,
                        preferredQuality: streamTier
                    ) {
                        resolved = (direct, "SC")
                    } else if canTryAlternate {
                        didTryAlternate = true
                        if let alt = await ProviderRegistry.shared.resolveAlternativePlaybackAsset(
                            for: track,
                            preferredQuality: streamTier
                        ) {
                            resolved = (alt.asset, alt.sourceLabel)
                        }
                    }
                } else if canTryAlternate {
                    didTryAlternate = true
                    if let alt = await ProviderRegistry.shared.resolveAlternativePlaybackAsset(
                        for: track,
                        preferredQuality: streamTier
                    ) {
                        resolved = (alt.asset, alt.sourceLabel)
                    }
                }

                let triedAlternateNow = didTryAlternate
                let finalResolved = resolved
                await MainActor.run { [weak self] in
                    guard let self = self, self.queueGeneration == gen, self.currentTrack?.id == track.id else { return }
                    if triedAlternateNow {
                        self.scFallbackStreamAttemptedKeys.insert(altKey)
                    }
                    self.isLoadingStream = false
                    guard let finalResolved else {
                        self.handlePlaybackFailure(
                            message: self.humanReadableItemError(failedError, fallback: "Поток SoundCloud недоступен")
                        )
                        return
                    }
                    let kbpsSuffix = finalResolved.asset.bitrateKbps.map { " \($0)k" } ?? ""
                    let peak = streamTier.preferredPeakBitRate
                    switch finalResolved.asset.kind {
                    case .remoteDirect(let url, let headers, let fmt):
                        self.playbackBadge = "Поток • \(finalResolved.label) \(fmt)\(kbpsSuffix)"
                        let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                        self.schedulePrefetchAfterStart()
                    case .remoteHLS(let url, let headers, _):
                        self.playbackBadge = "Поток • \(finalResolved.label) HLS\(kbpsSuffix)"
                        let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                        self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                        self.schedulePrefetchAfterStart()
                    default:
                        self.handlePlaybackFailure(message: "Ошибка потока")
                    }
                }
            }
            return true
        }

        guard track.sourceID == "youtube" else {
            return false
        }
        let attemptKey = "\(queueGeneration.uuidString)::\(track.id)"
        guard !scFallbackStreamAttemptedKeys.contains(attemptKey) else { return false }
        scFallbackStreamAttemptedKeys.insert(attemptKey)

        isLoadingStream = true
        playbackBadge = "Переключение на SoundCloud..."

        loadTask?.cancel()
        loadTask = Task.detached(priority: .utility) { [weak self] in
            let sc = await ProviderRegistry.shared.resolveSoundCloudFallbackAsset(for: track, preferredQuality: streamTier)
            await MainActor.run { [weak self] in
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
                    self.schedulePrefetchAfterStart()
                case .remoteHLS(let url, let headers, _):
                    self.playbackBadge = "Поток • SoundCloud HLS\(kbpsSuffix)"
                    let avAsset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                    self.attachAndPlay(asset: avAsset, track: track, autoPlay: true, preferredPeakBitRate: peak)
                    self.schedulePrefetchAfterStart()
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
        let startedAt = trackStartedAt
        let listened = accumulatedListenTime
        let skipped = wasSkipped && ratio < 0.75
        activeTelemetryTrackID = nil
        accumulatedListenTime = 0

        Task.detached(priority: .utility) { [weak self] in
            DatabaseManager.shared.recordListeningEvent(
                trackID: tid,
                startedAt: startedAt,
                listenedDuration: listened,
                completionRatio: ratio,
                wasSkipped: skipped
            )
            await MainActor.run { [weak self] in
                self?.onHistoryUpdated?()
            }
        }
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
        if let cached = cachedNowPlayingArtwork, cached.trackID == track.id {
            info[MPMediaItemPropertyArtwork] = cached.artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - Full Queue & Position Persistence

    private func persistQueueState() {
        persistQueueTask?.cancel()
        persistQueueTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self = self else { return }
            let state = PersistedQueueState(
                queueIDs: self.queueItems.map(\.track.id),
                originalQueueIDs: self.originalQueue.map(\.track.id),
                currentIndex: self.currentIndex,
                currentTime: self.currentTime,
                isShuffle: self.isShuffle,
                shuffleMode: self.shuffleMode,
                repeatMode: self.repeatMode
            )
            let targetURL = StorageManager.shared.queueStateURL
            let serialQueue = self.persistQueueSerial
            Task.detached(priority: .utility) {
                serialQueue.async {
                    guard let data = try? JSONEncoder().encode(state) else { return }
                    try? data.write(to: targetURL, options: .atomic)
                }
            }
        }
    }

    private func restoreSavedQueueAsync() {
        let sourceURL = StorageManager.shared.queueStateURL
        Task.detached(priority: .utility) { [weak self] in
            guard let data = try? Data(contentsOf: sourceURL),
                  let state = try? JSONDecoder().decode(PersistedQueueState.self, from: data),
                  !state.queueIDs.isEmpty else { return }

            let neededIDs = Array(Set(state.queueIDs + state.originalQueueIDs))
            let fetchedTracks = DatabaseManager.shared.fetchTracks(ids: neededIDs)
            let trackMap = Dictionary(uniqueKeysWithValues: fetchedTracks.map { ($0.id, $0) })

            let restoredItems = state.queueIDs.compactMap { trackMap[$0] }.map { QueueItem(track: $0) }
            guard !restoredItems.isEmpty else { return }

            let restoredOriginal = state.originalQueueIDs.compactMap { trackMap[$0] }.map { QueueItem(track: $0) }

            await MainActor.run { [weak self] in
                guard let self = self, self.queueItems.isEmpty else { return }
                self.queueItems = restoredItems
                self.originalQueue = restoredOriginal.isEmpty ? restoredItems : restoredOriginal
                self.currentIndex = min(max(0, state.currentIndex), restoredItems.count - 1)
                self.shuffleMode = state.effectiveShuffleMode
                self.repeatMode = state.repeatMode
                self.pendingRestoreTime = state.currentTime

                if let cur = self.currentTrack {
                    self.progressStore.setExact(
                        currentTime: min(state.currentTime, max(cur.duration, 0)),
                        duration: cur.duration
                    )
                    self.playbackBadge = cur.isAvailableOffline ? "Офлайн" : "Готово"
                    self.refreshCurrentArtwork(for: cur)
                }
            }
        }
    }
}
