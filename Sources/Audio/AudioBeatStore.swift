import Foundation
import AVFoundation
import Combine
import QuartzCore
import Accelerate
import os

/// Real-time 1024-point FFT + Kick/Sub-Bass Onset detector with zero heap allocations on the audio thread
/// and a fixed-capacity ring buffer for `outputLatency` compensation.
private final class RealTimeAudioAnalyzer: @unchecked Sendable {
    static let fftSize = 1024
    static let halfSize = 512
    static let log2n = 10
    static let bandCount = 32
    static let historyCapacity = 32

    private struct HistoryMeta {
        var timestamp: CFTimeInterval = 0
        var beatPunch: Float = 0
        var bassLevel: Float = 0
    }

    private struct MutableState {
        var sampleRate: Double = 44100
        var ringWriteIdx: Int = 0
        var lastFFTTime: CFTimeInterval = 0
        var lastSampleTime: CFTimeInterval = 0
        var agcPeakDB: Float = -24.0
        var agcLinearBassPeak: Float = 0.08
        var avgBass: Float = 0.02
        var beatPunch: Float = 0
        var bassLevel: Float = 0
        var sensitivity: Float = 1.0
        var historyWriteIdx: Int = 0
        var historyCount: Int = 0
    }

    private let stateLock: UnsafeMutablePointer<os_unfair_lock>
    private var state = MutableState()
    private let fftSetup: FFTSetup?

    // Pre-allocated DSP + history buffers (allocated once in init, freed in deinit)
    private let ringBuffer: UnsafeMutablePointer<Float>
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let realBuf: UnsafeMutablePointer<Float>
    private let imagBuf: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>
    private let bandMinBins: UnsafeMutablePointer<Int>
    private let bandMaxBins: UnsafeMutablePointer<Int>
    private let bandValues: UnsafeMutablePointer<Float>
    private let historyMeta: UnsafeMutablePointer<HistoryMeta>
    private let historyBands: UnsafeMutablePointer<Float>

    init() {
        stateLock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        stateLock.initialize(to: os_unfair_lock())

        fftSetup = vDSP_create_fftsetup(vDSP_Length(Self.log2n), FFTRadix(kFFTRadix2))

        ringBuffer = UnsafeMutablePointer<Float>.allocate(capacity: Self.fftSize)
        ringBuffer.initialize(repeating: 0, count: Self.fftSize)

        window = UnsafeMutablePointer<Float>.allocate(capacity: Self.fftSize)
        window.initialize(repeating: 0, count: Self.fftSize)
        vDSP_hann_window(window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))

        windowed = UnsafeMutablePointer<Float>.allocate(capacity: Self.fftSize)
        windowed.initialize(repeating: 0, count: Self.fftSize)

        realBuf = UnsafeMutablePointer<Float>.allocate(capacity: Self.halfSize)
        realBuf.initialize(repeating: 0, count: Self.halfSize)

        imagBuf = UnsafeMutablePointer<Float>.allocate(capacity: Self.halfSize)
        imagBuf.initialize(repeating: 0, count: Self.halfSize)

        magnitudes = UnsafeMutablePointer<Float>.allocate(capacity: Self.halfSize)
        magnitudes.initialize(repeating: 0, count: Self.halfSize)

        bandMinBins = UnsafeMutablePointer<Int>.allocate(capacity: Self.bandCount)
        bandMinBins.initialize(repeating: 1, count: Self.bandCount)

        bandMaxBins = UnsafeMutablePointer<Int>.allocate(capacity: Self.bandCount)
        bandMaxBins.initialize(repeating: 1, count: Self.bandCount)

        bandValues = UnsafeMutablePointer<Float>.allocate(capacity: Self.bandCount)
        bandValues.initialize(repeating: 0, count: Self.bandCount)

        historyMeta = UnsafeMutablePointer<HistoryMeta>.allocate(capacity: Self.historyCapacity)
        historyMeta.initialize(repeating: HistoryMeta(), count: Self.historyCapacity)

        historyBands = UnsafeMutablePointer<Float>.allocate(capacity: Self.historyCapacity * Self.bandCount)
        historyBands.initialize(repeating: 0, count: Self.historyCapacity * Self.bandCount)

        recomputeBinMappingUnsafe(sampleRate: 44100)
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
        ringBuffer.deinitialize(count: Self.fftSize)
        ringBuffer.deallocate()
        window.deinitialize(count: Self.fftSize)
        window.deallocate()
        windowed.deinitialize(count: Self.fftSize)
        windowed.deallocate()
        realBuf.deinitialize(count: Self.halfSize)
        realBuf.deallocate()
        imagBuf.deinitialize(count: Self.halfSize)
        imagBuf.deallocate()
        magnitudes.deinitialize(count: Self.halfSize)
        magnitudes.deallocate()
        bandMinBins.deinitialize(count: Self.bandCount)
        bandMinBins.deallocate()
        bandMaxBins.deinitialize(count: Self.bandCount)
        bandMaxBins.deallocate()
        bandValues.deinitialize(count: Self.bandCount)
        bandValues.deallocate()
        historyMeta.deinitialize(count: Self.historyCapacity)
        historyMeta.deallocate()
        historyBands.deinitialize(count: Self.historyCapacity * Self.bandCount)
        historyBands.deallocate()
        stateLock.deinitialize(count: 1)
        stateLock.deallocate()
    }

    private func recomputeBinMappingUnsafe(sampleRate: Double) {
        let sr = (sampleRate.isFinite && sampleRate > 8000) ? sampleRate : 44100
        let minFreq = 35.0
        let maxFreq = min(14000.0, sr * 0.45)
        let binHz = sr / Double(Self.fftSize)
        let ratio = maxFreq / minFreq

        for b in 0..<Self.bandCount {
            let fLow = minFreq * pow(ratio, Double(b) / Double(Self.bandCount))
            let fHigh = minFreq * pow(ratio, Double(b + 1) / Double(Self.bandCount))
            let lowBin = max(1, min(Self.halfSize - 1, Int(floor(fLow / binHz))))
            let highBin = max(lowBin, min(Self.halfSize - 1, Int(ceil(fHigh / binHz))))
            bandMinBins[b] = lowBin
            bandMaxBins[b] = highBin
        }
    }

    func setSensitivity(_ value: Double) {
        let clamped: Float = value.isFinite ? Float(min(max(value, 0.3), 2.5)) : 1.0
        os_unfair_lock_lock(stateLock)
        state.sensitivity = clamped
        os_unfair_lock_unlock(stateLock)
    }

    func reset() {
        os_unfair_lock_lock(stateLock)
        defer { os_unfair_lock_unlock(stateLock) }
        state.ringWriteIdx = 0
        state.lastFFTTime = 0
        state.lastSampleTime = 0
        state.agcPeakDB = -24.0
        state.agcLinearBassPeak = 0.08
        state.avgBass = 0.02
        state.beatPunch = 0
        state.bassLevel = 0
        state.historyWriteIdx = 0
        state.historyCount = 0
        ringBuffer.initialize(repeating: 0, count: Self.fftSize)
        bandValues.initialize(repeating: 0, count: Self.bandCount)
        historyMeta.initialize(repeating: HistoryMeta(), count: Self.historyCapacity)
        historyBands.initialize(repeating: 0, count: Self.historyCapacity * Self.bandCount)
    }

    func processSamples(_ samples: UnsafePointer<Float>, frameCount: Int, sampleRate: Double) {
        guard frameCount > 0 else { return }
        // Non-blocking tryLock so the real-time audio thread never waits on MainActor snapshots/resets.
        guard os_unfair_lock_trylock(stateLock) else { return }
        defer { os_unfair_lock_unlock(stateLock) }

        let now = CACurrentMediaTime()

        if sampleRate.isFinite && sampleRate > 8000 && abs(sampleRate - state.sampleRate) > 1.0 {
            state.sampleRate = sampleRate
            recomputeBinMappingUnsafe(sampleRate: sampleRate)
        }

        let takeCount = min(frameCount, Self.fftSize)
        let startOffset = frameCount - takeCount
        var writeIdx = state.ringWriteIdx
        for i in 0..<takeCount {
            let s = samples[startOffset + i]
            ringBuffer[writeIdx] = s.isFinite ? s : 0
            writeIdx = (writeIdx + 1) & (Self.fftSize - 1)
        }
        state.ringWriteIdx = writeIdx
        state.lastSampleTime = now

        guard now - state.lastFFTTime >= 0.020, let fftSetup else { return }
        state.lastFFTTime = now

        let tailCount = Self.fftSize - writeIdx
        if tailCount > 0 {
            windowed.update(from: ringBuffer + writeIdx, count: tailCount)
        }
        if writeIdx > 0 {
            (windowed + tailCount).update(from: ringBuffer, count: writeIdx)
        }

        vDSP_vmul(windowed, 1, window, 1, windowed, 1, vDSP_Length(Self.fftSize))

        windowed.withMemoryRebound(to: DSPComplex.self, capacity: Self.halfSize) { complexPtr in
            var split = DSPSplitComplex(realp: realBuf, imagp: imagBuf)
            vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(Self.halfSize))
            vDSP_fft_zrip(fftSetup, &split, 1, vDSP_Length(Self.log2n), FFTDirection(FFT_FORWARD))
            vDSP_zvmags(&split, 1, magnitudes, 1, vDSP_Length(Self.halfSize))
        }

        let invScale = 1.0 / Float(Self.fftSize)
        var framePeakDB: Float = -90.0
        var bassLinearSum: Float = 0
        let bassBandLimit = 8 // ~35 Hz .. ~155 Hz

        for b in 0..<Self.bandCount {
            let lo = bandMinBins[b]
            let hi = bandMaxBins[b]
            var peakSq: Float = 0
            var sumSq: Float = 0
            let count = max(1, hi - lo + 1)
            for bin in lo...hi {
                let rawMag = magnitudes[bin]
                let m: Float = rawMag.isFinite ? max(rawMag, 0) : 0
                sumSq += m
                if m > peakSq { peakSq = m }
            }
            let meanSq = (sumSq / Float(count)) * 0.65 + peakSq * 0.35
            let rawAmp = sqrtf(max(meanSq, 0)) * invScale
            let amp: Float = rawAmp.isFinite ? rawAmp : 0
            let rawDB = 20.0 * log10f(amp + 1e-6)
            let db: Float = rawDB.isFinite ? rawDB : -90.0
            if db > framePeakDB { framePeakDB = db }
            if b < bassBandLimit {
                let weight: Float = (b >= 1 && b <= 5) ? 1.30 : 0.85
                bassLinearSum += amp * weight
            }
            bandValues[b] = db
        }

        let sens = state.sensitivity.isFinite ? state.sensitivity : 1.0
        if !framePeakDB.isFinite || framePeakDB < -68.0 {
            let nextPunch = state.beatPunch * 0.68
            let nextBass = state.bassLevel * 0.72
            let nextAvg = state.avgBass * 0.90
            state.beatPunch = nextPunch.isFinite ? nextPunch : 0
            state.bassLevel = nextBass.isFinite ? nextBass : 0
            state.avgBass = nextAvg.isFinite ? nextAvg : 0.02
            for b in 0..<Self.bandCount {
                bandValues[b] = 0
            }
        } else {
            // Dynamic AGC over ~2.5s window
            if !state.agcPeakDB.isFinite { state.agcPeakDB = -24.0 }
            if framePeakDB > state.agcPeakDB {
                state.agcPeakDB += (framePeakDB - state.agcPeakDB) * 0.38
            } else {
                state.agcPeakDB = max(-38.0, state.agcPeakDB - 0.08)
            }
            if !state.agcPeakDB.isFinite { state.agcPeakDB = -24.0 }
            let floorDB = max(-68.0, state.agcPeakDB - 38.0)
            let rangeDB = max(12.0, state.agcPeakDB - floorDB)

            for b in 0..<Self.bandCount {
                let db = bandValues[b]
                let normRaw = (db - floorDB) / rangeDB
                let norm: Float = normRaw.isFinite ? min(max(normRaw, 0), 1.0) : 0
                let shapedRaw = tanhf(norm * (0.85 + 0.55 * sens))
                let shaped: Float = shapedRaw.isFinite ? min(max(shapedRaw, 0), 1.0) : 0
                bandValues[b] = shaped
            }

            // Calibrated Kick / Sub-Bass Onset detector (35-150 Hz):
            // Triggers sharply on transients and drops close to 0 between beats.
            let rawBassCalc = bassLinearSum / Float(bassBandLimit)
            let rawBass: Float = rawBassCalc.isFinite ? max(rawBassCalc, 0) : 0
            if !state.agcLinearBassPeak.isFinite { state.agcLinearBassPeak = 0.08 }
            if rawBass > state.agcLinearBassPeak {
                state.agcLinearBassPeak += (rawBass - state.agcLinearBassPeak) * 0.45
            } else {
                state.agcLinearBassPeak = max(0.008, state.agcLinearBassPeak * 0.990)
            }
            if !state.agcLinearBassPeak.isFinite { state.agcLinearBassPeak = 0.08 }

            let normBassCalc = rawBass / max(state.agcLinearBassPeak, 0.008)
            let normBass: Float = normBassCalc.isFinite ? min(max(normBassCalc, 0), 1.5) : 0

            let nextAvg = state.avgBass + (normBass - state.avgBass) * 0.12
            state.avgBass = nextAvg.isFinite ? nextAvg : 0.02
            let ratioCalc = normBass / max(state.avgBass, 0.025)
            let ratio: Float = ratioCalc.isFinite ? ratioCalc : 0
            let bassFlux = max(0, ratio - 1.12)
            let rawPunch = min(2.4, bassFlux * 2.15)
            let shapedPunchCalc = tanhf(rawPunch * sens)
            let shapedPunch: Float = shapedPunchCalc.isFinite ? min(max(shapedPunchCalc, 0), 1.0) : 0

            let nextPunch = shapedPunch > state.beatPunch
                ? shapedPunch
                : state.beatPunch * 0.76
            state.beatPunch = nextPunch.isFinite ? min(max(nextPunch, 0), 1.0) : 0

            let shapedBassCalc = tanhf(normBass * 0.90 * sens)
            let shapedBass: Float = shapedBassCalc.isFinite ? min(max(shapedBassCalc, 0), 1.0) : 0
            let bassAlpha: Float = shapedBass > state.bassLevel ? 0.65 : 0.22
            let nextBass = state.bassLevel + (shapedBass - state.bassLevel) * bassAlpha
            state.bassLevel = nextBass.isFinite ? min(max(nextBass, 0), 1.0) : 0
        }

        // Record into fixed latency-compensation ring buffer (0 allocations)
        let slot = state.historyWriteIdx
        historyMeta[slot] = HistoryMeta(
            timestamp: now,
            beatPunch: state.beatPunch,
            bassLevel: state.bassLevel
        )
        let dst = historyBands + (slot * Self.bandCount)
        dst.update(from: bandValues, count: Self.bandCount)
        state.historyWriteIdx = (slot + 1) % Self.historyCapacity
        if state.historyCount < Self.historyCapacity {
            state.historyCount += 1
        }
    }

    func readSnapshot(
        targetTime: CFTimeInterval,
        into outBands: inout [Float]
    ) -> (beatPunch: Float, bassLevel: Float, lastSampleTime: CFTimeInterval) {
        os_unfair_lock_lock(stateLock)
        defer { os_unfair_lock_unlock(stateLock) }

        if outBands.count != Self.bandCount {
            outBands = Array(repeating: 0, count: Self.bandCount)
        }
        guard state.historyCount > 0 else {
            for i in 0..<Self.bandCount { outBands[i] = 0 }
            return (0, 0, state.lastSampleTime)
        }

        // Walk backward from newest slot to find the freshest entry with timestamp <= targetTime
        var chosenSlot = (state.historyWriteIdx - 1 + Self.historyCapacity) % Self.historyCapacity
        var oldestSlot = chosenSlot
        for offset in 0..<state.historyCount {
            let idx = (state.historyWriteIdx - 1 - offset + Self.historyCapacity) % Self.historyCapacity
            oldestSlot = idx
            if historyMeta[idx].timestamp <= targetTime {
                chosenSlot = idx
                break
            }
        }
        // If all buffered frames are slightly newer than targetTime, pick the oldest buffered frame
        if historyMeta[chosenSlot].timestamp > targetTime {
            chosenSlot = oldestSlot
        }

        let meta = historyMeta[chosenSlot]
        let src = historyBands + (chosenSlot * Self.bandCount)
        for i in 0..<Self.bandCount {
            let v = src[i]
            outBands[i] = v.isFinite ? min(max(v, 0), 1.0) : 0
        }
        let punch = meta.beatPunch.isFinite ? min(max(meta.beatPunch, 0), 1.0) : 0
        let bass = meta.bassLevel.isFinite ? min(max(meta.bassLevel, 0), 1.0) : 0
        return (punch, bass, state.lastSampleTime)
    }
}

/// Non-isolated audio-thread bridge using `os_unfair_lock_trylock` so real-time audio callbacks
/// never touch `@MainActor` isolation or block on main-thread locks.
private final class SharedBeatBridge: @unchecked Sendable {
    static let shared = SharedBeatBridge()

    let analyzer = RealTimeAudioAnalyzer()
    private let activeLock: UnsafeMutablePointer<os_unfair_lock>
    private var _isActive = false

    private init() {
        activeLock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        activeLock.initialize(to: os_unfair_lock())
    }

    deinit {
        activeLock.deinitialize(count: 1)
        activeLock.deallocate()
    }

    func setActive(_ active: Bool) {
        os_unfair_lock_lock(activeLock)
        _isActive = active
        os_unfair_lock_unlock(activeLock)
    }

    var isActiveTry: Bool {
        guard os_unfair_lock_trylock(activeLock) else { return false }
        let value = _isActive
        os_unfair_lock_unlock(activeLock)
        return value
    }

    func processIfActive(_ samples: UnsafePointer<Float>, frameCount: Int, sampleRate: Double) {
        guard isActiveTry else { return }
        analyzer.processSamples(samples, frameCount: frameCount, sampleRate: sampleRate)
    }
}

/// Isolated beat-intensity & 32-band FFT spectrum store observed ONLY by `CoverBeatGlowView` and `CoverBorderEqualizerView`.
@MainActor
final class AudioBeatStore: ObservableObject {
    static let shared = AudioBeatStore()
    static let bandCount = RealTimeAudioAnalyzer.bandCount

    @Published private(set) var hasRealAudioSignal: Bool = false
    @Published private(set) var beatPunch: CGFloat = 0
    @Published private(set) var bassLevel: CGFloat = 0
    @Published private(set) var bands: [CGFloat] = Array(repeating: 0, count: RealTimeAudioAnalyzer.bandCount)
    @Published private(set) var beatIntensity: CGFloat = 0

    private var isPlaying = false
    private var isNowPlayingVisible = false
    private var isSceneActive = true
    private var usesEngineTap = false
    private var bandsEnabled = true

    private var pollingTask: Task<Void, Never>?
    private var scratchBands: [Float] = Array(repeating: 0, count: RealTimeAudioAnalyzer.bandCount)
    private var displayPunch: CGFloat = 0
    private var displayBass: CGFloat = 0
    private var cachedOutputLatency: TimeInterval = 0.04
    private var lastLatencyRefresh: CFTimeInterval = 0

    private init() {
        _ = SharedBeatBridge.shared
    }

    nonisolated static var shouldProcessAudioTap: Bool {
        SharedBeatBridge.shared.isActiveTry
    }

    nonisolated static func processAudioSamples(_ samples: UnsafePointer<Float>, frameCount: Int, sampleRate: Double) {
        SharedBeatBridge.shared.analyzer.processSamples(samples, frameCount: frameCount, sampleRate: sampleRate)
    }

    nonisolated static func processAudioSamplesIfActive(_ samples: UnsafePointer<Float>, frameCount: Int, sampleRate: Double) {
        SharedBeatBridge.shared.processIfActive(samples, frameCount: frameCount, sampleRate: sampleRate)
    }

    nonisolated var shouldProcessAudioTap: Bool {
        SharedBeatBridge.shared.isActiveTry
    }

    nonisolated func processAudioThreadSamples(_ samples: UnsafePointer<Float>, frameCount: Int, sampleRate: Double) {
        SharedBeatBridge.shared.processIfActive(samples, frameCount: frameCount, sampleRate: sampleRate)
    }

    func setBandsEnabled(_ enabled: Bool) {
        guard bandsEnabled != enabled else { return }
        bandsEnabled = enabled
        if !enabled && bands.contains(where: { $0 > 0.001 }) {
            bands = Array(repeating: 0, count: Self.bandCount)
        }
    }

    func setSensitivity(_ sensitivity: Double) {
        SharedBeatBridge.shared.analyzer.setSensitivity(sensitivity)
    }

    func updateState(isPlaying: Bool, isNowPlayingVisible: Bool, isSceneActive: Bool, usesEngineTap: Bool) {
        self.isPlaying = isPlaying
        self.isNowPlayingVisible = isNowPlayingVisible
        self.isSceneActive = isSceneActive
        self.usesEngineTap = usesEngineTap

        let shouldAnimate = isPlaying && isNowPlayingVisible && isSceneActive
        SharedBeatBridge.shared.setActive(shouldAnimate)

        if !shouldAnimate {
            pollingTask?.cancel()
            pollingTask = nil
            SharedBeatBridge.shared.analyzer.reset()
            decayToZero()
            return
        }

        refreshOutputLatency(force: true)
        startPollingLoop()
    }

    private func refreshOutputLatency(force: Bool = false) {
        let now = CACurrentMediaTime()
        guard force || (now - lastLatencyRefresh) >= 0.5 else { return }
        lastLatencyRefresh = now
        let session = AVAudioSession.sharedInstance()
        let raw = session.outputLatency + session.ioBufferDuration
        cachedOutputLatency = raw.isFinite ? min(max(raw, 0), 0.35) : 0.04
    }

    private func startPollingLoop() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard self.isPlaying && self.isNowPlayingVisible && self.isSceneActive else {
                    self.decayToZero()
                    return
                }

                self.refreshOutputLatency()
                let now = CACurrentMediaTime()
                let targetTime = now - self.cachedOutputLatency
                let snap = SharedBeatBridge.shared.analyzer.readSnapshot(targetTime: targetTime, into: &self.scratchBands)
                let hasReal = snap.lastSampleTime > 0 && (now - snap.lastSampleTime) <= 0.30

                if hasReal {
                    if !self.hasRealAudioSignal {
                        self.hasRealAudioSignal = true
                    }

                    // Instantaneous attack on kick onset, snappy elastic falloff
                    let safePunch = snap.beatPunch.isFinite ? min(max(snap.beatPunch, 0), 1) : 0
                    let safeBass = snap.bassLevel.isFinite ? min(max(snap.bassLevel, 0), 1) : 0
                    let newPunch = CGFloat(safePunch)
                    let newBass = CGFloat(safeBass)
                    self.displayPunch = max(newPunch, self.displayPunch * 0.78)
                    self.displayBass = max(newBass, self.displayBass * 0.82)

                    let punchChanged = abs(self.displayPunch - self.beatPunch) > 0.004
                    let bassChanged = abs(self.displayBass - self.bassLevel) > 0.004

                    if punchChanged {
                        self.beatPunch = self.displayPunch
                        self.beatIntensity = self.displayPunch
                    }
                    if bassChanged {
                        self.bassLevel = self.displayBass
                    }

                    if self.bandsEnabled {
                        var bandsChanged = false
                        var nextBands = self.bands
                        if nextBands.count != Self.bandCount {
                            nextBands = Array(repeating: 0, count: Self.bandCount)
                            bandsChanged = true
                        }
                        for i in 0..<Self.bandCount {
                            let rawVal = self.scratchBands[i]
                            let val = CGFloat(rawVal.isFinite ? min(max(rawVal, 0), 1) : 0)
                            if abs(val - nextBands[i]) > 0.006 {
                                bandsChanged = true
                            }
                            nextBands[i] = val
                        }
                        if bandsChanged {
                            self.bands = nextBands
                        }
                    }

                    try? await Task.sleep(nanoseconds: 28_000_000) // ~35 Hz for real FFT
                } else {
                    // Remote HLS or non-tappable stream: no fake sine wave, no 40 Hz redraw spam
                    if self.hasRealAudioSignal {
                        self.hasRealAudioSignal = false
                    }
                    self.clearPublishedLevelsIfNeeded()
                    try? await Task.sleep(nanoseconds: 250_000_000) // 4 Hz passive check
                }
            }
        }
    }

    private func clearPublishedLevelsIfNeeded() {
        displayPunch = 0
        displayBass = 0
        if beatPunch > 0.001 { beatPunch = 0 }
        if bassLevel > 0.001 { bassLevel = 0 }
        if beatIntensity > 0.001 { beatIntensity = 0 }
        if bands.contains(where: { $0 > 0.001 }) {
            bands = Array(repeating: 0, count: Self.bandCount)
        }
    }

    private func decayToZero() {
        if hasRealAudioSignal {
            hasRealAudioSignal = false
        }
        clearPublishedLevelsIfNeeded()
    }
}
