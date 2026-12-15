import Foundation
import Combine
import QuartzCore
import os

/// Isolated beat-intensity store observed ONLY by the artwork glow subview inside `NowPlayingView`.
/// Never observed by `RootTabView`, track lists, or the rest of `NowPlayingView` so 60 FPS is preserved.
@MainActor
final class AudioBeatStore: ObservableObject {
    static let shared = AudioBeatStore()

    @Published private(set) var beatIntensity: CGFloat = 0

    private var isPlaying = false
    private var isNowPlayingVisible = false
    private var isSceneActive = true
    private var usesEngineTap = false

    private var smoothedLevel: Double = 0
    private var envelopeTask: Task<Void, Never>?
    private var lastEngineSampleAt: CFTimeInterval = 0

    // Lock-protected flags readable from AVAudioEngine's real-time audio thread with zero allocations.
    private let activeFlagLock = OSAllocatedUnfairLock(initialState: false)
    private let lastDispatchLock = OSAllocatedUnfairLock(initialState: CFTimeInterval(0))

    private init() {}

    nonisolated var shouldProcessAudioTap: Bool {
        activeFlagLock.withLock { $0 }
    }

    nonisolated func canDispatchAudioTapSample(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        lastDispatchLock.withLock { last in
            guard now - last >= 0.040 else { return false }
            last = now
            return true
        }
    }

    nonisolated func pushAudioEngineLevel(_ normalizedLevel: Double) {
        let clamped = min(max(normalizedLevel, 0), 1)
        Task { @MainActor [weak self] in
            self?.receiveEngineLevel(clamped)
        }
    }

    func updateState(isPlaying: Bool, isNowPlayingVisible: Bool, isSceneActive: Bool, usesEngineTap: Bool) {
        self.isPlaying = isPlaying
        self.isNowPlayingVisible = isNowPlayingVisible
        self.isSceneActive = isSceneActive
        self.usesEngineTap = usesEngineTap

        let shouldAnimate = isPlaying && isNowPlayingVisible && isSceneActive
        activeFlagLock.withLock { $0 = shouldAnimate && usesEngineTap }

        if !shouldAnimate {
            envelopeTask?.cancel()
            envelopeTask = nil
            decayToZero()
            return
        }

        if usesEngineTap {
            // Engine tap will drive updates; keep fallback timer stopped unless tap produces nothing
            envelopeTask?.cancel()
            envelopeTask = nil
            lastEngineSampleAt = CACurrentMediaTime()
            startEngineWatchFallbackIfNeeded()
        } else {
            startSyntheticEnvelopeLoop()
        }
    }

    private func receiveEngineLevel(_ level: Double) {
        guard isPlaying && isNowPlayingVisible && isSceneActive else { return }
        lastEngineSampleAt = CACurrentMediaTime()
        // Attack fast, release smoothly for natural bass-reactive glow
        let alpha = level > smoothedLevel ? 0.42 : 0.18
        smoothedLevel += (level - smoothedLevel) * alpha
        beatIntensity = CGFloat(min(max(smoothedLevel, 0), 1))
    }

    private func startEngineWatchFallbackIfNeeded() {
        envelopeTask?.cancel()
        envelopeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, let self = self else { return }
                guard self.isPlaying && self.isNowPlayingVisible && self.isSceneActive else { return }
                if CACurrentMediaTime() - self.lastEngineSampleAt > 0.25 {
                    self.startSyntheticEnvelopeLoop()
                    return
                }
            }
        }
    }

    private func startSyntheticEnvelopeLoop() {
        envelopeTask?.cancel()
        envelopeTask = Task { [weak self] in
            var phase: Double = Double.random(in: 0...(.pi * 2))
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 42_000_000) // ~24 Hz
                guard !Task.isCancelled, let self = self else { return }
                guard self.isPlaying && self.isNowPlayingVisible && self.isSceneActive else {
                    self.decayToZero()
                    return
                }
                phase += 0.19
                // Multi-harmonic musical envelope (kick pulse + subtle sub-groove)
                let kick = pow(0.5 + 0.5 * sin(phase), 2.4)
                let groove = 0.5 + 0.5 * sin(phase * 0.52 + 0.9)
                let micro = 0.5 + 0.5 * cos(phase * 1.73)
                let target = min(1.0, max(0.08, kick * 0.62 + groove * 0.26 + micro * 0.12))
                let alpha = target > self.smoothedLevel ? 0.34 : 0.16
                self.smoothedLevel += (target - self.smoothedLevel) * alpha
                self.beatIntensity = CGFloat(self.smoothedLevel)
            }
        }
    }

    private func decayToZero() {
        smoothedLevel = 0
        if beatIntensity > 0.001 {
            beatIntensity = 0
        }
    }
}
