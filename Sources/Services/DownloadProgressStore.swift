import Foundation
import Combine

@MainActor
final class DownloadProgressStore: ObservableObject {
    @Published private(set) var activeProgress: [String: Double] = [:]

    func setProgress(_ value: Double, for trackID: String) {
        let clamped = min(max(value, 0), 1)
        if let existing = activeProgress[trackID], abs(existing - clamped) < 0.01 {
            return
        }
        activeProgress[trackID] = clamped
    }

    func removeProgress(for trackID: String) {
        activeProgress.removeValue(forKey: trackID)
    }

    func clearAll() {
        guard !activeProgress.isEmpty else { return }
        activeProgress.removeAll()
    }
}
