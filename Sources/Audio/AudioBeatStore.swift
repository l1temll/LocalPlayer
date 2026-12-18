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

    private let lock = OSAllocatedUnfairLock(initialState: MutableState())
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
    }

    private func recomputeBinMappingUnsafe(sampleRate: Double) {
        let sr = max(sampleRate, 8000)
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
        let clamped = Float(min(max(value, 0.3), 2.5))
        lock.withLock { state in
            state.sensitivity = clamped
        }
    }

    func reset() {
        lock.withLock { state in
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
    }

    func processSamples(_ samples: UnsafePointer<Float>, frameCount: Int, sampleRate: Double) {
        guard frameCount > 0 else { return }
        let now = CACurrentMediaTime()

        lock.withLock { state in
            if sampleRate > 8000 && abs(sampleRate - state.sampleRate) > 1.0 {
                state.sampleRate = sampleRate
                recomputeBinMappingUnsafe(sampleRate: sampleRate)
            }

            let takeCount = min(frameCount, Self.fftSize)
            let startOffset = frameCount - takeCount
            var writeIdx = state.ringWriteIdx
            for i in 0..<takeCount {
                ringBuffer[writeIdx] = samples[startOffset + i]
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
                    let m = magnitudes[bin]
                    sumSq += m
                    if m > peakSq { peakSq = m }
                }
                let meanSq = (sumSq / Float(count)) * 0.65 + peakSq * 0.35
                let amp = sqrtf(max(meanSq, 0)) * invScale
                let db = 20.0 * log10f(amp + 1e-6)
                if db > framePeakDB { framePeakDB = db }
                if b < bassBandLimit {
                    let weight: Float = (b >= 1 && b <= 5) ? 1.30 : 0.85
                    bassLinearSum += amp * weight
                }
                bandValues[b] = db
            }

            let sens = state.sensitivity
            if framePeakDB < -68.0 {
                state.beatPunch *= 0.68
                state.bassLevel *= 0.72
                state.avgBass *= 0.90
                for b in 0..<Self.bandCount {
                    bandValues[b] = 0
                }
            } else {
                // Dynamic AGC over ~2.5s window
                if framePeakDB > state.agcPeakDB {
                    state.agcPeakDB += (framePeakDB - state.agcPeakDB) * 0.38
                } else {
                    state.agcPeakDB = max(-38.0, state.agcPeakDB - 0.08)
                }
                let floorDB = max(-68.0, state.agcPeakDB - 38.0)
                let rangeDB = max(12.0, state.agcPeakDB - floorDB)

                for b in 0..<Self.bandCount {
                    let db = bandValues[b]
                    let norm = min(max((db - floorDB) / rangeDB, 0), 1.0)
                    let shaped = tanhf(norm * (0.85 + 0.55 * sens))
                    bandValues[b] = min(max(shaped, 0), 1.0)
                }

                // Calibrated Kick / Sub-Bass Onset detector (35-150 Hz):
                // Triggers sharply on transients and drops close to 0 between beats.
                let rawBass = bassLinearSum / Float(bassBandLimit)
                if rawBass > state.agcLinearBassPeak {
                    state.agcLinearBassPeak += (rawBass - state.agcLinearBassPeak) * 0.45
                } else {
                    state.agcLinearBassPeak = max(0.008, state.agcLinearBassPeak * 0.990)
                }
                let normBass = min(max(rawBass / max(state.agcLinearBassPeak, 0.008), 0), 1.5)

                state.avgBass += (normBass - state.avgBass) * 0.12
                let ratio = normBass / max(state.avgBass, 0.025)
                let bassFlux = max(0, ratio - 1.12)
                let rawPunch = min(2.4, bassFlux * 2.15)
                let shapedPunch = tanhf(rawPunch * sens)

                state.beatPunch = shapedPunch > state.beatPunch
                    ? shapedPunch
                    : state.beatPunch * 0.76

                let shapedBass = tanhf(normBass * 0.90 * sens)
                let bassAlpha: Float = shapedBass > state.bassLevel ? 0.65 : 0.22
                state.bassLevel += (shapedBass - state.bassLevel) * bassAlpha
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
    }

    func readSnapshot(
        targetTime: CFTimeInterval,
        into outBands: inout [Float]
    ) -> (beatPunch: Float, bassLevel: Float, lastSampleTime: CFTimeInterval) {
        lock.withLock { state in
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
                outBands[i] = src[i]
            }
            return (meta.beatPunch, meta.bassLevel, state.lastSampleTime)
        }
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

    private let analyzer = RealTimeAudioAnalyzer()
    private let activeFlagLock = OSAllocatedUnfairLock(initialState: false)

    private var isPlaying = false
    private var isNowPlayingVisible = false
    private var isSceneActive = true
    private var usesEngineTap = false

    private var pollingTask: Task<Void, Never>?
    private var scratchBands: [Float] = Array(repeating: 0, count: RealTimeAudioAnalyzer.bandCount)
    private var displayPunch: CGFloat = 0
    private var displayBass: CGFloat = 0
    private var cachedOutputLatency: TimeInterval = 0.04
    private var lastLatencyRefresh: CFTimeInterval = 0

    private init() {}

    nonisolated var shouldProcessAudioTap: Bool {
        activeFlagLock.withLock { $0 }
    }

    nonisolated func processAudioThreadSamples(_ samples: UnsafePointer<Float>, frameCount: Int, sampleRate: Double) {
        guard shouldProcessAudioTap else { return }
        analyzer.processSamples(samples, frameCount: frameCount, sampleRate: sampleRate)
    }

    func setSensitivity(_ sensitivity: Double) {
        analyzer.setSensitivity(sensitivity)
    }

    func updateState(isPlaying: Bool, isNowPlayingVisible: Bool, isSceneActive: Bool, usesEngineTap: Bool) {
        self.isPlaying = isPlaying
        self.isNowPlayingVisible = isNowPlayingVisible
        self.isSceneActive = isSceneActive
        self.usesEngineTap = usesEngineTap

        let shouldAnimate = isPlaying && isNowPlayingVisible && isSceneActive
        activeFlagLock.withLock { $0 = shouldAnimate }

        if !shouldAnimate {
            pollingTask?.cancel()
            pollingTask = nil
            analyzer.reset()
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
        cachedOutputLatency = min(max(raw, 0), 0.35)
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
                let snap = self.analyzer.readSnapshot(targetTime: targetTime, into: &self.scratchBands)
                let hasReal = snap.lastSampleTime > 0 && (now - snap.lastSampleTime) <= 0.30

                if hasReal {
                    if !self.hasRealAudioSignal {
                        self.hasRealAudioSignal = true
                    }

                    // Instantaneous attack on kick onset, snappy elastic falloff
                    let newPunch = CGFloat(min(max(snap.beatPunch, 0), 1))
                    let newBass = CGFloat(min(max(snap.bassLevel, 0), 1))
                    self.displayPunch = max(newPunch, self.displayPunch * 0.78)
                    self.displayBass = max(newBass, self.displayBass * 0.82)

                    let punchChanged = abs(self.displayPunch - self.beatPunch) > 0.004
                    let bassChanged = abs(self.displayBass - self.bassLevel) > 0.004

                    var bandsChanged = false
                    var nextBands = self.bands
                    if nextBands.count != Self.bandCount {
                        nextBands = Array(repeating: 0, count: Self.bandCount)
                        bandsChanged = true
                    }
                    for i in 0..<Self.bandCount {
                        let val = CGFloat(min(max(self.scratchBands[i], 0), 1))
                        if abs(val - nextBands[i]) > 0.006 {
                            bandsChanged = true
                        }
                        nextBands[i] = val
                    }

                    if punchChanged {
                        self.beatPunch = self.displayPunch
                        self.beatIntensity = self.displayPunch
                    }
                    if bassChanged {
                        self.bassLevel = self.displayBass
                    }
                    if bandsChanged {
                        self.bands = nextBands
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
