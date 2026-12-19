import Foundation
import Network
import CoreTelephony
import Combine
import os

enum NetworkPlaybackMode: String, Sendable {
    case online
    case offlineOnly
}

@MainActor
final class NetworkQualityMonitor: ObservableObject {
    static let shared = NetworkQualityMonitor()

    @Published private(set) var mode: NetworkPlaybackMode = .online
    @Published private(set) var isSatisfied: Bool = true
    @Published private(set) var isEDGEOr2G: Bool = false
    @Published private(set) var isConstrained: Bool = false
    @Published private(set) var isTemporaryOfflineFallback: Bool = false

    @Published var autoOfflineOnPoorNetwork: Bool {
        didSet {
            UserDefaults.standard.set(autoOfflineOnPoorNetwork, forKey: Self.autoOfflineKey)
            if !autoOfflineOnPoorNetwork {
                clearTemporaryFallback()
            }
            recomputeMode()
        }
    }

    private static let autoOfflineKey = "lp_auto_offline_poor_network"
    private static let slow2GTechnologies: Set<String> = [
        CTRadioAccessTechnologyEdge,
        CTRadioAccessTechnologyGPRS,
        CTRadioAccessTechnologyCDMA1x
    ]
    private static let fallbackBackoffSchedule: [TimeInterval] = [20, 45, 90, 180]
    private static let enterEdgeDebounceNs: UInt64 = 2_500_000_000
    private static let leaveEdgeDebounceNs: UInt64 = 6_000_000_000

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "dev.localplayer.netquality", qos: .utility)
    private let telephonyInfo = CTTelephonyNetworkInfo()
    private let sequenceLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    private var appliedSequence: UInt64 = 0
    private var isWiFiOrWired: Bool = true
    private var isCellular: Bool = false
    private var fallbackOfflineUntil: Date?
    private var fallbackResetTask: Task<Void, Never>?
    private var fallbackBackoffIndex: Int = 0
    private var edgeDebounceTask: Task<Void, Never>?
    private var pendingEdgeState: Bool?
    private var radioObserver: NSObjectProtocol?

    private init() {
        if UserDefaults.standard.object(forKey: Self.autoOfflineKey) != nil {
            self.autoOfflineOnPoorNetwork = UserDefaults.standard.bool(forKey: Self.autoOfflineKey)
        } else {
            self.autoOfflineOnPoorNetwork = true
        }

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let seq = self.nextSequence()
            let satisfied = (path.status == .satisfied)
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let cellular = path.usesInterfaceType(.cellular)
            let constrained = path.isConstrained
            let edge2G = cellular && !wifi && self.detectSlow2GOnQueue()

            Task { @MainActor [weak self] in
                guard let self, seq >= self.appliedSequence else { return }
                self.appliedSequence = seq
                let wasWiFi = self.isWiFiOrWired
                let wasSatisfied = self.isSatisfied
                self.isSatisfied = satisfied
                self.isWiFiOrWired = wifi
                self.isCellular = cellular
                self.isConstrained = constrained

                if (wifi && !wasWiFi) || (satisfied && !wasSatisfied) {
                    self.fallbackBackoffIndex = 0
                    self.clearTemporaryFallback()
                }
                self.scheduleEdgeStateUpdate(edge2G)
                self.recomputeMode()
            }
        }
        monitor.start(queue: queue)

        radioObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.CTServiceRadioAccessTechnologyDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self else { return }
                let seq = self.nextSequence()
                let edge2G = self.detectSlow2GOnQueue()
                Task { @MainActor [weak self] in
                    guard let self, seq >= self.appliedSequence else { return }
                    self.appliedSequence = seq
                    let effectiveEdge = self.isCellular && !self.isWiFiOrWired && edge2G
                    self.scheduleEdgeStateUpdate(effectiveEdge)
                }
            }
        }
    }

    deinit {
        monitor.cancel()
        edgeDebounceTask?.cancel()
        fallbackResetTask?.cancel()
        if let radioObserver {
            NotificationCenter.default.removeObserver(radioObserver)
        }
    }

    nonisolated private func nextSequence() -> UInt64 {
        sequenceLock.withLock { seq in
            seq &+= 1
            return seq
        }
    }

    nonisolated private func detectSlow2GOnQueue() -> Bool {
        guard let map = telephonyInfo.serviceCurrentRadioAccessTechnology, !map.isEmpty else {
            return false
        }
        if let dataID = telephonyInfo.dataServiceIdentifier {
            guard let tech = map[dataID] else { return false }
            return Self.slow2GTechnologies.contains(tech)
        }
        return map.values.contains { Self.slow2GTechnologies.contains($0) }
    }

    private func scheduleEdgeStateUpdate(_ nextEdge: Bool) {
        if nextEdge == isEDGEOr2G {
            edgeDebounceTask?.cancel()
            edgeDebounceTask = nil
            pendingEdgeState = nil
            return
        }

        if !nextEdge && (!isCellular || isWiFiOrWired) {
            edgeDebounceTask?.cancel()
            edgeDebounceTask = nil
            pendingEdgeState = nil
            isEDGEOr2G = false
            if isSatisfied {
                clearTemporaryFallback()
            }
            recomputeMode()
            return
        }

        if pendingEdgeState == nextEdge && edgeDebounceTask != nil {
            return
        }

        edgeDebounceTask?.cancel()
        pendingEdgeState = nextEdge
        let delayNs = nextEdge ? Self.enterEdgeDebounceNs : Self.leaveEdgeDebounceNs

        edgeDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNs)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.edgeDebounceTask = nil
            self.pendingEdgeState = nil
            let effective = self.isCellular && !self.isWiFiOrWired && nextEdge
            guard self.isEDGEOr2G != effective else { return }
            self.isEDGEOr2G = effective
            if !effective && self.isSatisfied {
                self.fallbackBackoffIndex = 0
                self.clearTemporaryFallback()
            }
            self.recomputeMode()
        }
    }

    func reportStreamingTimeoutOrFailure(durationSeconds: TimeInterval = 90) {
        guard autoOfflineOnPoorNetwork else { return }
        let waitDuration = max(durationSeconds, 15)
        scheduleTemporaryFallback(durationSeconds: waitDuration)
    }

    func reportStreamingSuccess() {
        fallbackBackoffIndex = 0
        if isTemporaryOfflineFallback || fallbackOfflineUntil != nil {
            clearTemporaryFallback()
            recomputeMode()
        }
    }

    private func scheduleTemporaryFallback(durationSeconds: TimeInterval) {
        let until = Date().addingTimeInterval(durationSeconds)
        fallbackOfflineUntil = until
        isTemporaryOfflineFallback = true
        recomputeMode()

        fallbackResetTask?.cancel()
        fallbackResetTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(durationSeconds * 1_000_000_000))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            let shouldProbe = await MainActor.run { [weak self] () -> Bool in
                guard let self else { return false }
                guard self.autoOfflineOnPoorNetwork,
                      self.isTemporaryOfflineFallback,
                      let target = self.fallbackOfflineUntil,
                      Date() >= target else {
                    return false
                }
                if self.isWiFiOrWired {
                    self.fallbackBackoffIndex = 0
                    self.clearTemporaryFallback()
                    self.recomputeMode()
                    return false
                }
                return self.isSatisfied && !self.isEDGEOr2G
            }

            guard shouldProbe else { return }
            let reachable = await Self.probeReachability()
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self, self.isTemporaryOfflineFallback else { return }
                if reachable || self.isWiFiOrWired {
                    self.fallbackBackoffIndex = 0
                    self.clearTemporaryFallback()
                    self.recomputeMode()
                } else if self.autoOfflineOnPoorNetwork && self.isSatisfied && !self.isEDGEOr2G {
                    let nextIdx = min(self.fallbackBackoffIndex, Self.fallbackBackoffSchedule.count - 1)
                    let backoff = Self.fallbackBackoffSchedule[nextIdx]
                    self.fallbackBackoffIndex = min(nextIdx + 1, Self.fallbackBackoffSchedule.count - 1)
                    self.scheduleTemporaryFallback(durationSeconds: backoff)
                }
            }
        }
    }

    nonisolated private static func probeReachability() async -> Bool {
        guard let url = URL(string: "https://connectivitycheck.gstatic.com/generate_204") else {
            return false
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 2.5
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 2.5
        do {
            let (_, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse {
                return (200...299).contains(http.statusCode)
            }
            return false
        } catch {
            return false
        }
    }

    func clearTemporaryFallback() {
        fallbackResetTask?.cancel()
        fallbackResetTask = nil
        fallbackOfflineUntil = nil
        if isTemporaryOfflineFallback {
            isTemporaryOfflineFallback = false
        }
    }

    private func recomputeMode() {
        let inTempFallback: Bool
        if let until = fallbackOfflineUntil, Date() < until {
            inTempFallback = true
        } else if isTemporaryOfflineFallback && fallbackResetTask != nil {
            // Keep offline while the reachability probe is running
            inTempFallback = true
        } else {
            inTempFallback = false
            if isTemporaryOfflineFallback {
                isTemporaryOfflineFallback = false
            }
        }

        let nextMode: NetworkPlaybackMode
        if !isSatisfied {
            nextMode = .offlineOnly
        } else if autoOfflineOnPoorNetwork && (isEDGEOr2G || inTempFallback) {
            nextMode = .offlineOnly
        } else {
            nextMode = .online
            fallbackBackoffIndex = 0
        }

        if mode != nextMode {
            mode = nextMode
        }
    }
}
