import Foundation
import Network
import Combine

@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var isConnected: Bool = true
    @Published private(set) var isWiFi: Bool = true
    @Published private(set) var isConstrained: Bool = false
    @Published private(set) var hasInitialPath: Bool = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "dev.localplayer.netmonitor")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = (path.status == .satisfied)
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let constrained = path.isConstrained
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isConnected = connected
                self.isWiFi = wifi
                self.isConstrained = constrained
                self.hasInitialPath = true
            }
        }
        monitor.start(queue: queue)
    }

    func waitForInitialPath(maxWaitSeconds: Double = 1.2) async {
        if hasInitialPath || Task.isCancelled { return }
        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        while !hasInitialPath && !Task.isCancelled && Date() < deadline {
            do {
                try await Task.sleep(nanoseconds: 50_000_000)
            } catch {
                break
            }
        }
    }
}
