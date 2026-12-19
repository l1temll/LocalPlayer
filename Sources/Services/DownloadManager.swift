import Foundation
import AVFoundation
import CoreMedia
import Combine
import UIKit
import os

// MARK: - Non-isolated Sendable URLSession Delegate for Direct Audio Files (.m4a / .mp3 / .mp4)

private func isCancellationError(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    if let urlErr = error as? URLError, urlErr.code == .cancelled { return true }
    let nsErr = error as NSError
    return nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
}

private func isTransientNetworkError(_ error: Error) -> Bool {
    let urlCode: URLError.Code?
    if let u = error as? URLError {
        urlCode = u.code
    } else {
        let nsErr = error as NSError
        urlCode = nsErr.domain == NSURLErrorDomain ? URLError.Code(rawValue: nsErr.code) : nil
    }
    guard let code = urlCode else { return false }
    switch code {
    case .timedOut,
         .networkConnectionLost,
         .cannotConnectToHost,
         .cannotFindHost,
         .dnsLookupFailed,
         .notConnectedToInternet,
         .resourceUnavailable,
         .internationalRoamingOff,
         .dataNotAllowed:
        return true
    default:
        return false
    }
}

private final class DirectDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lastProgressLock = OSAllocatedUnfairLock(initialState: [String: Double]())

    let onProgress: @Sendable (String, Int, Double) -> Void
    let onFinished: @Sendable (String, Int, String, Int64, String) -> Void
    let onFailed: @Sendable (String, Int, String, Int?, Bool) -> Void
    let onSessionEventsFinished: @Sendable (String) -> Void

    init(
        onProgress: @escaping @Sendable (String, Int, Double) -> Void,
        onFinished: @escaping @Sendable (String, Int, String, Int64, String) -> Void,
        onFailed: @escaping @Sendable (String, Int, String, Int?, Bool) -> Void,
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
        let shouldEmit = lastProgressLock.withLock { map -> Bool in
            if let last = map[meta.trackID], abs(ratio - last) < 0.02 && ratio < 1.0 {
                return false
            }
            map[meta.trackID] = ratio
            return true
        }
        if shouldEmit {
            onProgress(meta.trackID, downloadTask.taskIdentifier, ratio)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let meta = parseDescription(downloadTask) else { return }
        lastProgressLock.withLock { _ = $0.removeValue(forKey: meta.trackID) }
        let taskID = downloadTask.taskIdentifier
        if let http = downloadTask.response as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) {
                onFailed(meta.trackID, taskID, "HTTP \(http.statusCode)", http.statusCode, false)
                return
            }
            if let mime = http.mimeType?.lowercased(),
               (mime.contains("text/html") || mime.contains("application/json") || mime.contains("text/plain")) {
                onFailed(meta.trackID, taskID, "Сервер вернул некорректный тип (\(mime))", http.statusCode, false)
                return
            }
        }

        let tempSize = (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if tempSize < 4096 {
            onFailed(meta.trackID, taskID, "Пустой или повреждённый аудиофайл", nil, false)
            return
        }
        guard let validatedExt = StorageManager.shared.validateAudioFileHeader(at: location, expectedExtension: meta.ext) else {
            onFailed(meta.trackID, taskID, "Файл повреждён или формат не поддерживается iOS", nil, false)
            return
        }

        do {
            let saved = try StorageManager.shared.saveAudioFile(from: location, preferredExtension: validatedExt)
            let label = meta.bitrateKbps.map { "\(validatedExt.uppercased()) \($0)k" } ?? validatedExt.uppercased()
            onFinished(meta.trackID, taskID, saved.relativePath, saved.fileSize, label)
        } catch {
            onFailed(meta.trackID, taskID, error.localizedDescription, nil, false)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let meta = parseDescription(task) else { return }
        lastProgressLock.withLock { _ = $0.removeValue(forKey: meta.trackID) }
        guard let error = error else { return }
        if isCancellationError(error) { return }
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        onFailed(meta.trackID, task.taskIdentifier, error.localizedDescription, statusCode, isTransientNetworkError(error))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier ?? ""
        onSessionEventsFinished(identifier)
    }
}

// MARK: - Non-isolated Sendable AVAssetDownloadDelegate for Offline HLS (.movpkg)

private final class HLSDownloadDelegate: NSObject, AVAssetDownloadDelegate, @unchecked Sendable {
    private struct SavedHLSMeta: Sendable {
        let bookmark: Data
        let relativeHomePath: String?
        let size: Int64
    }

    private let savedByTaskID = OSAllocatedUnfairLock(initialState: [Int: SavedHLSMeta]())
    private let lastProgressLock = OSAllocatedUnfairLock(initialState: [String: Double]())

    let onProgress: @Sendable (String, Int, Double) -> Void
    let onFinished: @Sendable (String, Int, Data, String?, Int64, String) -> Void
    let onFailed: @Sendable (String, Int, String, Int?, Bool) -> Void
    let onSessionEventsFinished: @Sendable (String) -> Void

    init(
        onProgress: @escaping @Sendable (String, Int, Double) -> Void,
        onFinished: @escaping @Sendable (String, Int, Data, String?, Int64, String) -> Void,
        onFailed: @escaping @Sendable (String, Int, String, Int?, Bool) -> Void,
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
        let shouldEmit = lastProgressLock.withLock { map -> Bool in
            if let last = map[tid], abs(ratio - last) < 0.02 && ratio < 1.0 {
                return false
            }
            map[tid] = ratio
            return true
        }
        if shouldEmit {
            onProgress(tid, assetDownloadTask.taskIdentifier, ratio)
        }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        guard let bookmark = StorageManager.shared.makeHLSBookmark(for: location) else {
            try? FileManager.default.removeItem(at: location)
            return
        }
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

        guard let tid = trackID(from: task) else {
            if let saved = saved,
               let resolved = StorageManager.shared.resolveHLSAsset(bookmarkData: saved.bookmark, fallbackRelativePath: saved.relativeHomePath) {
                try? FileManager.default.removeItem(at: resolved.url)
            }
            return
        }
        lastProgressLock.withLock { _ = $0.removeValue(forKey: tid) }
        if let error = error {
            if isCancellationError(error) {
                if let saved = saved,
                   let resolved = StorageManager.shared.resolveHLSAsset(bookmarkData: saved.bookmark, fallbackRelativePath: saved.relativeHomePath) {
                    try? FileManager.default.removeItem(at: resolved.url)
                }
                return
            }
            let statusCode = (task.response as? HTTPURLResponse)?.statusCode
            onFailed(tid, task.taskIdentifier, error.localizedDescription, statusCode, isTransientNetworkError(error))
            return
        }
        if let saved = saved {
            onFinished(tid, task.taskIdentifier, saved.bookmark, saved.relativeHomePath, saved.size, formatLabel(from: task))
        } else {
            onFailed(tid, task.taskIdentifier, "HLS пакет не сохранён", nil, false)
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

// MARK: - In-Process Download Progress Delegate

private final class InProcessDownloadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private let observationLock = OSAllocatedUnfairLock<NSKeyValueObservation?>(initialState: nil)
    private let lastReportedLock = OSAllocatedUnfairLock<Double>(initialState: 0)

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
        super.init()
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let obs = task.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            guard let self = self else { return }
            let val = progress.fractionCompleted
            guard val.isFinite, val > 0, val <= 1 else { return }
            let shouldReport = self.lastReportedLock.withLock { last -> Bool in
                if val - last >= 0.02 || val >= 1.0 {
                    last = val
                    return true
                }
                return false
            }
            if shouldReport {
                self.onProgress(val)
            }
        }
        observationLock.withLock { $0 = obs }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        observationLock.withLock { obs in
            obs?.invalidate()
            obs = nil
        }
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
    private var inProcessTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var validatingTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var inProcessFallbackIDs: Set<String> = []
    private var scFallbackTriedIDs: Set<String> = []
    private var hlsFallbackTriedIDs: Set<String> = []
    private let inProcessProgressLock = OSAllocatedUnfairLock(initialState: [String: Double]())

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

    private var bgCompletionHandlers: [String: [() -> Void]] = [:]
    private var bgCompletionTimeouts: [String: Task<Void, Never>] = [:]
    private var pendingBgSessionIDs: Set<String> = []
    private var resolveBgTaskID: UIBackgroundTaskIdentifier = .invalid
    private var silentKeepAlivePlayer: AVAudioPlayer?
    private var isSilentKeepAliveRunning: Bool = false
    private var hasQueuedTracksInDB: Bool = false
    private var pumpTask: Task<Void, Never>?

    private static let hlsBandwidthRegex = try? NSRegularExpression(pattern: #"BANDWIDTH=(\d+)"#, options: [.caseInsensitive])
    private static let hlsMapURIRegex = try? NSRegularExpression(pattern: #"URI="([^"]+)""#)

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
        Task.detached(priority: .utility) { [weak self] in
            Self.sweepStaleTempFiles(olderThan: 3600)
            let hasQueued = !DatabaseManager.shared.fetchTracks(byDownloadStates: [.queued]).isEmpty
            await MainActor.run { [weak self] in
                self?.hasQueuedTracksInDB = hasQueued
                self?.syncBackgroundKeepAliveState()
            }
        }
    }

    nonisolated private static func sweepStaleTempFiles(olderThan maxAge: TimeInterval) {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
        guard let entries = try? fm.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-maxAge)
        for item in entries {
            let name = item.lastPathComponent
            guard name.hasPrefix("inproc_") || name.hasPrefix("hls_asm_") else { continue }
            let vals = try? item.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            let modified = vals?.contentModificationDate ?? vals?.creationDate ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }

    nonisolated private func shouldReportProgress(_ ratio: Double, for trackID: String) -> Bool {
        inProcessProgressLock.withLock { map -> Bool in
            if let last = map[trackID], abs(ratio - last) < 0.02 && ratio < 1.0 {
                return false
            }
            map[trackID] = ratio
            return true
        }
    }

    nonisolated private func clearProgressThrottle(for trackID: String) {
        inProcessProgressLock.withLock { _ = $0.removeValue(forKey: trackID) }
    }

    private func consumeInProcessTask(trackID: String, token: UUID) -> Bool {
        guard inProcessTasks[trackID]?.token == token else { return false }
        inProcessTasks.removeValue(forKey: trackID)
        clearProgressThrottle(for: trackID)
        return true
    }

    private func refreshHasQueuedTracksInDB() {
        Task.detached(priority: .utility) { [weak self] in
            let hasQueued = !DatabaseManager.shared.fetchTracks(byDownloadStates: [.queued]).isEmpty
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.hasQueuedTracksInDB = hasQueued
                self.syncBackgroundKeepAliveState()
            }
        }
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
        let isBackground = UIApplication.shared.applicationState != .active
        let playerPlaying = AudioPlayerManager.shared.isPlaying
        let canUseNetwork = NetworkMonitor.shared.isConnected && (!wifiOnly || NetworkMonitor.shared.isWiFi)

        let shouldKeepAlive = backgroundDownloadKeepAlive && !isPaused && isBackground && canUseNetwork && (hasActiveWork || hasQueuedTracksInDB) && !playerPlaying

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
            onProgress: { [weak self] trackID, taskID, progress in
                Task { @MainActor [weak self] in
                    guard let self = self, !self.cancelledIDs.contains(trackID) else { return }
                    if let active = self.activeTasks[trackID], active.taskIdentifier != taskID { return }
                    self.progressStore.setProgress(progress, for: trackID)
                }
            },
            onFinished: { [weak self] trackID, taskID, relativePath, fileSize, format in
                Task { @MainActor [weak self] in
                    self?.completeDirectDownload(trackID: trackID, relativePath: relativePath, fileSize: fileSize, format: format, sourceTaskIdentifier: taskID)
                }
            },
            onFailed: { [weak self] trackID, taskID, reason, statusCode, isTransient in
                Task { @MainActor [weak self] in
                    self?.handleDownloadFailure(trackID: trackID, reason: reason, statusCode: statusCode, isTransient: isTransient, sourceTaskIdentifier: taskID)
                }
            },
            onSessionEventsFinished: { [weak self] identifier in
                Task { @MainActor [weak self] in
                    self?.markBackgroundSessionEventsDelivered(identifier: identifier)
                }
            }
        )

        let hDelegate = HLSDownloadDelegate(
            onProgress: { [weak self] trackID, taskID, progress in
                Task { @MainActor [weak self] in
                    guard let self = self, !self.cancelledIDs.contains(trackID) else { return }
                    if let active = self.activeTasks[trackID], active.taskIdentifier != taskID { return }
                    self.progressStore.setProgress(progress, for: trackID)
                }
            },
            onFinished: { [weak self] trackID, taskID, bookmark, relHomePath, size, format in
                Task { @MainActor [weak self] in
                    self?.completeHLSDownload(trackID: trackID, bookmark: bookmark, relativeHomePath: relHomePath, size: size, format: format, sourceTaskIdentifier: taskID)
                }
            },
            onFailed: { [weak self] trackID, taskID, reason, statusCode, isTransient in
                Task { @MainActor [weak self] in
                    self?.handleDownloadFailure(trackID: trackID, reason: reason, statusCode: statusCode, isTransient: isTransient, sourceTaskIdentifier: taskID)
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
        directConfig.timeoutIntervalForRequest = 30
        self.directSession = URLSession(configuration: directConfig, delegate: dDelegate, delegateQueue: nil)

        let hlsConfig = URLSessionConfiguration.background(withIdentifier: "\(bundlePrefix).hlsdownload")
        hlsConfig.isDiscretionary = false
        hlsConfig.sessionSendsLaunchEvents = true
        self.hlsSession = AVAssetDownloadURLSession(configuration: hlsConfig, assetDownloadDelegate: hDelegate, delegateQueue: nil)
    }

    // MARK: - Background URLSession Lifecycle

    func handleBackgroundSessionEvents(identifier: String, completionHandler: @escaping () -> Void) {
        bgCompletionHandlers[identifier, default: []].append(completionHandler)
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
        if resolvingTasks.isEmpty && validatingTasks.isEmpty && inProcessTasks.isEmpty {
            finishBackgroundSession(identifier: identifier)
        } else {
            pendingBgSessionIDs.insert(identifier)
        }
    }

    private func flushPendingBackgroundCompletionsIfReady() {
        guard resolvingTasks.isEmpty && validatingTasks.isEmpty && inProcessTasks.isEmpty else { return }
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
        if let handlers = bgCompletionHandlers.removeValue(forKey: identifier) {
            for handler in handlers {
                handler()
            }
        }
    }

    private func beginResolveBackgroundTaskIfNeeded() {
        guard resolveBgTaskID == .invalid else { return }
        resolveBgTaskID = UIApplication.shared.beginBackgroundTask(withName: "ResolveDownloadURLs") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let idsToRequeue = Array(self.resolvingTasks.keys)
                for (_, entry) in self.resolvingTasks {
                    entry.task.cancel()
                }
                self.resolvingTasks.removeAll()
                for id in idsToRequeue {
                    self.progressStore.removeProgress(for: id)
                }
                if !idsToRequeue.isEmpty {
                    self.hasQueuedTracksInDB = true
                    Task.detached(priority: .utility) {
                        DatabaseManager.shared.batchUpdateDownloadState(trackIDs: idsToRequeue, state: .queued, clearError: false)
                    }
                }
                self.endResolveBackgroundTaskIfNeeded()
                self.syncBackgroundKeepAliveState()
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

        isPaused = false
        hasQueuedTracksInDB = true
        Task.detached(priority: .utility) { [weak self] in
            DatabaseManager.shared.batchUpdateDownloadState(trackIDs: idsToQueue, state: .queued, clearError: true)
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.onBatchLibraryChanged?()
                self.pumpQueue()
            }
        }
    }

    func retryFailed() {
        isPaused = false
        Task.detached(priority: .utility) { [weak self] in
            let failed = DatabaseManager.shared.fetchTracks(byDownloadStates: [.failed])
            DatabaseManager.shared.bulkTransitionDownloadState(from: [.failed], to: .queued, clearError: true)
            if failed.contains(where: { $0.sourceID == "youtube" }) {
                await ProviderRegistry.shared.youtubeMusic.invalidateSessionAfterStream403()
            }
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                for t in failed {
                    self.cancelledIDs.remove(t.id)
                    self.retryCounts.removeValue(forKey: t.id)
                    self.inProcessFallbackIDs.remove(t.id)
                    self.scFallbackTriedIDs.remove(t.id)
                    self.hlsFallbackTriedIDs.remove(t.id)
                    self.retryWaitTasks.removeValue(forKey: t.id)?.cancel()
                }
                if !failed.isEmpty {
                    self.hasQueuedTracksInDB = true
                }
                self.onBatchLibraryChanged?()
                self.pumpQueue()
            }
        }
    }

    @discardableResult
    func requeueLegacyHLSTracks() async -> Int {
        let legacy = await Task.detached(priority: .utility) { () -> [Track] in
            let found = DatabaseManager.shared.fetchAllTracks().filter {
                ($0.hlsBookmarkData != nil || $0.hlsRelativePath != nil) && $0.relativeAudioPath == nil
            }
            for t in found {
                StorageManager.shared.deleteAudio(for: t)
                DatabaseManager.shared.updateDownloadState(trackID: t.id, state: .queued, clearMediaPaths: true)
            }
            return found
        }.value
        guard !legacy.isEmpty else { return 0 }
        for t in legacy {
            cancelledIDs.remove(t.id)
            retryCounts.removeValue(forKey: t.id)
            inProcessFallbackIDs.remove(t.id)
            scFallbackTriedIDs.remove(t.id)
            hlsFallbackTriedIDs.remove(t.id)
            retryWaitTasks.removeValue(forKey: t.id)?.cancel()
        }
        hasQueuedTracksInDB = true
        onBatchLibraryChanged?()
        isPaused = false
        pumpQueue()
        return legacy.count
    }

    func pauseAll() {
        isPaused = true
        pumpTask?.cancel()
        pumpTask = nil
        let activeIDs = Array(Set(Array(activeTasks.keys) + Array(resolvingTasks.keys) + Array(inProcessTasks.keys) + Array(validatingTasks.keys)))
        for (_, entry) in resolvingTasks {
            entry.task.cancel()
        }
        for (_, task) in activeTasks {
            task.cancel()
        }
        for (_, entry) in inProcessTasks {
            entry.task.cancel()
        }
        for (_, entry) in validatingTasks {
            entry.task.cancel()
        }
        for (_, task) in retryWaitTasks {
            task.cancel()
        }
        resolvingTasks.removeAll()
        activeTasks.removeAll()
        inProcessTasks.removeAll()
        validatingTasks.removeAll()
        retryWaitTasks.removeAll()
        inProcessProgressLock.withLock { $0.removeAll() }
        progressStore.clearAll()
        if !activeIDs.isEmpty {
            hasQueuedTracksInDB = true
            Task.detached(priority: .utility) { [weak self] in
                DatabaseManager.shared.batchUpdateDownloadState(trackIDs: activeIDs, state: .queued, clearError: false)
                await MainActor.run { [weak self] in
                    self?.onBatchLibraryChanged?()
                }
            }
        }
        flushPendingBackgroundCompletionsIfReady()
        syncBackgroundKeepAliveState()
        onBatchLibraryChanged?()
    }

    func resumeAll() {
        isPaused = false
        cancelledIDs.removeAll()
        pumpQueue()
    }

    func cancelAndClearQueue() {
        isPaused = true
        pumpTask?.cancel()
        pumpTask = nil
        hasQueuedTracksInDB = false
        let allActiveIDs = Set(Array(activeTasks.keys) + Array(resolvingTasks.keys) + Array(inProcessTasks.keys) + Array(validatingTasks.keys) + Array(retryWaitTasks.keys))
        cancelledIDs.formUnion(allActiveIDs)
        for (_, entry) in resolvingTasks {
            entry.task.cancel()
        }
        for (_, task) in activeTasks {
            task.cancel()
        }
        for (_, entry) in inProcessTasks {
            entry.task.cancel()
        }
        for (_, entry) in validatingTasks {
            entry.task.cancel()
        }
        for (_, task) in retryWaitTasks {
            task.cancel()
        }
        resolvingTasks.removeAll()
        activeTasks.removeAll()
        inProcessTasks.removeAll()
        validatingTasks.removeAll()
        retryWaitTasks.removeAll()
        inProcessProgressLock.withLock { $0.removeAll() }
        progressStore.clearAll()
        retryCounts.removeAll()
        inProcessFallbackIDs.removeAll()
        scFallbackTriedIDs.removeAll()
        hlsFallbackTriedIDs.removeAll()

        flushPendingBackgroundCompletionsIfReady()
        syncBackgroundKeepAliveState()
        onBatchLibraryChanged?()
        Task.detached(priority: .utility) { [weak self] in
            DatabaseManager.shared.bulkTransitionDownloadState(from: [.queued, .downloading], to: .notDownloaded, clearError: true)
            await MainActor.run { [weak self] in
                self?.onBatchLibraryChanged?()
            }
        }
    }

    func cancelDownload(trackID: String) {
        cancelledIDs.insert(trackID)
        if let entry = resolvingTasks.removeValue(forKey: trackID) {
            entry.task.cancel()
        }
        if let task = activeTasks.removeValue(forKey: trackID) {
            task.cancel()
        }
        if let entry = inProcessTasks.removeValue(forKey: trackID) {
            entry.task.cancel()
        }
        if let entry = validatingTasks.removeValue(forKey: trackID) {
            entry.task.cancel()
        }
        if let task = retryWaitTasks.removeValue(forKey: trackID) {
            task.cancel()
        }
        clearProgressThrottle(for: trackID)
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
        Task.detached(priority: .utility) { [weak self] in
            DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .notDownloaded, error: nil)
            let hasQueued = !DatabaseManager.shared.fetchTracks(byDownloadStates: [.queued]).isEmpty
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.hasQueuedTracksInDB = hasQueued
                self.onTrackUpdated?(trackID)
                self.syncBackgroundKeepAliveState()
            }
        }
    }

    func removeOfflineCopy(for track: Track) {
        cancelDownload(trackID: track.id)
        let tid = track.id
        Task.detached(priority: .utility) { [weak self] in
            StorageManager.shared.deleteAudio(for: track)
            DatabaseManager.shared.updateDownloadState(trackID: tid, state: .notDownloaded, clearMediaPaths: true)
            let hasQueued = !DatabaseManager.shared.fetchTracks(byDownloadStates: [.queued]).isEmpty
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.hasQueuedTracksInDB = hasQueued
                self.onTrackUpdated?(tid)
                self.syncBackgroundKeepAliveState()
            }
        }
    }

    func removeOfflineCopies(for tracks: [Track]) async -> (count: Int, freedBytes: Int64) {
        let streamingTracks = tracks.filter { $0.sourceID != "local" }
        guard !streamingTracks.isEmpty else { return (0, 0) }
        for t in streamingTracks {
            cancelDownload(trackID: t.id)
        }

        let result = await Task.detached(priority: .utility) { () -> (Int, Int64, Bool) in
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
            let hasQueued = !DatabaseManager.shared.fetchTracks(byDownloadStates: [.queued]).isEmpty
            return (count, freed, hasQueued)
        }.value

        hasQueuedTracksInDB = result.2
        onBatchLibraryChanged?()
        syncBackgroundKeepAliveState()
        return (result.0, result.1)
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
        syncBackgroundKeepAliveState()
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

        let slotsUsed = activeTasks.count + resolvingTasks.count + inProcessTasks.count + validatingTasks.count + retryWaitTasks.count
        guard maxConcurrentDownloads - slotsUsed > 0 else { return }

        pumpTask?.cancel()
        pumpTask = Task.detached(priority: .utility) { [weak self] in
            let freeBytes = StorageManager.shared.availableDeviceBytes()
            if freeBytes > 0 && freeBytes < 150 * 1024 * 1024 {
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    self.isPaused = true
                    self.lastStatusMessage = "Недостаточно свободного места на iPhone"
                    self.syncBackgroundKeepAliveState()
                }
                return
            }

            let queued = DatabaseManager.shared.fetchTracks(byDownloadStates: [.queued])
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self = self, !self.isPaused else { return }
                self.hasQueuedTracksInDB = !queued.isEmpty
                guard NetworkMonitor.shared.isConnected else {
                    self.lastStatusMessage = "Нет подключения к интернету"
                    self.syncBackgroundKeepAliveState()
                    return
                }
                if self.wifiOnly && !NetworkMonitor.shared.isWiFi {
                    self.lastStatusMessage = "Ожидание Wi-Fi (включено в настройках)"
                    self.syncBackgroundKeepAliveState()
                    return
                }

                self.lastStatusMessage = nil
                let currentSlotsUsed = self.activeTasks.count + self.resolvingTasks.count + self.inProcessTasks.count + self.validatingTasks.count + self.retryWaitTasks.count
                let availableSlots = self.maxConcurrentDownloads - currentSlotsUsed
                guard availableSlots > 0 else {
                    self.syncBackgroundKeepAliveState()
                    return
                }

                let batch = queued
                    .filter {
                        self.activeTasks[$0.id] == nil &&
                        self.resolvingTasks[$0.id] == nil &&
                        self.inProcessTasks[$0.id] == nil &&
                        self.validatingTasks[$0.id] == nil &&
                        self.retryWaitTasks[$0.id] == nil &&
                        !self.cancelledIDs.contains($0.id)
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
                    self.startDownload(for: track, initialDelayNs: delayNs)
                }
                self.syncBackgroundKeepAliveState()
            }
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
        onTrackUpdated?(track.id)
        beginResolveBackgroundTaskIfNeeded()

        let task = Task.detached(priority: .utility) { [weak self] in
            let canStart = await MainActor.run { [weak self] () -> Bool in
                guard let self = self else { return false }
                guard self.resolvingTasks[track.id]?.token == launchToken else { return false }
                guard !self.cancelledIDs.contains(track.id), !self.isPaused else {
                    self.resolvingTasks.removeValue(forKey: track.id)
                    self.progressStore.removeProgress(for: track.id)
                    self.flushPendingBackgroundCompletionsIfReady()
                    self.syncBackgroundKeepAliveState()
                    return false
                }
                return true
            }
            guard canStart else { return }

            DatabaseManager.shared.updateDownloadState(trackID: track.id, state: .downloading, error: nil)
            do {
                if initialDelayNs > 0 {
                    try await Task.sleep(nanoseconds: initialDelayNs)
                    try Task.checkCancellation()
                }
                if track.relativeArtworkPath == nil, let artStr = track.artworkRemoteURL, let artURL = URL(string: artStr) {
                    let allowArtPrefetch = await MainActor.run { [weak self] () -> Bool in
                        guard let self = self else { return false }
                        return NetworkMonitor.shared.isConnected && (!self.wifiOnly || NetworkMonitor.shared.isWiFi)
                    }
                    if allowArtPrefetch {
                        Task.detached(priority: .utility) {
                            var artReq = URLRequest(url: artURL)
                            artReq.timeoutInterval = 15
                            guard let (data, resp) = try? await URLSession.shared.data(for: artReq),
                                  let http = resp as? HTTPURLResponse,
                                  (200...299).contains(http.statusCode),
                                  !data.isEmpty,
                                  let relPath = StorageManager.shared.saveDownsampledArtwork(data: data, trackID: track.id) else {
                                return
                            }
                            DatabaseManager.shared.updateArtworkPath(trackID: track.id, relativeArtworkPath: relPath)
                        }
                    }
                }

                let remoteURL = track.remoteURL.flatMap { URL(string: $0) }
                let dlQuality = ProviderRegistry.shared.audioQualitySettings.downloadQuality
                let asset: PlaybackAsset
                do {
                    asset = try await provider.resolvePlaybackAsset(trackID: track.remoteID, remoteURL: remoteURL, preferredQuality: dlQuality)
                } catch let resolveErr {
                    if isCancellationError(resolveErr) {
                        throw CancellationError()
                    }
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

                let isStillDownloading = DatabaseManager.shared.fetchTrackDownloadState(id: track.id) == .downloading
                let pausedOnMain: Bool = await MainActor.run { [weak self] in
                    guard let self = self else { return true }
                    guard self.resolvingTasks[track.id]?.token == launchToken else { return false }
                    self.resolvingTasks.removeValue(forKey: track.id)
                    defer { self.flushPendingBackgroundCompletionsIfReady() }

                    if self.cancelledIDs.contains(track.id) || !isStillDownloading {
                        self.progressStore.removeProgress(for: track.id)
                        self.syncBackgroundKeepAliveState()
                        return false
                    }
                    if self.isPaused {
                        self.progressStore.removeProgress(for: track.id)
                        self.hasQueuedTracksInDB = true
                        self.syncBackgroundKeepAliveState()
                        return true
                    }
                    self.dispatchResolvedDownload(track: track, asset: asset)
                    return false
                }
                if pausedOnMain {
                    DatabaseManager.shared.updateDownloadState(trackID: track.id, state: .queued)
                    await MainActor.run { [weak self] in
                        self?.onTrackUpdated?(track.id)
                    }
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    if self.resolvingTasks[track.id]?.token == launchToken {
                        self.resolvingTasks.removeValue(forKey: track.id)
                        self.progressStore.removeProgress(for: track.id)
                    }
                    self.flushPendingBackgroundCompletionsIfReady()
                    self.syncBackgroundKeepAliveState()
                }
            } catch {
                let isStillDownloading = DatabaseManager.shared.fetchTrackDownloadState(id: track.id) == .downloading
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    guard self.resolvingTasks[track.id]?.token == launchToken else { return }
                    self.resolvingTasks.removeValue(forKey: track.id)
                    defer { self.flushPendingBackgroundCompletionsIfReady() }

                    if self.cancelledIDs.contains(track.id) || self.isPaused || !isStillDownloading {
                        self.progressStore.removeProgress(for: track.id)
                        self.syncBackgroundKeepAliveState()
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
            progressStore.removeProgress(for: track.id)
            Task.detached(priority: .utility) { [weak self] in
                DatabaseManager.shared.updateDownloadState(trackID: track.id, state: .downloaded)
                await MainActor.run { [weak self] in
                    self?.onTrackUpdated?(track.id)
                    self?.pumpQueue()
                }
            }
        }
    }

    private func startInProcessDirectDownload(
        trackID: String,
        url: URL,
        headers: [String: String],
        ext: String,
        bitrateKbps: Int?
    ) {
        inProcessTasks[trackID]?.task.cancel()
        let launchToken = UUID()
        let wifiRequired = wifiOnly
        let task = Task.detached(priority: .utility) { [weak self] in
            let config = URLSessionConfiguration.default
            config.allowsCellularAccess = !wifiRequired
            config.timeoutIntervalForRequest = 30
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }

            var req = URLRequest(url: url)
            req.allowsCellularAccess = !wifiRequired
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

            let progressDelegate = InProcessDownloadProgressDelegate { [weak self] ratio in
                Task { @MainActor [weak self] in
                    guard let self = self,
                          !self.cancelledIDs.contains(trackID),
                          self.inProcessTasks[trackID]?.token == launchToken else { return }
                    self.progressStore.setProgress(ratio, for: trackID)
                }
            }

            do {
                let (downloadedTempURL, response) = try await session.download(for: req, delegate: progressDelegate)
                var cleanupDownloadedTemp = true
                defer {
                    if cleanupDownloadedTemp {
                        try? FileManager.default.removeItem(at: downloadedTempURL)
                    }
                }

                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 403 {
                        try? FileManager.default.removeItem(at: downloadedTempURL)
                        cleanupDownloadedTemp = false

                        let rangeTempURL = FileManager.default.temporaryDirectory
                            .appendingPathComponent("inproc_\(UUID().uuidString).\(ext)")
                        defer { try? FileManager.default.removeItem(at: rangeTempURL) }

                        let rangeResult = try await self?.downloadInRangesToTempFile(
                            session: session,
                            trackID: trackID,
                            launchToken: launchToken,
                            url: url,
                            headers: headers,
                            wifiRequired: wifiRequired,
                            tempURL: rangeTempURL
                        ) ?? .failed(nil, "Отменено")
                        switch rangeResult {
                        case .success(let written):
                            guard written >= 4096,
                                  let validatedExt = StorageManager.shared.validateAudioFileHeader(at: rangeTempURL, expectedExtension: ext) else {
                                await MainActor.run { [weak self] in
                                    guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                                    self.handleDownloadFailure(trackID: trackID, reason: "Файл повреждён или не поддерживается iOS", statusCode: nil)
                                    self.flushPendingBackgroundCompletionsIfReady()
                                }
                                return
                            }
                            let saved = try StorageManager.shared.saveAudioFile(from: rangeTempURL, preferredExtension: validatedExt)
                            let label = bitrateKbps.map { "\(validatedExt.uppercased()) \($0)k" } ?? validatedExt.uppercased()
                            let accepted = await MainActor.run { [weak self] () -> Bool in
                                guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return false }
                                self.completeDirectDownload(trackID: trackID, relativePath: saved.relativePath, fileSize: saved.fileSize, format: label)
                                return true
                            }
                            if !accepted {
                                StorageManager.shared.deleteAudioFile(relativePath: saved.relativePath)
                            }
                            return
                        case .failed(let code, let msg):
                            await MainActor.run { [weak self] in
                                guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                                self.handleDownloadFailure(trackID: trackID, reason: msg, statusCode: code)
                                self.flushPendingBackgroundCompletionsIfReady()
                            }
                            return
                        }
                    }
                    if !(200...299).contains(http.statusCode) {
                        await MainActor.run { [weak self] in
                            guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                            self.handleDownloadFailure(trackID: trackID, reason: "HTTP \(http.statusCode)", statusCode: http.statusCode)
                            self.flushPendingBackgroundCompletionsIfReady()
                        }
                        return
                    }
                    if let mime = http.mimeType?.lowercased(),
                       (mime.contains("text/html") || mime.contains("application/json") || mime.contains("text/plain")) {
                        await MainActor.run { [weak self] in
                            guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                            self.handleDownloadFailure(trackID: trackID, reason: "Сервер вернул некорректный тип (\(mime))", statusCode: http.statusCode)
                            self.flushPendingBackgroundCompletionsIfReady()
                        }
                        return
                    }
                }

                try Task.checkCancellation()
                let tempSize = (try? downloadedTempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard tempSize >= 4096 else {
                    await MainActor.run { [weak self] in
                        guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                        self.handleDownloadFailure(trackID: trackID, reason: "Пустой или повреждённый аудиофайл", statusCode: nil)
                        self.flushPendingBackgroundCompletionsIfReady()
                    }
                    return
                }

                guard let validatedExt = StorageManager.shared.validateAudioFileHeader(at: downloadedTempURL, expectedExtension: ext) else {
                    await MainActor.run { [weak self] in
                        guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                        self.handleDownloadFailure(trackID: trackID, reason: "Файл повреждён или формат не поддерживается iOS", statusCode: nil)
                        self.flushPendingBackgroundCompletionsIfReady()
                    }
                    return
                }

                let saved = try StorageManager.shared.saveAudioFile(from: downloadedTempURL, preferredExtension: validatedExt)
                cleanupDownloadedTemp = false
                let label = bitrateKbps.map { "\(validatedExt.uppercased()) \($0)k" } ?? validatedExt.uppercased()
                let accepted = await MainActor.run { [weak self] () -> Bool in
                    guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return false }
                    self.completeDirectDownload(trackID: trackID, relativePath: saved.relativePath, fileSize: saved.fileSize, format: label)
                    return true
                }
                if !accepted {
                    StorageManager.shared.deleteAudioFile(relativePath: saved.relativePath)
                }
            } catch {
                if isCancellationError(error) {
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        if self.consumeInProcessTask(trackID: trackID, token: launchToken) {
                            self.progressStore.removeProgress(for: trackID)
                        }
                        self.flushPendingBackgroundCompletionsIfReady()
                        self.syncBackgroundKeepAliveState()
                    }
                    return
                }
                let transient = isTransientNetworkError(error)
                await MainActor.run { [weak self] in
                    guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                    self.handleDownloadFailure(trackID: trackID, reason: error.localizedDescription, statusCode: nil, isTransient: transient)
                    self.flushPendingBackgroundCompletionsIfReady()
                }
            }
        }
        inProcessTasks[trackID] = (launchToken, task)
    }

    private func completeDirectDownload(
        trackID: String,
        relativePath: String,
        fileSize: Int64,
        format: String,
        sourceTaskIdentifier: Int? = nil,
        hlsFallback: HLSFallbackContext? = nil
    ) {
        if let tid = sourceTaskIdentifier, let active = activeTasks[trackID], active.taskIdentifier != tid {
            Task.detached(priority: .utility) {
                StorageManager.shared.deleteAudioFile(relativePath: relativePath)
            }
            return
        }

        activeTasks.removeValue(forKey: trackID)
        inProcessTasks.removeValue(forKey: trackID)
        clearProgressThrottle(for: trackID)
        progressStore.removeProgress(for: trackID)

        if cancelledIDs.contains(trackID) || isPaused {
            let wasPaused = isPaused && !cancelledIDs.contains(trackID)
            Task.detached(priority: .utility) { [weak self] in
                StorageManager.shared.deleteAudioFile(relativePath: relativePath)
                if wasPaused, DatabaseManager.shared.fetchTrack(id: trackID) != nil {
                    DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .queued, error: nil)
                }
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    if wasPaused { self.hasQueuedTracksInDB = true }
                    self.flushPendingBackgroundCompletionsIfReady()
                    self.syncBackgroundKeepAliveState()
                    self.pumpQueue()
                }
            }
            return
        }

        let fileURL = StorageManager.shared.resolveAudioURL(relativePath: relativePath)
        let ext = fileURL.pathExtension
        let valToken = UUID()
        validatingTasks[trackID]?.task.cancel()
        let valTask = Task.detached(priority: .utility) { [weak self] in
            if DatabaseManager.shared.fetchTrack(id: trackID) == nil {
                StorageManager.shared.deleteAudioFile(relativePath: relativePath)
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    if self.validatingTasks[trackID]?.token == valToken {
                        self.validatingTasks.removeValue(forKey: trackID)
                    }
                    self.flushPendingBackgroundCompletionsIfReady()
                    self.syncBackgroundKeepAliveState()
                    self.pumpQueue()
                }
                return
            }

            let validationError = await StorageManager.validateAudioDecodability(at: fileURL, fileExtension: ext)
            if let validationError {
                StorageManager.shared.deleteAudioFile(relativePath: relativePath)
                await MainActor.run { [weak self] in
                    guard let self = self, self.validatingTasks[trackID]?.token == valToken else { return }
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
                        self.flushPendingBackgroundCompletionsIfReady()
                        return
                    }
                    self.handleDownloadFailure(trackID: trackID, reason: validationError, statusCode: nil)
                    self.flushPendingBackgroundCompletionsIfReady()
                }
                return
            }

            let shouldAbort = await MainActor.run { [weak self] () -> (abort: Bool, requeue: Bool) in
                guard let self = self else { return (true, false) }
                guard self.validatingTasks[trackID]?.token == valToken else { return (true, false) }
                if self.cancelledIDs.contains(trackID) || Task.isCancelled { return (true, false) }
                if self.isPaused { return (true, true) }
                return (false, false)
            }
            if shouldAbort.abort || DatabaseManager.shared.fetchTrack(id: trackID) == nil {
                StorageManager.shared.deleteAudioFile(relativePath: relativePath)
                if shouldAbort.requeue, DatabaseManager.shared.fetchTrack(id: trackID) != nil {
                    DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .queued, error: nil)
                }
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    if self.validatingTasks[trackID]?.token == valToken {
                        self.validatingTasks.removeValue(forKey: trackID)
                    }
                    if shouldAbort.requeue { self.hasQueuedTracksInDB = true }
                    self.flushPendingBackgroundCompletionsIfReady()
                    self.syncBackgroundKeepAliveState()
                    self.pumpQueue()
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
            LoudnessAnalyzer.shared.analyzeTrackIfNeeded(trackID: trackID, relativeAudioPath: relativePath)
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                if self.validatingTasks[trackID]?.token == valToken {
                    self.validatingTasks.removeValue(forKey: trackID)
                }
                self.retryCounts.removeValue(forKey: trackID)
                self.inProcessFallbackIDs.remove(trackID)
                self.scFallbackTriedIDs.remove(trackID)
                self.hlsFallbackTriedIDs.remove(trackID)
                self.onTrackUpdated?(trackID)
                self.flushPendingBackgroundCompletionsIfReady()
                self.syncBackgroundKeepAliveState()
                self.pumpQueue()
            }
        }
        validatingTasks[trackID] = (valToken, valTask)
    }

    private func completeHLSDownload(
        trackID: String,
        bookmark: Data,
        relativeHomePath: String?,
        size: Int64,
        format: String,
        sourceTaskIdentifier: Int? = nil
    ) {
        if let tid = sourceTaskIdentifier, let active = activeTasks[trackID], active.taskIdentifier != tid {
            Task.detached(priority: .utility) {
                if let resolved = StorageManager.shared.resolveHLSAsset(bookmarkData: bookmark, fallbackRelativePath: relativeHomePath) {
                    try? FileManager.default.removeItem(at: resolved.url)
                }
            }
            return
        }

        activeTasks.removeValue(forKey: trackID)
        clearProgressThrottle(for: trackID)
        progressStore.removeProgress(for: trackID)

        if cancelledIDs.contains(trackID) || isPaused {
            let wasPaused = isPaused && !cancelledIDs.contains(trackID)
            Task.detached(priority: .utility) { [weak self] in
                if let resolved = StorageManager.shared.resolveHLSAsset(bookmarkData: bookmark, fallbackRelativePath: relativeHomePath) {
                    try? FileManager.default.removeItem(at: resolved.url)
                }
                if wasPaused, DatabaseManager.shared.fetchTrack(id: trackID) != nil {
                    DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .queued, error: nil)
                }
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    if wasPaused { self.hasQueuedTracksInDB = true }
                    self.flushPendingBackgroundCompletionsIfReady()
                    self.syncBackgroundKeepAliveState()
                    self.pumpQueue()
                }
            }
            return
        }

        let valToken = UUID()
        validatingTasks[trackID]?.task.cancel()
        let valTask = Task.detached(priority: .utility) { [weak self] in
            guard let resolved = StorageManager.shared.resolveHLSAsset(bookmarkData: bookmark, fallbackRelativePath: relativeHomePath) else {
                await MainActor.run { [weak self] in
                    guard let self = self, self.validatingTasks[trackID]?.token == valToken else { return }
                    self.validatingTasks.removeValue(forKey: trackID)
                    self.handleDownloadFailure(trackID: trackID, reason: "HLS пакет недоступен на диске", statusCode: nil)
                    self.flushPendingBackgroundCompletionsIfReady()
                }
                return
            }

            if DatabaseManager.shared.fetchTrack(id: trackID) == nil {
                try? FileManager.default.removeItem(at: resolved.url)
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    if self.validatingTasks[trackID]?.token == valToken {
                        self.validatingTasks.removeValue(forKey: trackID)
                    }
                    self.flushPendingBackgroundCompletionsIfReady()
                    self.syncBackgroundKeepAliveState()
                    self.pumpQueue()
                }
                return
            }

            let validationError = await StorageManager.validateAudioDecodability(at: resolved.url, fileExtension: "movpkg")
            if let validationError {
                try? FileManager.default.removeItem(at: resolved.url)
                await MainActor.run { [weak self] in
                    guard let self = self, self.validatingTasks[trackID]?.token == valToken else { return }
                    self.validatingTasks.removeValue(forKey: trackID)
                    self.handleDownloadFailure(trackID: trackID, reason: validationError, statusCode: nil)
                    self.flushPendingBackgroundCompletionsIfReady()
                }
                return
            }

            let shouldAbort = await MainActor.run { [weak self] () -> (abort: Bool, requeue: Bool) in
                guard let self = self else { return (true, false) }
                guard self.validatingTasks[trackID]?.token == valToken else { return (true, false) }
                if self.cancelledIDs.contains(trackID) || Task.isCancelled { return (true, false) }
                if self.isPaused { return (true, true) }
                return (false, false)
            }
            if shouldAbort.abort || DatabaseManager.shared.fetchTrack(id: trackID) == nil {
                try? FileManager.default.removeItem(at: resolved.url)
                if shouldAbort.requeue, DatabaseManager.shared.fetchTrack(id: trackID) != nil {
                    DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .queued, error: nil)
                }
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    if self.validatingTasks[trackID]?.token == valToken {
                        self.validatingTasks.removeValue(forKey: trackID)
                    }
                    if shouldAbort.requeue { self.hasQueuedTracksInDB = true }
                    self.flushPendingBackgroundCompletionsIfReady()
                    self.syncBackgroundKeepAliveState()
                    self.pumpQueue()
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
                if self.validatingTasks[trackID]?.token == valToken {
                    self.validatingTasks.removeValue(forKey: trackID)
                }
                self.retryCounts.removeValue(forKey: trackID)
                self.inProcessFallbackIDs.remove(trackID)
                self.scFallbackTriedIDs.remove(trackID)
                self.hlsFallbackTriedIDs.remove(trackID)
                self.onTrackUpdated?(trackID)
                self.flushPendingBackgroundCompletionsIfReady()
                self.syncBackgroundKeepAliveState()
                self.pumpQueue()
            }
        }
        validatingTasks[trackID] = (valToken, valTask)
    }

    private func handleDownloadFailure(
        trackID: String,
        reason: String,
        statusCode: Int?,
        isTransient: Bool = false,
        sourceTaskIdentifier: Int? = nil
    ) {
        if let tid = sourceTaskIdentifier, let active = activeTasks[trackID], active.taskIdentifier != tid {
            return
        }

        activeTasks.removeValue(forKey: trackID)
        inProcessTasks.removeValue(forKey: trackID)
        clearProgressThrottle(for: trackID)
        progressStore.removeProgress(for: trackID)

        guard !cancelledIDs.contains(trackID) else {
            flushPendingBackgroundCompletionsIfReady()
            syncBackgroundKeepAliveState()
            return
        }

        let currentRetries = retryCounts[trackID] ?? 0
        let isRetryableStatus: Bool = {
            guard let code = statusCode else { return false }
            return code == 403 || code == 410 || code == 429 || code == 502 || code == 503
        }()
        if (isRetryableStatus || isTransient), currentRetries < 2, !isPaused {
            let nextAttempt = currentRetries + 1
            retryCounts[trackID] = nextAttempt
            if statusCode == 403 {
                inProcessFallbackIDs.insert(trackID)
            }
            let delaySeconds: UInt64 = (statusCode == 429)
                ? (nextAttempt == 1 ? 4 : 8)
                : (nextAttempt == 1 ? 2 : 5)
            hasQueuedTracksInDB = true

            retryWaitTasks[trackID]?.cancel()
            retryWaitTasks[trackID] = Task.detached(priority: .utility) { [weak self] in
                guard let track = DatabaseManager.shared.fetchTrack(id: trackID) else {
                    await MainActor.run { [weak self] in
                        self?.retryWaitTasks.removeValue(forKey: trackID)
                        self?.refreshHasQueuedTracksInDB()
                    }
                    return
                }
                DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .queued, error: nil)
                await MainActor.run { [weak self] in
                    self?.onTrackUpdated?(trackID)
                }
                if track.sourceID == "youtube" && statusCode == 403 {
                    await ProviderRegistry.shared.youtubeMusic.invalidateSessionAfterStream403()
                }
                try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    self.retryWaitTasks.removeValue(forKey: trackID)
                    guard !self.cancelledIDs.contains(trackID), !self.isPaused else { return }
                    self.pumpQueue()
                }
            }
            return
        }

        let canTrySCFallback = !scFallbackTriedIDs.contains(trackID) && !isPaused
        let dlQuality = ProviderRegistry.shared.audioQualitySettings.downloadQuality
        Task.detached(priority: .utility) { [weak self] in
            guard let track = DatabaseManager.shared.fetchTrack(id: trackID) else {
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    self.progressStore.removeProgress(for: trackID)
                    self.flushPendingBackgroundCompletionsIfReady()
                    self.refreshHasQueuedTracksInDB()
                }
                return
            }
            if track.sourceID == "youtube" && canTrySCFallback {
                let proceedOnMain = await MainActor.run { [weak self] () -> Bool in
                    guard let self = self,
                          !self.cancelledIDs.contains(trackID),
                          !self.isPaused,
                          !self.scFallbackTriedIDs.contains(trackID) else { return false }
                    self.scFallbackTriedIDs.insert(trackID)
                    self.inProcessFallbackIDs.insert(trackID)
                    return true
                }
                if proceedOnMain {
                    DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .downloading, error: nil)
                    await MainActor.run { [weak self] in
                        self?.onTrackUpdated?(trackID)
                    }
                    let scAsset = await ProviderRegistry.shared.resolveSoundCloudFallbackAsset(for: track, preferredQuality: dlQuality)
                    let shouldRequeueForPause = await MainActor.run { [weak self] () -> Bool in
                        guard let self = self else { return false }
                        if self.cancelledIDs.contains(trackID) {
                            self.flushPendingBackgroundCompletionsIfReady()
                            self.syncBackgroundKeepAliveState()
                            return false
                        }
                        if self.isPaused {
                            self.progressStore.removeProgress(for: trackID)
                            self.hasQueuedTracksInDB = true
                            self.flushPendingBackgroundCompletionsIfReady()
                            self.syncBackgroundKeepAliveState()
                            return true
                        }
                        if let scAsset {
                            self.dispatchResolvedDownload(track: track, asset: scAsset)
                        } else {
                            self.failDownload(trackID: trackID, reason: reason)
                        }
                        return false
                    }
                    if shouldRequeueForPause {
                        DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .queued, error: nil)
                        await MainActor.run { [weak self] in
                            self?.onTrackUpdated?(trackID)
                        }
                    }
                    return
                }
            }

            await MainActor.run { [weak self] in
                guard let self = self, !self.cancelledIDs.contains(trackID) else { return }
                self.failDownload(trackID: trackID, reason: reason)
            }
        }
    }

    private enum RangeDownloadOutcome: Sendable {
        case success(Int64)
        case failed(Int?, String)
    }

    nonisolated private func downloadInRangesToTempFile(
        session: URLSession,
        trackID: String,
        launchToken: UUID,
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
            if http.statusCode == 416 {
                if offset > 0 { break }
                return .failed(http.statusCode, "HTTP 416")
            }
            guard http.statusCode == 200 || http.statusCode == 206 else {
                return .failed(http.statusCode, "HTTP \(http.statusCode)")
            }
            if let mime = http.mimeType?.lowercased(), mime.contains("text/html") {
                return .failed(http.statusCode, "Сервер вернул HTML")
            }
            if http.statusCode == 200 && offset > 0 {
                try handle.truncate(atOffset: 0)
                try handle.seek(toOffset: 0)
                offset = 0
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
                if shouldReportProgress(ratio, for: trackID) {
                    await MainActor.run {
                        guard !self.cancelledIDs.contains(trackID),
                              self.inProcessTasks[trackID]?.token == launchToken else { return }
                        self.progressStore.setProgress(ratio, for: trackID)
                    }
                }
            }
            if http.statusCode == 200 {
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
        inProcessTasks[trackID]?.task.cancel()
        let launchToken = UUID()
        let wifiRequired = wifiOnly

        let task = Task.detached(priority: .utility) { [weak self] in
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
                if rootText.contains("#EXT-X-KEY:") || rootText.contains("#EXT-X-SESSION-KEY:") || rootText.contains("#EXT-X-BYTERANGE") {
                    await MainActor.run {
                        guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                        self.flushPendingBackgroundCompletionsIfReady()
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
                        if let rx = Self.hlsBandwidthRegex,
                           let m = rx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                           let r = Range(m.range(at: 1), in: line),
                           let parsedBw = Int(line[r]) {
                            bw = parsedBw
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

                if mediaText.contains("#EXT-X-KEY:") || mediaText.contains("#EXT-X-SESSION-KEY:") || mediaText.contains("#EXT-X-BYTERANGE") {
                    await MainActor.run {
                        guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                        self.flushPendingBackgroundCompletionsIfReady()
                    }
                    return
                }

                let mediaLines = mediaText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                var initURL: URL?
                var segmentURLs: [URL] = []

                for line in mediaLines where !line.isEmpty {
                    if line.hasPrefix("#EXT-X-MAP:") {
                        if let rx = Self.hlsMapURIRegex,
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
                        guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                        self.flushPendingBackgroundCompletionsIfReady()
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
                        if let self = self, self.shouldReportProgress(ratio, for: trackID) {
                            await MainActor.run {
                                guard !self.cancelledIDs.contains(trackID),
                                      self.inProcessTasks[trackID]?.token == launchToken else { return }
                                self.progressStore.setProgress(ratio, for: trackID)
                            }
                        }
                    }
                    try handle.close()
                } catch {
                    try? handle.close()
                    throw error
                }

                if fallbackToAppleHLS {
                    await MainActor.run {
                        guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                        self.flushPendingBackgroundCompletionsIfReady()
                    }
                    return
                }

                guard totalWritten >= 4096,
                      let validatedExt = StorageManager.shared.validateAudioFileHeader(at: tempURL, expectedExtension: initURL != nil ? "m4a" : "aac") else {
                    await MainActor.run {
                        guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                        self.startAppleHLSDownloadTask(track: track, url: url, headers: headers, dlQuality: dlQuality, kbpsTag: kbpsTag)
                        self.flushPendingBackgroundCompletionsIfReady()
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
                let accepted = await MainActor.run { [weak self] () -> Bool in
                    guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return false }
                    self.completeDirectDownload(
                        trackID: trackID,
                        relativePath: saved.relativePath,
                        fileSize: saved.fileSize,
                        format: label,
                        hlsFallback: fallbackContext
                    )
                    return true
                }
                if !accepted {
                    StorageManager.shared.deleteAudioFile(relativePath: saved.relativePath)
                }
            } catch let err as ProviderError {
                let code: Int?
                if case .httpStatus(let statusCode, _) = err {
                    code = statusCode
                } else {
                    code = nil
                }
                await MainActor.run {
                    guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                    self.handleDownloadFailure(trackID: trackID, reason: err.localizedDescription, statusCode: code)
                    self.flushPendingBackgroundCompletionsIfReady()
                }
            } catch {
                if isCancellationError(error) {
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        if self.consumeInProcessTask(trackID: trackID, token: launchToken) {
                            self.progressStore.removeProgress(for: trackID)
                        }
                        self.flushPendingBackgroundCompletionsIfReady()
                        self.syncBackgroundKeepAliveState()
                    }
                    return
                }
                let transient = isTransientNetworkError(error)
                await MainActor.run {
                    guard let self = self, self.consumeInProcessTask(trackID: trackID, token: launchToken) else { return }
                    self.handleDownloadFailure(trackID: trackID, reason: error.localizedDescription, statusCode: nil, isTransient: transient)
                    self.flushPendingBackgroundCompletionsIfReady()
                }
            }
        }
        inProcessTasks[trackID] = (launchToken, task)
    }

    private func failDownload(trackID: String, reason: String) {
        activeTasks.removeValue(forKey: trackID)
        inProcessTasks.removeValue(forKey: trackID)
        validatingTasks.removeValue(forKey: trackID)?.task.cancel()
        retryWaitTasks.removeValue(forKey: trackID)?.cancel()
        clearProgressThrottle(for: trackID)
        progressStore.removeProgress(for: trackID)
        guard !cancelledIDs.contains(trackID), !isPaused else {
            flushPendingBackgroundCompletionsIfReady()
            syncBackgroundKeepAliveState()
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            guard DatabaseManager.shared.fetchTrack(id: trackID) != nil else {
                await MainActor.run { [weak self] in
                    self?.flushPendingBackgroundCompletionsIfReady()
                    self?.refreshHasQueuedTracksInDB()
                }
                return
            }
            let stillActive = await MainActor.run { [weak self] () -> Bool in
                guard let self = self else { return false }
                return !self.cancelledIDs.contains(trackID) && !self.isPaused
            }
            guard stillActive else {
                await MainActor.run { [weak self] in
                    self?.flushPendingBackgroundCompletionsIfReady()
                    self?.syncBackgroundKeepAliveState()
                }
                return
            }
            DatabaseManager.shared.updateDownloadState(trackID: trackID, state: .failed, error: reason)
            let hasQueued = !DatabaseManager.shared.fetchTracks(byDownloadStates: [.queued]).isEmpty
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.hasQueuedTracksInDB = hasQueued
                self.onTrackUpdated?(trackID)
                self.flushPendingBackgroundCompletionsIfReady()
                self.syncBackgroundKeepAliveState()
                self.pumpQueue()
            }
        }
    }
}
