import Foundation
import AVFoundation
import CoreMedia
import Combine
import UIKit
import os

// MARK: - Non-isolated Sendable URLSession Delegate for Direct Audio Files (.m4a / .mp3 / .mp4)

private final class DirectDownloadDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    let onProgress: @Sendable (String, Double) -> Void
    let onFinished: @Sendable (String, String, Int64, String) -> Void
    let onFailed: @Sendable (String, String, Int?) -> Void
    let onSessionEventsFinished: @Sendable (String) -> Void

    init(
        onProgress: @escaping @Sendable (String, Double) -> Void,
        onFinished: @escaping @Sendable (String, String, Int64, String) -> Void,
        onFailed: @escaping @Sendable (String, String, Int?) -> Void,
        onSessionEventsFinished: @escaping @Sendable (String) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinished = onFinished
        self.onFailed = onFailed
        self.onSessionEventsFinished = onSessionEventsFinished
        super.init()
    }

    private func parseDescription(_ task: URLSessionTask) -> (trackID: String, ext: String, bitrateKbps: Int?)? {
        guard let desc = task.taskDescription else { return nil }
        let parts = desc.split(separator: "|", maxSplits: 2).map(String.init)
        guard !parts.isEmpty, !parts[0].isEmpty else { return nil }
        let ext = parts.count > 1 && !parts[1].isEmpty ? parts[1] : "m4a"
        let kbps = parts.count > 2 ? Int(parts[2]) : nil
        return (parts[0], ext, kbps)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let meta = parseDescription(downloadTask), totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        onProgress(meta.trackID, ratio)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let meta = parseDescription(downloadTask) else { return }
        if let http = downloadTask.response as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) {
                onFailed(meta.trackID, "HTTP \(http.statusCode)", http.statusCode)
                return
            }
            if let mime = http.mimeType?.lowercased(),
               (mime.contains("text/html") || mime.contains("application/json") || mime.contains("text/plain")) {
                onFailed(meta.trackID, "Сервер вернул некорректный тип (\(mime))", http.statusCode)
                return
            }
        }

        let tempSize = (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if tempSize < 4096 {
            onFailed(meta.trackID, "Пустой или повреждённый аудиофайл", nil)
            return
        }
        guard let validatedExt = StorageManager.shared.validateAudioFileHeader(at: location, expectedExtension: meta.ext) else {
            onFailed(meta.trackID, "Файл повреждён или формат не поддерживается iOS", nil)
            return
        }

        do {
            let saved = try StorageManager.shared.saveAudioFile(from: location, preferredExtension: validatedExt)
            let label = meta.bitrateKbps.map { "\(validatedExt.uppercased()) \($0)k" } ?? validatedExt.uppercased()
            onFinished(meta.trackID, saved.relativePath, saved.fileSize, label)
        } catch {
            onFailed(meta.trackID, error.localizedDescription, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error, let meta = parseDescription(task) else { return }
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        onFailed(meta.trackID, error.localizedDescription, statusCode)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier ?? ""
        onSessionEventsFinished(identifier)
    }
}

// MARK: - Non-isolated Sendable AVAssetDownloadDelegate for Offline HLS (.movpkg)

private final class HLSDownloadDelegate: NSObject, AVAssetDownloadDelegate, Sendable {
    private struct SavedHLSMeta: Sendable {
        let bookmark: Data
        let relativeHomePath: String?
        let size: Int64
    }

    private let savedByTaskID = OSAllocatedUnfairLock(initialState: [Int: SavedHLSMeta]())

    let onProgress: @Sendable (String, Double) -> Void
    let onFinished: @Sendable (String, Data, String?, Int64, String) -> Void
    let onFailed: @Sendable (String, String, Int?) -> Void
    let onSessionEventsFinished: @Sendable (String) -> Void

    init(
        onProgress: @escaping @Sendable (String, Double) -> Void,
        onFinished: @escaping @Sendable (String, Data, String?, Int64, String) -> Void,
        onFailed: @escaping @Sendable (String, String, Int?) -> Void,
        onSessionEventsFinished: @escaping @Sendable (String) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinished = onFinished
        self.onFailed = onFailed
        self.onSessionEventsFinished = onSessionEventsFinished
        super.init()
    }

    private func trackID(from task: URLSessionTask) -> String? {
        guard let desc = task.taskDescription, !desc.isEmpty else { return nil }
        return desc.split(separator: "|", maxSplits: 2).first.map(String.init)
    }

    private func formatLabel(from task: URLSessionTask) -> String {
        guard let desc = task.taskDescription else { return "HLS" }
        let parts = desc.split(separator: "|", maxSplits: 2).map(String.init)
        if parts.count > 2, let kbps = Int(parts[2]), kbps > 0 {
            return "HLS \(kbps)k"
        }
        return "HLS"
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange, totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        guard let tid = trackID(from: assetDownloadTask) else { return }
        let expected = timeRangeExpectedToLoad.duration.seconds
        guard expected.isFinite && expected > 0 else { return }
        let loaded = loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        let ratio = min(max(loaded / expected, 0), 1)
        onProgress(tid, ratio)
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        guard let bookmark = StorageManager.shared.makeHLSBookmark(for: location) else { return }
        let relHomePath = StorageManager.shared.relativeHomePath(for: location)
        let size = packageSize(at: location)
        let meta = SavedHLSMeta(bookmark: bookmark, relativeHomePath: relHomePath, size: size)
        savedByTaskID.withLock { dict in
            dict[assetDownloadTask.taskIdentifier] = meta
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let saved = savedByTaskID.withLock { dict in
            dict.removeValue(forKey: task.taskIdentifier)
        }

        guard let tid = trackID(from: task) else { return }
        if let error = error {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            let statusCode = (task.response as? HTTPURLResponse)?.statusCode
            onFailed(tid, error.localizedDescription, statusCode)
            return
        }
        if let saved = saved {
            onFinished(tid, saved.bookmark, saved.relativeHomePath, saved.size, formatLabel(from: task))
        } else {
            onFailed(tid, "HLS пакет не сохранён", nil)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier ?? ""
        onSessionEventsFinished(identifier)
    }

    private func packageSize(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            if let s = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(s)
            }
        }
        return total
    }
}

// MARK: - Unified Dual-Engine Download Manager

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    let progressStore = DownloadProgressStore()
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var lastStatusMessage: String?

    @Published var wifiOnly: Bool {
        didSet {
            UserDefaults.standard.set(wifiOnly, forKey: "lp_wifi_only")
            if !wifiOnly { pumpQueue() }
        }
    }

    @Published var maxConcurrentDownloads: Int {
        didSet {
            UserDefaults.standard.set(maxConcurrentDownloads, forKey: "lp_max_concurrent")
            pumpQueue()
        }
    }

    @Published var backgroundDownloadKeepAlive: Bool {
        didSet {
            UserDefaults.standard.set(backgroundDownloadKeepAlive, forKey: "lp_bg_download_keepalive")
            syncBackgroundKeepAliveState()
        }
    }

    var onTrackUpdated: ((String) -> Void)?
    var onBatchLibraryChanged: (() -> Void)?

    private var directSession: URLSession!
    private var hlsSession: AVAssetDownloadURLSession!
    private var directDelegate: DirectDownloadDelegate!
    private var hlsDelegate: HLSDownloadDelegate!

    private var activeTasks: [String: URLSessionTask] = [:]
    private var resolvingTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var inProcessTasks: [String: Task<Void, Never>] = [:]
    private var validatingTasks: [String: Task<Void, Never>] = [:]
    private var inProcessFallbackIDs: Set<String> = []
    private var scFallbackTriedIDs: Set<String> = []
    private var hlsFallbackTriedIDs: Set<String> = []

    private struct HLSFallbackContext: Sendable {
        let track: Track
        let url: URL
        let headers: [String: String]
        let dlQuality: AudioQualityTier
        let kbpsTag: String
    }
    private var cancelledIDs: Set<String> = []
    private var retryCounts: [String: Int] = [:]
    private var retryWaitTasks: [String: Task<Void, Never>] = [:]
    private var cancellables = Set<AnyCancellable>()

    private var bgCompletionHandlers: [String: () -> Void] = [:]
    private var bgCompletionTimeouts: [String: Task<Void, Never>] = [:]
    private var pendingBgSessionIDs: Set<String> = []
    private var resolveBgTaskID: UIBackgroundTaskIdentifier = .invalid
    private var silentKeepAlivePlayer: AVAudioPlayer?
    private var isSilentKeepAliveRunning: Bool = false

    private init() {
        self.wifiOnly = UserDefaults.standard.object(forKey: "lp_wifi_only") as? Bool ?? false
        let storedConcurrency = UserDefaults.standard.integer(forKey: "lp_max_concurrent")
        self.maxConcurrentDownloads = (1...4).contains(storedConcurrency) ? storedConcurrency : 3
        if UserDefaults.standard.object(forKey: "lp_bg_download_keepalive") != nil {
            self.backgroundDownloadKeepAlive = UserDefaults.standard.bool(forKey: "lp_bg_download_keepalive")
        } else {
            self.backgroundDownloadKeepAlive = true
        }

        setupSessions()
        observeNetworkChanges()
        observeLifecycleForBackgroundDownloads()
    }

    private func observeLifecycleForBackgroundDownloads() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncBackgroundKeepAliveState()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stopBackgroundAudioKeepAlive(deactivateSession: false)
            }
        }
    }

    func stopBackgroundAudioKeepAlive(deactivateSession: Bool = true) {
        if let sp = silentKeepAlivePlayer {
            sp.stop()
            silentKeepAlivePlayer = nil
        }
        let wasRunning = isSilentKeepAliveRunning
        isSilentKeepAliveRunning = false
        if deactivateSession && wasRunning && !AudioPlayerManager.shared.isPlaying {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func syncBackgroundKeepAliveState() {
        let hasActiveWork = !activeTasks.isEmpty || !resolvingTasks.isEmpty || !inProcessTasks.isEmpty || !validatingTasks.isEmpty || !retryWaitTasks.isEmpty
        let hasQueued = !DatabaseManager.shared.fetchTracks(byDownloadStates: [.queued]).isEmpty
        let isBackground = UIApplication.shared.applicationState != .active
        let playerPlaying = AudioPlayerManager.shared.isPlaying

        let shouldKeepAlive = backgroundDownloadKeepAlive && !isPaused && isBackground && (hasActiveWork || hasQueued) && !playerPlaying

        if shouldKeepAlive {
            guard !isSilentKeepAliveRunning else { return }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                let player = try AVAudioPlayer(data: Self.makeSilentWAVData(), fileTypeHint: AVFileType.wav.rawValue)
                player.numberOfLoops = -1
                player.volume = 0.0
                player.prepareToPlay()
                if player.play() {
                    silentKeepAlivePlayer = player
                    isSilentKeepAliveRunning = true
                    beginResolveBackgroundTaskIfNeeded()
                }
            } catch {
                isSilentKeepAliveRunning = false
            }
        } else if isSilentKeepAliveRunning {
            stopBackgroundAudioKeepAlive(deactivateSession: true)
        }
    }

    private static func makeSilentWAVData() -> Data {
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let dataBytes: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let chunkSize: UInt32 = 36 + dataBytes
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)

        var d = Data(capacity: Int(44 + dataBytes))
        d.append(contentsOf: "RIFF".utf8)
        var le = chunkSize.littleEndian
        d.append(Data(bytes: &le, count: 4))
        d.append(contentsOf: "WAVEfmt ".utf8)
        var fmtSize: UInt32 = 16
        var fmtSizeLE = fmtSize.littleEndian
        d.append(Data(bytes: &fmtSizeLE, count: 4))
        var audioFmt: UInt16 = 1
        var audioFmtLE = audioFmt.littleEndian
        d.append(Data(bytes: &audioFmtLE, count: 2))
        var chLE = channels.littleEndian
        d.append(Data(bytes: &chLE, count: 2))
        var srLE = sampleRate.littleEndian
        d.append(Data(bytes: &srLE, count: 4))
        var brLE = byteRate.littleEndian
        d.append(Data(bytes: &brLE, count: 4))
        var baLE = blockAlign.littleEndian
        d.append(Data(bytes: &baLE, count: 2))
        var bpsLE = bitsPerSample.littleEndian
        d.append(Data(bytes: &bpsLE, count: 2))
        d.append(contentsOf: "data".utf8)
        var dbLE = dataBytes.littleEndian
        d.append(Data(bytes: &dbLE, count: 4))
        d.append(Data(count: Int(dataBytes)))
        return d
    }

    private func observeNetworkChanges() {
        Publishers.CombineLatest3(
            NetworkMonitor.shared.$hasInitialPath,
            NetworkMonitor.shared.$isConnected,
            NetworkMonitor.shared.$isWiFi
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] hasPath, connected, wifi in
            guard let self = self, hasPath, !self.isPaused else { return }
            if connected && (!self.wifiOnly || wifi) {
                self.pumpQueue()
            }
        }
        .store(in: &cancellables)
    }

    private func setupSessions() {
        let bundlePrefix = Bundle.main.bundleIdentifier ?? "dev.localplayer.ios"

        let dDelegate = DirectDownloadDelegate(
            onProgress: { [weak self] trackID, progress in
                Task { @MainActor [weak self] in
                    guard let self = self, !self.cancelledIDs.contains(trackID) else { return }
                    self.progressStore.setProgress(progress, for: trackID)
                }
            },
            onFinished: { [weak self] trackID, relativePath, fileSize, format in
                Task { @MainActor [weak self] in
                    self?.completeDirectDownload(trackID: trackID, relativePath: relativePath, fileSize: fileSize, format: format)
                }
            },
            onFailed: { [weak self] trackID, reason, statusCode in
                Task { @MainActor [weak self] in
                    self?.handleDownloadFailure(trackID: trackID, reason: reason, statusCode: statusCode)
                }
            },
            onSessionEventsFinished: { [weak self] identifier in
                Task { @MainActor [weak self] in
                    self?.markBackgroundSessionEventsDelivered(identifier: identifier)
                }
            }
        )

        let hDelegate = HLSDownloadDelegate(
            onProgress: { [weak self] trackID, progress in
                Task { @MainActor [weak self] in
                    guard let self = self, !self.cancelledIDs.contains(trackID) else { return }
                    self.progressStore.setProgress(progress, for: trackID)
                }
            },
            onFinished: { [weak self] trackID, bookmark, relHomePath, size, format in
                Task { @MainActor [weak self] in
                    self?.completeHLSDownload(trackID: trackID, bookmark: bookmark, relativeHomePath: relHomePath, size: size, format: format)
                }
            },
            onFailed: { [weak self] trackID, reason, statusCode in
                Task { @MainActor [weak self] in
                    self?.handleDownloadFailure(trackID: trackID, reason: reason, statusCode: statusCode)
                }
            },
            onSessionEventsFinished: { [weak self] identifier in
                Task { @MainActor [weak self] in
                    self?.markBackgroundSessionEventsDelivered(identifier: identifier)
                }
            }
        )

        self.directDelegate = dDelegate
        self.hlsDelegate = hDelegate

        let directConfig = URLSessionConfiguration.background(withIdentifier: "\(bundlePrefix).bgdownload")
        directConfig.isDiscretionary = false
        directConfig.sessionSendsLaunchEvents = true
        directConfig.waitsForConnectivity = true
        directConfig.timeoutIntervalForRequest = 30
        self.directSession = URLSession(configuration: directConfig, delegate: dDelegate, delegateQueue: nil)

        let hlsConfig = URLSessionConfiguration.background(withIdentifier: "\(bundlePrefix).hlsdownload")
        hlsConfig.isDiscretionary = false
        hlsConfig.sessionSendsLaunchEvents = true
        self.hlsSession = AVAssetDownloadURLSession(configuration: hlsConfig, assetDownloadDelegate: hDelegate, delegateQueue: nil)
    }

    // MARK: - Background URLSession Lifecycle

    func handleBackgroundSessionEvents(identifier: String, completionHandler: @escaping () -> Void) {
        bgCompletionHandlers[identifier] = completionHandler
        bgCompletionTimeouts[identifier]?.cancel()
        bgCompletionTimeouts[identifier] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 18_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.finishBackgroundSession(identifier: identifier)
            }
        }
    }

    private func markBackgroundSessionEventsDelivered(identifier: String) {
        guard !identifier.isEmpty else { return }
        if resolvingTasks.isEmpty {
            finishBackgroundSession(identifier: identifier)
        } else {
            pendingBgSessionIDs.insert(identifier)
        }
    }

    private func flushPendingBackgroundCompletionsIfReady() {
        guard resolvingTasks.isEmpty else { return }
        endResolveBackgroundTaskIfNeeded()
        guard !pendingBgSessionIDs.isEmpty else { return }
        let ids = pendingBgSessionIDs
        pendingBgSessionIDs.removeAll()
        for id in ids {
            finishBackgroundSession(identifier: id)
        }
    }

    private func finishBackgroundSession(identifier: String) {
        bgCompletionTimeouts.removeValue(forKey: identifier)?.cancel()
        pendingBgSessionIDs.remove(identifier)
        if let handler = bgCompletionHandlers.removeValue(forKey: identifier) {
            handler()
        }
    }

    private func beginResolveBackgroundTaskIfNeeded() {
        guard resolveBgTaskID == .invalid else { return }
        resolveBgTaskID = UIApplication.shared.beginBackgroundTask(withName: "ResolveDownloadURLs") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endResolveBackgroundTaskIfNeeded()
            }
        }
    }

    private func endResolveBackgroundTaskIfNeeded() {
        guard resolveBgTaskID != .invalid else { return }
        let idToEnd = resolveBgTaskID
        resolveBgTaskID = .invalid
        UIApplication.shared.endBackgroundTask(idToEnd)
    }

    // MARK: - Queue Control

    func enqueue(_ tracks: [Track]) {
        let idsToQueue = tracks
            .filter { !$0.isAvailableOffline && $0.canStream && ($0.downloadState == .notDownloaded || $0.downloadState == .failed) }
            .map(\.id)
        guard !idsToQueue.isEmpty else { return }

        for id in idsToQueue {
            cancelledIDs.remove(id)
            retryCounts.removeValue(forKey: id)
            inProcessFallbackIDs.remove(id)
            scFallbackTriedIDs.remove(id)
            hlsFallbackTriedIDs.remove(id)
            retryWaitTasks.removeValue(forKey: id)?.cancel()
        }

        DatabaseManager.shared.batchUpdateDownloadState(trackIDs: idsToQueue, state: .queued, clearError: true)
        onBatchLibraryChanged?()
        isPaused = false
        pumpQueue()
    }

    func retryFailed() {
        let failed = DatabaseManager.shared.fetchTracks(byDownloadStates: [.failed])
        for t in failed {
            cancelledIDs.remove(t.id)
            retryCounts.removeValue(forKey: t.id)
            inProcessFallbackIDs.remove(t.id)
            scFallbackTriedIDs.remove(t.id)
            hlsFallbackTriedIDs.remove(t.id)
            retryWaitTasks.removeValue(forKey: t.id)?.cancel()
        }
        DatabaseManager.shared.bulkTransitionDownloadState(from: [.failed], to: .queued, clearError: true)
        onBatchLibraryChanged?()
        isPaused = false
        Task { @MainActor [weak self] in
            await ProviderRegistry.shared.youtubeMusic.invalidateSessionAfterStream403()
            self?.pumpQueue()
        }
    }

    @discardableResult
    func requeueLegacyHLSTracks() -> Int {
        let legacy = DatabaseManager.shared.fetchAllTracks().filter {
            ($0.hlsBookmarkData != nil || $0.hlsRelativePath != nil) && $0.relativeAudioPath == nil
        }
        guard !legacy.isEmpty else { return 0 }
        for t in legacy {
            StorageManager.shared.deleteAudio(for: t)
            cancelledIDs.remove(t.id)
            retryCounts.removeValue(forKey: t.id)
            inProcessFallbackIDs.remove(t.id)
            scFallbackTriedIDs.remove(t.id)
            hlsFallbackTriedIDs.remove(t.id)
            retryWaitTasks.removeValue(forKey: t.id)?.cancel()
            DatabaseManager.shared.updateDownloadState(trackID: t.id, state: .queued, clearMediaPaths: true)
        }
        onBatchLibraryChanged?()
        isPaused = false
        pumpQueue()
        return legacy.count
    }

    func pauseAll() {
        isPaused = true
        let activeIDs = Array(Set(Array(activeTasks.keys) + Array(resolvingTasks.keys) + Array(inProcessTasks.keys) + Array(validatingTasks.keys)))
        for (_, entry) in resolvingTasks {
            entry.task.cancel()
        }
        for (_, task) in activeTasks {
            task.cancel()
        }
        for (_, task) in inProcessTasks {
            task.cancel()
        }
        for (_, task) in validatingTasks {
            task.cancel()
        }
        for (_, task) in retryWaitTasks {
            task.cancel()
        }
        resolvingTasks.removeAll()
        activeTasks.removeAll()
        inProcessTasks.removeAll()
        validatingTasks.removeAll()
        retryWaitTasks.removeAll()
        progressStore.clearAll()
        if !activeIDs.isEmpty {
            DatabaseManager.shared.batchUpdateDownloadState(trackIDs: activeIDs, state: .queued, clearError: false)
        }
        flushPendingBackgroundCompletionsIfReady()
        onBatchLibraryChanged?()
    }

    func resumeAll() {
        isPaused = false
        cancelledIDs.removeAll()
        pumpQueue()
    }

    func cancelAndClearQueue() {
        isPaused = true
        let allActiveIDs = Set(Array(activeTasks.keys) + Array(resolvingTasks.keys) + Array(inProcessTasks.keys) + Array(validatingTasks.keys) + Array(retryWaitTasks.keys))
        cancelledIDs.formUnion(allActiveIDs)
        for (_, entry) in resolvingTasks {
            entry.task.cancel()
        }
        for (_, task) in activeTasks {
            task.cancel()
        }
        for (_, task) in inProcessTasks {
            task.cancel()
        }
        for (_, task) in validatingTasks {
            task.cancel()
        }
        for (_, task) in retryWaitTasks {
            task.cancel()
        }
        resolvingTasks.removeAll()
        activeTasks.removeAll()
        inProcessTasks.removeAll()
        validatingTasks.removeAll()
        retryWaitTasks.removeAll()
        progressStore.clearAll()
        retryCounts.removeAll()
        inProcessFallbackIDs.removeAll()
        scFallbackTriedIDs.removeAll()
        hlsFallbackTriedIDs.removeAll()

        DatabaseManager.shared.bulkTransitionDownloadState(from: [.queued, .downloading], to: .notDownloaded, clearError: true)
        flushPendingBackgroundCompletionsIfReady()
        syncBackgroundKeepAliveState()
        onBatchLibraryChanged?()
    }

    func cancelDownload(trackID: String) {
        cancelledIDs.insert(trackID)
        if let entry = resolvingTasks.removeValue(forKey: trackID) {
            entry.task.cancel()
        }
        if let task = activeTasks.removeValue(forKey: trackID) {
            task.cancel()
        }
        if let task = inProcessTasks.removeValue(forKey: trackID) {
            task.cancel()
        }
        if let task = validatingTasks.removeValue(forKey: trackID) {
            task.cancel()
        }
        if let task = retryWaitTasks.removeValue(forKey: trackID) {
            task.cancel()
        }
        progressStore.removeProgress(for: trackID)
        retryCounts.removeValue(forKey: trackID)
        inProcessFallbackIDs.remove(trackID)
        scFallbackTriedIDs.remove(trackID)
        hlsFallbackTriedIDs.remove(trackID)
        flushPendingBackgroundCompletionsIfReady()
        syncBackgroundKeepAliveState()
    }

    func reconcileActiveBackgroundTasks() async -> Set<String> {
        var liveIDs = Set<String>()
        let directTasks = await directSession.allTasks
        let hlsTasks = await hlsSession.allTasks
        for task in directTasks + hlsTasks {
            guard task.state == .running || task.state == .suspended else { continue }
            guard let desc = task.taskDescription,
                  let tid = desc.split(separator: "|", maxSplits: 1).first.map(String.init),
                  !tid.isEmpty else { continue }
            activeTasks[tid] = task
            liveIDs.insert(tid)
        }
        return liveIDs
    }

    func removeFromQueue(trackID: String) {
        cancelDownload(trackID: trackID)
        DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .notDownloaded, error: nil)
        onTrackUpdated?(trackID)
    }

    func removeOfflineCopy(for track: Track) {
        cancelDownload(trackID: track.id)
        let tid = track.id
        Task.detached(priority: .utility) { [weak self] in
            StorageManager.shared.deleteAudio(for: track)
            DatabaseManager.shared.updateDownloadState(trackID: tid, state: .notDownloaded, clearMediaPaths: true)
            await MainActor.run { [weak self] in
                self?.onTrackUpdated?(tid)
            }
        }
    }

    func removeOfflineCopies(for tracks: [Track]) async -> (count: Int, freedBytes: Int64) {
        let streamingTracks = tracks.filter { $0.sourceID != "local" }
        guard !streamingTracks.isEmpty else { return (0, 0) }
        for t in streamingTracks {
            cancelDownload(trackID: t.id)
        }

        let result = await Task.detached(priority: .utility) { () -> (Int, Int64) in
            var count = 0
            var freed: Int64 = 0
            for track in streamingTracks {
                let bytes = Self.diskBytesForTrack(track)
                StorageManager.shared.deleteAudio(for: track)
                DatabaseManager.shared.updateDownloadState(trackID: track.id, state: .notDownloaded, clearMediaPaths: true)
                if bytes > 0 || track.isAvailableOffline {
                    count += 1
                    freed += bytes
                }
            }
            return (count, freed)
        }.value

        onBatchLibraryChanged?()
        syncBackgroundKeepAliveState()
        return result
    }

    func removeAllOfflineCopies() async -> (count: Int, freedBytes: Int64) {
        cancelAndClearQueue()
        isPaused = false

        let result = await Task.detached(priority: .utility) { () -> (Int, Int64) in
            let allTracks = DatabaseManager.shared.fetchAllTracks()
            let streamingWithMedia = allTracks.filter {
                $0.sourceID != "local" && ($0.isAvailableOffline || $0.relativeAudioPath != nil || $0.hlsBookmarkData != nil || $0.hlsRelativePath != nil)
            }

            var freed: Int64 = 0
            var count = 0
            for track in streamingWithMedia {
                let bytes = Self.diskBytesForTrack(track)
                StorageManager.shared.deleteAudio(for: track)
                if track.isAvailableOffline || bytes > 0 {
                    count += 1
                }
                freed += bytes
            }

            DatabaseManager.shared.resetAllStreamingDownloads()
            _ = DatabaseManager.shared.cleanupOrphanedDiskFiles()
            return (count, freed)
        }.value

        onBatchLibraryChanged?()
        syncBackgroundKeepAliveState()
        return result
    }

    nonisolated static func diskBytesForTrack(_ track: Track) -> Int64 {
        let fm = FileManager.default
        if let rel = track.relativeAudioPath {
            let url = StorageManager.shared.resolveAudioURL(relativePath: rel)
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0 {
                return size
            }
        }
        if let resolved = StorageManager.shared.resolveHLSAsset(
            bookmarkData: track.hlsBookmarkData,
            fallbackRelativePath: track.hlsRelativePath
        ) {
            if let enumr = fm.enumerator(at: resolved.url, includingPropertiesForKeys: [.fileSizeKey], options: []) {
                var total: Int64 = 0
                for case let f as URL in enumr {
                    if let s = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        total += Int64(s)
                    }
                }
                if total > 0 { return total }
            }
        }
        return max(track.fileSize, 0)
    }

    func pumpQueue() {
        defer { syncBackgroundKeepAliveState() }
        guard !isPaused else { return }
        guard NetworkMonitor.shared.hasInitialPath else { return }

        if !NetworkMonitor.shared.isConnected {
            lastStatusMessage = "Нет подключения к интернету"
            return
        }
        if wifiOnly && !NetworkMonitor.shared.isWiFi {
            lastStatusMessage = "Ожидание Wi-Fi (включено в настройках)"
            return
        }
        let freeBytes = StorageManager.shared.availableDeviceBytes()
        if freeBytes > 0 && freeBytes < 150 * 1024 * 1024 {
            isPaused = true
            lastStatusMessage = "Недостаточно свободного места на iPhone"
            return
        }

        lastStatusMessage = nil
        let slotsUsed = activeTasks.count + resolvingTasks.count + inProcessTasks.count + validatingTasks.count + retryWaitTasks.count
        let availableSlots = maxConcurrentDownloads - slotsUsed
        guard availableSlots > 0 else { return }

        let queued = DatabaseManager.shared.fetchTracks(byDownloadStates: [.queued])
        let batch = queued
            .filter {
                activeTasks[$0.id] == nil &&
                resolvingTasks[$0.id] == nil &&
                inProcessTasks[$0.id] == nil &&
                validatingTasks[$0.id] == nil &&
                retryWaitTasks[$0.id] == nil &&
                !cancelledIDs.contains($0.id)
            }
            .prefix(availableSlots)

        var ytStartIndex = 0
        for track in batch {
            let delayNs: UInt64
            if track.sourceID == "youtube" {
                delayNs = UInt64(ytStartIndex) * 350_000_000
                ytStartIndex += 1
            } else {
                delayNs = 0
            }
            startDownload(for: track, initialDelayNs: delayNs)
        }
    }

    private func startDownload(for track: Track, initialDelayNs: UInt64 = 0) {
        guard let provider = ProviderRegistry.shared.provider(for: track.sourceID) else {
            failDownload(trackID: track.id, reason: "Неизвестный источник: \(track.sourceID)")
            return
        }

        cancelledIDs.remove(track.id)
        let launchToken = UUID()
        progressStore.setProgress(0.02, for: track.id)
        DatabaseManager.shared.updateDownloadState(trackID: track.id, state: .downloading, error: nil)
        onTrackUpdated?(track.id)
        beginResolveBackgroundTaskIfNeeded()

        let task = Task { [weak self] in
            do {
                if initialDelayNs > 0 {
                    try? await Task.sleep(nanoseconds: initialDelayNs)
                    try Task.checkCancellation()
                }
                if track.relativeArtworkPath == nil, let artStr = track.artworkRemoteURL, let artURL = URL(string: artStr) {
                    Task.detached(priority: .utility) {
                        if let (data, _) = try? await URLSession.shared.data(from: artURL),
                           let relPath = StorageManager.shared.saveDownsampledArtwork(data: data, trackID: track.id) {
                            DatabaseManager.shared.updateArtworkPath(trackID: track.id, relativeArtworkPath: relPath)
                        }
                    }
                }

                let remoteURL = track.remoteURL.flatMap { URL(string: $0) }
                let dlQuality = ProviderRegistry.shared.audioQualitySettings.downloadQuality
                let asset: PlaybackAsset
                do {
                    asset = try await provider.resolvePlaybackAsset(trackID: track.remoteID, remoteURL: remoteURL, preferredQuality: dlQuality)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let resolveErr {
                    if track.sourceID == "youtube",
                       let scAsset = await ProviderRegistry.shared.resolveSoundCloudFallbackAsset(for: track, preferredQuality: dlQuality) {
                        asset = scAsset
                    } else if track.sourceID == "soundcloud",
                              let alt = await ProviderRegistry.shared.resolveAlternativePlaybackAsset(for: track, preferredQuality: dlQuality) {
                        asset = alt.asset
                    } else {
                        throw resolveErr
                    }
                }
                try Task.checkCancellation()

                await MainActor.run {
                    guard let self = self else { return }
                    guard self.resolvingTasks[track.id]?.token == launchToken else { return }
                    self.resolvingTasks.removeValue(forKey: track.id)
                    defer { self.flushPendingBackgroundCompletionsIfReady() }

                    if self.cancelledIDs.contains(track.id) {
                        self.progressStore.removeProgress(for: track.id)
                        return
                    }
                    guard DatabaseManager.shared.fetchTrackDownloadState(id: track.id) == .downloading else {
                        self.progressStore.removeProgress(for: track.id)
                        return
                    }
                    if self.isPaused {
                        self.progressStore.removeProgress(for: track.id)
                        DatabaseManager.shared.updateDownloadState(trackID: track.id, state: .queued)
                        self.onTrackUpdated?(track.id)
                        return
                    }
                    self.dispatchResolvedDownload(track: track, asset: asset)
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let self = self else { return }
                    if self.resolvingTasks[track.id]?.token == launchToken {
                        self.resolvingTasks.removeValue(forKey: track.id)
                    }
                    self.flushPendingBackgroundCompletionsIfReady()
                }
            } catch {
                await MainActor.run {
                    guard let self = self else { return }
                    guard self.resolvingTasks[track.id]?.token == launchToken else { return }
                    self.resolvingTasks.removeValue(forKey: track.id)
                    defer { self.flushPendingBackgroundCompletionsIfReady() }

                    if self.cancelledIDs.contains(track.id) || self.isPaused {
                        self.progressStore.removeProgress(for: track.id)
                        return
                    }
                    guard DatabaseManager.shared.fetchTrackDownloadState(id: track.id) == .downloading else {
                        self.progressStore.removeProgress(for: track.id)
                        return
                    }
                    self.failDownload(trackID: track.id, reason: error.localizedDescription)
                }
            }
        }

        resolvingTasks[track.id] = (launchToken, task)
    }

    private func dispatchResolvedDownload(track: Track, asset: PlaybackAsset) {
        let dlQuality = ProviderRegistry.shared.audioQualitySettings.downloadQuality
        let kbpsTag = asset.bitrateKbps.map(String.init) ?? ""

        switch asset.kind {
        case .remoteDirect(let url, let headers, let format):
            let lowered = format.lowercased()
            let ext: String
            if lowered == "mp3" {
                ext = "mp3"
            } else if lowered == "mp4" {
                ext = "mp4"
            } else {
                ext = "m4a"
            }

            if inProcessFallbackIDs.contains(track.id) {
                startInProcessDirectDownload(
                    trackID: track.id,
                    url: url,
                    headers: headers,
                    ext: ext,
                    bitrateKbps: asset.bitrateKbps
                )
                return
            }

            var req = URLRequest(url: url)
            req.allowsCellularAccess = !wifiOnly
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let task = directSession.downloadTask(with: req)
            task.taskDescription = kbpsTag.isEmpty ? "\(track.id)|\(ext)" : "\(track.id)|\(ext)|\(kbpsTag)"
            activeTasks[track.id] = task
            task.resume()

        case .remoteHLS(let url, let headers, _):
            startInProcessHLSAssembly(
                track: track,
                url: url,
                headers: headers,
                dlQuality: dlQuality,
                bitrateKbps: asset.bitrateKbps,
                kbpsTag: kbpsTag
            )

        case .localFile, .localHLSBookmark:
            DatabaseManager.shared.updateDownloadState(trackID: track.id, state: .downloaded)
            progressStore.removeProgress(for: track.id)
            onTrackUpdated?(track.id)
            pumpQueue()
        }
    }

    private func startInProcessDirectDownload(
        trackID: String,
        url: URL,
        headers: [String: String],
        ext: String,
        bitrateKbps: Int?
    ) {
        inProcessTasks[trackID]?.cancel()
        let wifiRequired = wifiOnly
        let task = Task { [weak self] in
            let config = URLSessionConfiguration.default
            config.allowsCellularAccess = !wifiRequired
            config.timeoutIntervalForRequest = 30
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }

            var req = URLRequest(url: url)
            req.allowsCellularAccess = !wifiRequired
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("inproc_\(UUID().uuidString).\(ext)")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            do {
                let (bytes, response) = try await session.bytes(for: req)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 403 {
                        let rangeResult = try await downloadInRangesToTempFile(
                            session: session,
                            trackID: trackID,
                            url: url,
                            headers: headers,
                            wifiRequired: wifiRequired,
                            tempURL: tempURL
                        )
                        switch rangeResult {
                        case .success(let written):
                            guard written >= 4096,
                                  let validatedExt = StorageManager.shared.validateAudioFileHeader(at: tempURL, expectedExtension: ext) else {
                                await MainActor.run {
                                    guard let self = self else { return }
                                    self.inProcessTasks.removeValue(forKey: trackID)
                                    self.handleDownloadFailure(trackID: trackID, reason: "Файл повреждён или не поддерживается iOS", statusCode: nil)
                                }
                                return
                            }
                            let saved = try StorageManager.shared.saveAudioFile(from: tempURL, preferredExtension: validatedExt)
                            let label = bitrateKbps.map { "\(validatedExt.uppercased()) \($0)k" } ?? validatedExt.uppercased()
                            await MainActor.run {
                                guard let self = self else { return }
                                self.inProcessTasks.removeValue(forKey: trackID)
                                self.completeDirectDownload(trackID: trackID, relativePath: saved.relativePath, fileSize: saved.fileSize, format: label)
                            }
                            return
                        case .failed(let code, let msg):
                            await MainActor.run {
                                guard let self = self else { return }
                                self.inProcessTasks.removeValue(forKey: trackID)
                                self.handleDownloadFailure(trackID: trackID, reason: msg, statusCode: code)
                            }
                            return
                        }
                    }
                    if !(200...299).contains(http.statusCode) {
                        await MainActor.run {
                            guard let self = self else { return }
                            self.inProcessTasks.removeValue(forKey: trackID)
                            self.handleDownloadFailure(trackID: trackID, reason: "HTTP \(http.statusCode)", statusCode: http.statusCode)
                        }
                        return
                    }
                    if let mime = http.mimeType?.lowercased(),
                       (mime.contains("text/html") || mime.contains("application/json") || mime.contains("text/plain")) {
                        await MainActor.run {
                            guard let self = self else { return }
                            self.inProcessTasks.removeValue(forKey: trackID)
                            self.handleDownloadFailure(trackID: trackID, reason: "Сервер вернул некорректный тип (\(mime))", statusCode: http.statusCode)
                        }
                        return
                    }
                }

                let expected = max(response.expectedContentLength, 0)
                FileManager.default.createFile(atPath: tempURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: tempURL)
                var buffer = Data()
                buffer.reserveCapacity(65536)
                var totalWritten: Int64 = 0
                var lastReported: Int64 = 0

                do {
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        buffer.append(byte)
                        if buffer.count >= 65536 {
                            try handle.write(contentsOf: buffer)
                            totalWritten += Int64(buffer.count)
                            buffer.removeAll(keepingCapacity: true)
                            if expected > 0 && (totalWritten - lastReported) >= 131072 {
                                lastReported = totalWritten
                                let ratio = min(max(Double(totalWritten) / Double(expected), 0), 1)
                                await MainActor.run {
                                    guard let self = self, !self.cancelledIDs.contains(trackID) else { return }
                                    self.progressStore.setProgress(ratio, for: trackID)
                                }
                            }
                        }
                    }
                    if !buffer.isEmpty {
                        try handle.write(contentsOf: buffer)
                        totalWritten += Int64(buffer.count)
                    }
                    try handle.close()
                } catch {
                    try? handle.close()
                    throw error
                }

                guard totalWritten >= 4096 else {
                    await MainActor.run {
                        guard let self = self else { return }
                        self.inProcessTasks.removeValue(forKey: trackID)
                        self.handleDownloadFailure(trackID: trackID, reason: "Пустой или повреждённый аудиофайл", statusCode: nil)
                    }
                    return
                }

                guard let validatedExt = StorageManager.shared.validateAudioFileHeader(at: tempURL, expectedExtension: ext) else {
                    await MainActor.run {
                        guard let self = self else { return }
                        self.inProcessTasks.removeValue(forKey: trackID)
                        self.handleDownloadFailure(trackID: trackID, reason: "Файл повреждён или формат не поддерживается iOS", statusCode: nil)
                    }
                    return
                }

                let saved = try StorageManager.shared.saveAudioFile(from: tempURL, preferredExtension: validatedExt)
                let label = bitrateKbps.map { "\(validatedExt.uppercased()) \($0)k" } ?? validatedExt.uppercased()
                let fallbackContext = HLSFallbackContext(
                    track: track,
                    url: url,
                    headers: headers,
                    dlQuality: dlQuality,
                    kbpsTag: kbpsTag
                )
                await MainActor.run {
                    guard let self = self else { return }
                    self.inProcessTasks.removeValue(forKey: trackID)
                    self.completeDirectDownload(
                        trackID: trackID,
                        relativePath: saved.relativePath,
                        fileSize: saved.fileSize,
                        format: label,
                        hlsFallback: fallbackContext
                    )
                }
            } catch is CancellationError {
                await MainActor.run {
                    self?.inProcessTasks.removeValue(forKey: trackID)
                }
            } catch {
                await MainActor.run {
                    guard let self = self else { return }
                    self.inProcessTasks.removeValue(forKey: trackID)
                    self.handleDownloadFailure(trackID: trackID, reason: error.localizedDescription, statusCode: nil)
                }
            }
        }
        inProcessTasks[trackID] = task
    }

    private func completeDirectDownload(
        trackID: String,
        relativePath: String,
        fileSize: Int64,
        format: String,
        hlsFallback: HLSFallbackContext? = nil
    ) {
        activeTasks.removeValue(forKey: trackID)
        inProcessTasks.removeValue(forKey: trackID)
        progressStore.removeProgress(for: trackID)

        if cancelledIDs.contains(trackID) || DatabaseManager.shared.fetchTrack(id: trackID) == nil {
            StorageManager.shared.deleteAudioFile(relativePath: relativePath)
            pumpQueue()
            return
        }

        let fileURL = StorageManager.shared.resolveAudioURL(relativePath: relativePath)
        let ext = fileURL.pathExtension
        validatingTasks[trackID]?.cancel()
        validatingTasks[trackID] = Task.detached(priority: .utility) { [weak self] in
            let validationError = await StorageManager.validateAudioDecodability(at: fileURL, fileExtension: ext)
            if let validationError {
                StorageManager.shared.deleteAudioFile(relativePath: relativePath)
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    self.validatingTasks.removeValue(forKey: trackID)
                    if let fallback = hlsFallback,
                       !self.hlsFallbackTriedIDs.contains(trackID),
                       !self.cancelledIDs.contains(trackID),
                       !self.isPaused {
                        self.hlsFallbackTriedIDs.insert(trackID)
                        self.startAppleHLSDownloadTask(
                            track: fallback.track,
                            url: fallback.url,
                            headers: fallback.headers,
                            dlQuality: fallback.dlQuality,
                            kbpsTag: fallback.kbpsTag
                        )
                        return
                    }
                    self.handleDownloadFailure(trackID: trackID, reason: validationError, statusCode: nil)
                }
                return
            }

            let isCancelledOrMissing = await MainActor.run { [weak self] () -> Bool in
                guard let self = self else { return true }
                return self.cancelledIDs.contains(trackID) || Task.isCancelled
            }
            if isCancelledOrMissing || DatabaseManager.shared.fetchTrack(id: trackID) == nil {
                StorageManager.shared.deleteAudioFile(relativePath: relativePath)
                await MainActor.run { [weak self] in
                    self?.validatingTasks.removeValue(forKey: trackID)
                    self?.pumpQueue()
                }
                return
            }

            DatabaseManager.shared.updateDownloadState(
                trackID: trackID,
                state: .downloaded,
                relativeAudioPath: relativePath,
                format: format,
                fileSize: fileSize,
                error: nil
            )
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.validatingTasks.removeValue(forKey: trackID)
                self.retryCounts.removeValue(forKey: trackID)
                self.inProcessFallbackIDs.remove(trackID)
                self.scFallbackTriedIDs.remove(trackID)
                self.hlsFallbackTriedIDs.remove(trackID)
                self.onTrackUpdated?(trackID)
                self.pumpQueue()
            }
        }
    }

    private func completeHLSDownload(trackID: String, bookmark: Data, relativeHomePath: String?, size: Int64, format: String) {
        activeTasks.removeValue(forKey: trackID)
        progressStore.removeProgress(for: trackID)

        if cancelledIDs.contains(trackID) || DatabaseManager.shared.fetchTrack(id: trackID) == nil {
            if let resolved = StorageManager.shared.resolveHLSAsset(bookmarkData: bookmark, fallbackRelativePath: relativeHomePath) {
                try? FileManager.default.removeItem(at: resolved.url)
            }
            pumpQueue()
            return
        }

        validatingTasks[trackID]?.cancel()
        validatingTasks[trackID] = Task.detached(priority: .utility) { [weak self] in
            guard let resolved = StorageManager.shared.resolveHLSAsset(bookmarkData: bookmark, fallbackRelativePath: relativeHomePath) else {
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    self.validatingTasks.removeValue(forKey: trackID)
                    self.handleDownloadFailure(trackID: trackID, reason: "HLS пакет недоступен на диске", statusCode: nil)
                }
                return
            }

            let validationError = await StorageManager.validateAudioDecodability(at: resolved.url, fileExtension: "movpkg")
            if let validationError {
                try? FileManager.default.removeItem(at: resolved.url)
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    self.validatingTasks.removeValue(forKey: trackID)
                    self.handleDownloadFailure(trackID: trackID, reason: validationError, statusCode: nil)
                }
                return
            }

            let isCancelledOrMissing = await MainActor.run { [weak self] () -> Bool in
                guard let self = self else { return true }
                return self.cancelledIDs.contains(trackID) || Task.isCancelled
            }
            if isCancelledOrMissing || DatabaseManager.shared.fetchTrack(id: trackID) == nil {
                try? FileManager.default.removeItem(at: resolved.url)
                await MainActor.run { [weak self] in
                    self?.validatingTasks.removeValue(forKey: trackID)
                    self?.pumpQueue()
                }
                return
            }

            DatabaseManager.shared.updateDownloadState(
                trackID: trackID,
                state: .downloaded,
                hlsBookmarkData: bookmark,
                hlsRelativePath: relativeHomePath,
                format: format,
                fileSize: size,
                error: nil
            )
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.validatingTasks.removeValue(forKey: trackID)
                self.retryCounts.removeValue(forKey: trackID)
                self.inProcessFallbackIDs.remove(trackID)
                self.scFallbackTriedIDs.remove(trackID)
                self.hlsFallbackTriedIDs.remove(trackID)
                self.onTrackUpdated?(trackID)
                self.pumpQueue()
            }
        }
    }

    private func handleDownloadFailure(trackID: String, reason: String, statusCode: Int?) {
        activeTasks.removeValue(forKey: trackID)
        inProcessTasks.removeValue(forKey: trackID)
        progressStore.removeProgress(for: trackID)

        if cancelledIDs.contains(trackID) || DatabaseManager.shared.fetchTrack(id: trackID) == nil {
            return
        }

        let currentRetries = retryCounts[trackID] ?? 0
        if let code = statusCode, (code == 403 || code == 410), currentRetries < 2, !isPaused {
            let nextAttempt = currentRetries + 1
            retryCounts[trackID] = nextAttempt
            if code == 403 {
                inProcessFallbackIDs.insert(trackID)
            }
            let delaySeconds: UInt64 = (nextAttempt == 1) ? 2 : 4
            DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .queued, error: nil)
            onTrackUpdated?(trackID)

            retryWaitTasks[trackID]?.cancel()
            retryWaitTasks[trackID] = Task { [weak self] in
                await ProviderRegistry.shared.youtubeMusic.invalidateSessionAfterStream403()
                try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                await MainActor.run {
                    guard let self = self else { return }
                    self.retryWaitTasks.removeValue(forKey: trackID)
                    guard !self.cancelledIDs.contains(trackID), !self.isPaused else { return }
                    self.pumpQueue()
                }
            }
            return
        }

        if let track = DatabaseManager.shared.fetchTrack(id: trackID),
           track.sourceID == "youtube",
           !scFallbackTriedIDs.contains(trackID),
           !isPaused {
            scFallbackTriedIDs.insert(trackID)
            inProcessFallbackIDs.insert(trackID)
            DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .downloading, error: nil)
            onTrackUpdated?(trackID)
            let dlQuality = ProviderRegistry.shared.audioQualitySettings.downloadQuality
            Task { [weak self] in
                let scAsset = await ProviderRegistry.shared.resolveSoundCloudFallbackAsset(for: track, preferredQuality: dlQuality)
                await MainActor.run {
                    guard let self = self,
                          !self.cancelledIDs.contains(trackID),
                          !self.isPaused else { return }
                    if let scAsset {
                        self.dispatchResolvedDownload(track: track, asset: scAsset)
                    } else {
                        self.failDownload(trackID: trackID, reason: reason)
                    }
                }
            }
            return
        }

        failDownload(trackID: trackID, reason: reason)
    }

    private enum RangeDownloadOutcome {
        case success(Int64)
        case failed(Int?, String)
    }

    private func downloadInRangesToTempFile(
        session: URLSession,
        trackID: String,
        url: URL,
        headers: [String: String],
        wifiRequired: Bool,
        tempURL: URL
    ) async throws -> RangeDownloadOutcome {
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tempURL)
        defer { try? handle.close() }

        let chunkSize: Int64 = 524_288
        var offset: Int64 = 0
        var totalSize: Int64?

        while true {
            try Task.checkCancellation()
            let end = totalSize.map { min(offset + chunkSize - 1, $0 - 1) } ?? (offset + chunkSize - 1)
            if let total = totalSize, offset >= total { break }

            var req = URLRequest(url: url)
            req.allowsCellularAccess = !wifiRequired
            req.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return .failed(nil, "Нет ответа от сервера")
            }
            guard http.statusCode == 200 || http.statusCode == 206 else {
                return .failed(http.statusCode, "HTTP \(http.statusCode)")
            }
            if let mime = http.mimeType?.lowercased(), mime.contains("text/html") {
                return .failed(http.statusCode, "Сервер вернул HTML")
            }
            if totalSize == nil,
               let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.lastIndex(of: "/"),
               let parsedTotal = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)),
               parsedTotal > 0 {
                totalSize = parsedTotal
            }
            guard !data.isEmpty else { break }
            try handle.write(contentsOf: data)
            offset += Int64(data.count)

            if let total = totalSize, total > 0 {
                let ratio = min(max(Double(offset) / Double(total), 0), 1)
                await MainActor.run {
                    guard !self.cancelledIDs.contains(trackID) else { return }
                    self.progressStore.setProgress(ratio, for: trackID)
                }
            }
            if http.statusCode == 200 || (totalSize == nil && Int64(data.count) < chunkSize) {
                break
            }
        }

        return offset > 0 ? .success(offset) : .failed(nil, "Пустой файл")
    }

    private func startAppleHLSDownloadTask(
        track: Track,
        url: URL,
        headers: [String: String],
        dlQuality: AudioQualityTier,
        kbpsTag: String
    ) {
        let avAsset = AVURLAsset(
            url: url,
            options: [
                "AVURLAssetHTTPHeaderFieldsKey": headers,
                AVURLAssetAllowsCellularAccessKey: !wifiOnly
            ]
        )
        let targetBitrate = (track.sourceID == "youtube")
            ? min(dlQuality.targetHLSBitrateBps, 256_000)
            : dlQuality.targetHLSBitrateBps
        let dlOptions: [String: Any] = [AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: targetBitrate]
        guard let task = hlsSession.makeAssetDownloadTask(
            asset: avAsset,
            assetTitle: track.title,
            assetArtworkData: nil,
            options: dlOptions
        ) else {
            failDownload(trackID: track.id, reason: "Не удалось создать HLS-задачу")
            return
        }
        task.taskDescription = kbpsTag.isEmpty ? "\(track.id)|hls" : "\(track.id)|hls|\(kbpsTag)"
        activeTasks[track.id] = task
        task.resume()
    }

    private func startInProcessHLSAssembly(
        track: Track,
        url: URL,
        headers: [String: String],
        dlQuality: AudioQualityTier,
        bitrateKbps: Int?,
        kbpsTag: String
    ) {
        let trackID = track.id
        inProcessTasks[trackID]?.cancel()
        let wifiRequired = wifiOnly

        let task = Task { [weak self] in
            let config = URLSessionConfiguration.default
            config.allowsCellularAccess = !wifiRequired
            config.timeoutIntervalForRequest = 25
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }

            func fetchText(_ targetURL: URL) async throws -> (String, Int) {
                var req = URLRequest(url: targetURL)
                req.allowsCellularAccess = !wifiRequired
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                let (data, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
                guard (200...299).contains(code) else {
                    throw ProviderError.httpStatus(code, "HLS HTTP \(code)")
                }
                return (String(decoding: data, as: UTF8.self), code)
            }

            do {
                let (rootText, _) = try await fetchText(url)
                if rootText.contains("#EXT-X-KEY:") || rootText.contains("#EXT-X-SESSION-KEY:") {
                    await MainActor.run {
                        guard let self = self else { return }
                        self.inProcessTasks.removeValue(forKey: trackID)
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                    }
                    return
                }
                var mediaURL = url
                var mediaText = rootText

                if rootText.contains("#EXT-X-STREAM-INF") {
                    let lines = rootText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                    var variants: [(bw: Int, url: URL)] = []
                    for (idx, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF") {
                        var bw = 128_000
                        if let r = line.range(of: #"BANDWIDTH=(\d+)"#, options: .regularExpression) {
                            let num = line[r].replacingOccurrences(of: "BANDWIDTH=", with: "")
                            bw = Int(num) ?? 128_000
                        }
                        if idx + 1 < lines.count {
                            let next = lines[idx + 1]
                            if !next.isEmpty && !next.hasPrefix("#"),
                               let resolved = URL(string: next, relativeTo: url)?.absoluteURL {
                                variants.append((bw, resolved))
                            }
                        }
                    }
                    if let best = variants.sorted(by: { lhs, rhs in
                        switch dlQuality {
                        case .maximum: return lhs.bw > rhs.bw
                        case .high, .standard:
                            return abs(lhs.bw - dlQuality.targetHLSBitrateBps) < abs(rhs.bw - dlQuality.targetHLSBitrateBps)
                        }
                    }).first {
                        mediaURL = best.url
                        (mediaText, _) = try await fetchText(best.url)
                    }
                }

                if mediaText.contains("#EXT-X-KEY:") || mediaText.contains("#EXT-X-SESSION-KEY:") {
                    await MainActor.run {
                        guard let self = self else { return }
                        self.inProcessTasks.removeValue(forKey: trackID)
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                    }
                    return
                }

                let mediaLines = mediaText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                var initURL: URL?
                var segmentURLs: [URL] = []

                for line in mediaLines where !line.isEmpty {
                    if line.hasPrefix("#EXT-X-MAP:") {
                        if let rx = try? NSRegularExpression(pattern: #"URI="([^"]+)""#),
                           let m = rx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                           let r = Range(m.range(at: 1), in: line),
                           let u = URL(string: String(line[r]), relativeTo: mediaURL)?.absoluteURL {
                            initURL = u
                        }
                    } else if !line.hasPrefix("#") {
                        if let u = URL(string: line, relativeTo: mediaURL)?.absoluteURL {
                            segmentURLs.append(u)
                        }
                    }
                }

                guard !segmentURLs.isEmpty else {
                    await MainActor.run {
                        guard let self = self else { return }
                        self.inProcessTasks.removeValue(forKey: trackID)
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                    }
                    return
                }

                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("hls_asm_\(UUID().uuidString).m4a")
                defer { try? FileManager.default.removeItem(at: tempURL) }
                FileManager.default.createFile(atPath: tempURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: tempURL)

                var totalWritten: Int64 = 0
                var fallbackToAppleHLS = false

                do {
                    if let initU = initURL {
                        var req = URLRequest(url: initU)
                        req.allowsCellularAccess = !wifiRequired
                        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                        let (initData, initResp) = try await session.data(for: req)
                        if let http = initResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                            throw ProviderError.httpStatus(http.statusCode, "HLS init HTTP \(http.statusCode)")
                        }
                        try handle.write(contentsOf: initData)
                        totalWritten += Int64(initData.count)
                    }

                    let totalSegs = max(segmentURLs.count, 1)
                    for (idx, segURL) in segmentURLs.enumerated() {
                        try Task.checkCancellation()
                        var req = URLRequest(url: segURL)
                        req.allowsCellularAccess = !wifiRequired
                        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                        let (segData, segResp) = try await session.data(for: req)
                        if let http = segResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                            throw ProviderError.httpStatus(http.statusCode, "HLS segment HTTP \(http.statusCode)")
                        }
                        if idx == 0 && initURL == nil, let first = segData.first, first == 0x47 {
                            // MPEG-TS segments require AVAssetDownloadTask
                            fallbackToAppleHLS = true
                            break
                        }
                        try handle.write(contentsOf: segData)
                        totalWritten += Int64(segData.count)

                        let ratio = min(max(Double(idx + 1) / Double(totalSegs), 0.05), 0.99)
                        await MainActor.run {
                            guard let self = self, !self.cancelledIDs.contains(trackID) else { return }
                            self.progressStore.setProgress(ratio, for: trackID)
                        }
                    }
                    try handle.close()
                } catch {
                    try? handle.close()
                    throw error
                }

                if fallbackToAppleHLS {
                    await MainActor.run {
                        guard let self = self else { return }
                        self.inProcessTasks.removeValue(forKey: trackID)
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                    }
                    return
                }

                guard totalWritten >= 4096,
                      let validatedExt = StorageManager.shared.validateAudioFileHeader(at: tempURL, expectedExtension: initURL != nil ? "m4a" : "mp3") else {
                    await MainActor.run {
                        guard let self = self else { return }
                        self.inProcessTasks.removeValue(forKey: trackID)
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                    }
                    return
                }

                let saved = try StorageManager.shared.saveAudioFile(from: tempURL, preferredExtension: validatedExt)
                let label = bitrateKbps.map { "\(validatedExt.uppercased()) \($0)k" } ?? validatedExt.uppercased()
                let fallbackContext = HLSFallbackContext(
                    track: track,
                    url: url,
                    headers: headers,
                    dlQuality: dlQuality,
                    kbpsTag: kbpsTag
                )
                await MainActor.run {
                    guard let self = self else { return }
                    self.inProcessTasks.removeValue(forKey: trackID)
                    self.completeDirectDownload(
                        trackID: trackID,
                        relativePath: saved.relativePath,
                        fileSize: saved.fileSize,
                        format: label,
                        hlsFallback: fallbackContext
                    )
                }
            } catch is CancellationError {
                await MainActor.run {
                    self?.inProcessTasks.removeValue(forKey: trackID)
                }
            } catch let err as ProviderError {
                let code: Int?
                if case .httpStatus(let statusCode, _) = err {
                    code = statusCode
                } else {
                    code = nil
                }
                await MainActor.run {
                    guard let self = self else { return }
                    self.inProcessTasks.removeValue(forKey: trackID)
                    self.handleDownloadFailure(trackID: trackID, reason: err.localizedDescription, statusCode: code)
                }
            } catch {
                await MainActor.run {
                    guard let self = self else { return }
                    self.inProcessTasks.removeValue(forKey: trackID)
                    self.handleDownloadFailure(trackID: trackID, reason: error.localizedDescription, statusCode: nil)
                }
            }
        }
        inProcessTasks[trackID] = task
    }

    private func failDownload(trackID: String, reason: String) {
        activeTasks.removeValue(forKey: trackID)
        inProcessTasks.removeValue(forKey: trackID)
        retryWaitTasks.removeValue(forKey: trackID)?.cancel()
        progressStore.removeProgress(for: trackID)
        guard !cancelledIDs.contains(trackID), DatabaseManager.shared.fetchTrack(id: trackID) != nil else {
            return
        }
        DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .failed, error: reason)
        onTrackUpdated?(trackID)
        pumpQueue()
    }
}
