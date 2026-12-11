import Foundation
import Combine

@MainActor
final class PlaybackProgressStore: ObservableObject {
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    func update(currentTime: Double? = nil, duration: Double? = nil) {
        if let sec = currentTime, sec.isFinite, sec >= 0, abs(self.currentTime - sec) >= 0.01 {
            self.currentTime = sec
        }
        if let dur = duration, dur.isFinite, dur > 0, abs(self.duration - dur) >= 0.01 {
            self.duration = dur
        }
    }

    func setExact(currentTime: Double, duration: Double? = nil) {
        if currentTime.isFinite, currentTime >= 0 {
            self.currentTime = currentTime
        }
        if let dur = duration, dur.isFinite, dur >= 0 {
            self.duration = dur
        }
    }

    func reset() {
        currentTime = 0
        duration = 0
    }
}
