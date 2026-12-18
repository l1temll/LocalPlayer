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

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "dev.localplayer.netquality", qos: .utility)
    private let telephonyInfo = CTTelephonyNetworkInfo()
    private let modeLock = OSAllocatedUnfairLock<NetworkPlaybackMode>(initialState: .online)

    private var isWiFiOrWired: Bool = true
    private var isCellular: Bool = false
    private var fallbackOfflineUntil: Date?
    private var fallbackResetTask: Task<Void, Never>?
    private var radioObserver: NSObjectProtocol?

    nonisolated var currentMode: NetworkPlaybackMode {
        modeLock.withLock { $0 }
    }

    private init() {
        if UserDefaults.standard.object(forKey: Self.autoOfflineKey) != nil {
            self.autoOfflineOnPoorNetwork = UserDefaults.standard.bool(forKey: Self.autoOfflineKey)
        } else {
            self.autoOfflineOnPoorNetwork = true
        }

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let satisfied = (path.status == .satisfied)
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let cellular = path.usesInterfaceType(.cellular)
            let edge2G = cellular && !wifi && self.detectSlow2GOnQueue()

            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasWiFi = self.isWiFiOrWired
                let wasSatisfied = self.isSatisfied
                self.isSatisfied = satisfied
                self.isWiFiOrWired = wifi
                self.isCellular = cellular
                self.isEDGEOr2G = edge2G

                if (wifi && !wasWiFi) || (satisfied && !wasSatisfied) {
                    self.clearTemporaryFallback()
                }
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
                let edge2G = self.detectSlow2GOnQueue()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let effectiveEdge = self.isCellular && !self.isWiFiOrWired && edge2G
                    if self.isEDGEOr2G != effectiveEdge {
                        self.isEDGEOr2G = effectiveEdge
                        if !effectiveEdge && self.isSatisfied {
                            self.clearTemporaryFallback()
                        }
                        self.recomputeMode()
                    }
                }
            }
        }
    }

    deinit {
        monitor.cancel()
        if let radioObserver {
            NotificationCenter.default.removeObserver(radioObserver)
        }
    }

    nonisolated private func detectSlow2GOnQueue() -> Bool {
        guard let map = telephonyInfo.serviceCurrentRadioAccessTechnology, !map.isEmpty else {
            return false
        }
        return map.values.contains { Self.slow2GTechnologies.contains($0) }
    }

    func reportStreamingTimeoutOrFailure(durationSeconds: TimeInterval = 90) {
        guard autoOfflineOnPoorNetwork else { return }
        let until = Date().addingTimeInterval(max(durationSeconds, 15))
        fallbackOfflineUntil = until
        isTemporaryOfflineFallback = true
        recomputeMode()

        fallbackResetTask?.cancel()
        fallbackResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(durationSeconds, 15) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let target = self.fallbackOfflineUntil, Date() >= target {
                    self.clearTemporaryFallback()
                    self.recomputeMode()
                }
            }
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
        }

        modeLock.withLock { $0 = nextMode }
        if mode != nextMode {
            mode = nextMode
        }
    }
}
