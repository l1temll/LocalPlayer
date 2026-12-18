import Foundation
import Combine
import QuartzCore
import Accelerate
import os

/// Real-time 1024-point FFT + Kick/Sub-Bass Onset detector with zero heap allocations on the audio thread.
private final class RealTimeAudioAnalyzer: @unchecked Sendable {
    static let fftSize = 1024
    static let halfSize = 512
    static let log2n = 10
    static let bandCount = 32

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
    }

    private let lock = OSAllocatedUnfairLock(initialState: MutableState())
    private let fftSetup: FFTSetup?

    // Pre-allocated DSP buffers (allocated once in init, freed in deinit)
    private let ringBuffer: UnsafeMutablePointer<Float>
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let realBuf: UnsafeMutablePointer<Float>
    private let imagBuf: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>
    private let bandMinBins: UnsafeMutablePointer<Int>
    private let bandMaxBins: UnsafeMutablePointer<Int>
    private let bandValues: UnsafeMutablePointer<Float>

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
            ringBuffer.initialize(repeating: 0, count: Self.fftSize)
            bandValues.initialize(repeating: 0, count: Self.bandCount)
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

            // Copy only the freshest 1024 samples sequentially (zero heap allocations, no aliasing stride)
            let takeCount = min(frameCount, Self.fftSize)
            let startOffset = frameCount - takeCount
            var writeIdx = state.ringWriteIdx
            for i in 0..<takeCount {
                ringBuffer[writeIdx] = samples[startOffset + i]
                writeIdx = (writeIdx + 1) & (Self.fftSize - 1)
            }
            state.ringWriteIdx = writeIdx
            state.lastSampleTime = now

            guard now - state.lastFFTTime >= 0.022, let fftSetup else { return }
            state.lastFFTTime = now

            // Unroll ring buffer in chronological order into `windowed`
            let tailCount = Self.fftSize - writeIdx
            if tailCount > 0 {
                windowed.update(from: ringBuffer + writeIdx, count: tailCount)
            }
            if writeIdx > 0 {
                (windowed + tailCount).update(from: ringBuffer, count: writeIdx)
            }

            // Apply Hann window
            vDSP_vmul(windowed, 1, window, 1, windowed, 1, vDSP_Length(Self.fftSize))

            // Real-to-complex FFT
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
                    // Weight sub/punch bass (45-120 Hz) strongly
                    let weight: Float = (b >= 1 && b <= 5) ? 1.25 : 0.85
                    bassLinearSum += amp * weight
                }
                // Temporarily store dB in bandValues[b] before AGC normalization
                bandValues[b] = db
            }

            let sens = state.sensitivity
            if framePeakDB < -68.0 {
                // True silence
                state.beatPunch *= 0.72
                state.bassLevel *= 0.75
                state.avgBass *= 0.90
                for b in 0..<Self.bandCount {
                    bandValues[b] = 0
                }
                return
            }

            // Dynamic AGC over ~2.5s window
            if framePeakDB > state.agcPeakDB {
                state.agcPeakDB += (framePeakDB - state.agcPeakDB) * 0.35
            } else {
                state.agcPeakDB = max(-38.0, state.agcPeakDB - 0.08)
            }
            let floorDB = max(-68.0, state.agcPeakDB - 40.0)
            let rangeDB = max(12.0, state.agcPeakDB - floorDB)

            for b in 0..<Self.bandCount {
                let db = bandValues[b]
                let norm = min(max((db - floorDB) / rangeDB, 0), 1.0)
                let shaped = tanhf(norm * (0.85 + 0.55 * sens))
                bandValues[b] = min(max(shaped, 0), 1.0)
            }

            // Bass onset / kick detector (35-150 Hz)
            let rawBass = bassLinearSum / Float(bassBandLimit)
            if rawBass > state.agcLinearBassPeak {
                state.agcLinearBassPeak += (rawBass - state.agcLinearBassPeak) * 0.42
            } else {
                state.agcLinearBassPeak = max(0.008, state.agcLinearBassPeak * 0.992)
            }
            let normBass = min(max(rawBass / max(state.agcLinearBassPeak, 0.008), 0), 1.4)

            state.avgBass += (normBass - state.avgBass) * 0.14
            let bassFlux = max(0, (normBass - state.avgBass * 1.08) / max(state.avgBass, 0.02))
            let rawPunch = min(2.0, bassFlux * 1.45 + max(0, normBass - 0.60) * 0.45)
            let shapedPunch = tanhf(rawPunch * sens)

            if shapedPunch > state.beatPunch {
                state.beatPunch = shapedPunch
            } else {
                state.beatPunch *= 0.82
            }

            let shapedBass = tanhf(normBass * 0.85 * sens)
            let bassAlpha: Float = shapedBass > state.bassLevel ? 0.58 : 0.16
            state.bassLevel += (shapedBass - state.bassLevel) * bassAlpha
        }
    }

    func readSnapshot(into outBands: inout [Float]) -> (beatPunch: Float, bassLevel: Float, timestamp: CFTimeInterval) {
        lock.withLock { state in
            if outBands.count != Self.bandCount {
                outBands = Array(repeating: 0, count: Self.bandCount)
            }
            for i in 0..<Self.bandCount {
                outBands[i] = bandValues[i]
            }
            return (state.beatPunch, state.bassLevel, state.lastSampleTime)
        }
    }
}

/// Isolated beat-intensity & 32-band FFT spectrum store observed ONLY by NowPlaying visualizer views.
@MainActor
final class AudioBeatStore: ObservableObject {
    static let shared = AudioBeatStore()
    static let bandCount = RealTimeAudioAnalyzer.bandCount

    @Published private(set) var beatPunch: CGFloat = 0
    @Published private(set) var bassLevel: CGFloat = 0
    @Published private(set) var bands: [CGFloat] = Array(repeating: 0, count: RealTimeAudioAnalyzer.bandCount)
    @Published private(set) var beatIntensity: CGFloat = 0

    private let analyzer = RealTimeAudioAnalyzer()
    private let activeFlagLock = OSAllocatedUnfairLock(initialState: false)

    private var isPlaying = false
    private var isNowPlayingVisible = false
    private var isSceneActive = true
    private var usesRealTap = false

    private var pollingTask: Task<Void, Never>?
    private var scratchBands: [Float] = Array(repeating: 0, count: RealTimeAudioAnalyzer.bandCount)
    private var smoothedBands: [CGFloat] = Array(repeating: 0, count: RealTimeAudioAnalyzer.bandCount)
    private var smoothedPunch: CGFloat = 0
    private var smoothedBass: CGFloat = 0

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
        self.usesRealTap = usesEngineTap

        let shouldAnimate = isPlaying && isNowPlayingVisible && isSceneActive
        activeFlagLock.withLock { $0 = shouldAnimate }

        if !shouldAnimate {
            pollingTask?.cancel()
            pollingTask = nil
            analyzer.reset()
            decayToZero()
            return
        }

        startPollingLoop()
    }

    private func startPollingLoop() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            var phase: Double = Double.random(in: 0...(.pi * 2))
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000) // ~40 Hz smooth FFT update
                guard !Task.isCancelled, let self else { return }
                guard self.isPlaying && self.isNowPlayingVisible && self.isSceneActive else {
                    self.decayToZero()
                    return
                }

                let snap = self.analyzer.readSnapshot(into: &self.scratchBands)
                let now = CACurrentMediaTime()

                if snap.timestamp > 0 && (now - snap.timestamp) <= 0.30 {
                    // Real FFT + kick onset data from AVAudioEngine or MTAudioProcessingTap
                    let targetPunch = CGFloat(min(max(snap.beatPunch, 0), 1))
                    let targetBass = CGFloat(min(max(snap.bassLevel, 0), 1))
                    self.smoothedPunch = targetPunch > self.smoothedPunch
                        ? targetPunch
                        : self.smoothedPunch + (targetPunch - self.smoothedPunch) * 0.42
                    self.smoothedBass += (targetBass - self.smoothedBass) * (targetBass > self.smoothedBass ? 0.60 : 0.25)

                    var nextBands = self.bands
                    if nextBands.count != Self.bandCount {
                        nextBands = Array(repeating: 0, count: Self.bandCount)
                    }
                    for i in 0..<Self.bandCount {
                        let target = CGFloat(self.scratchBands[i])
                        let alpha: CGFloat = target > self.smoothedBands[i] ? 0.65 : 0.30
                        self.smoothedBands[i] += (target - self.smoothedBands[i]) * alpha
                        nextBands[i] = self.smoothedBands[i]
                    }

                    self.beatPunch = self.smoothedPunch
                    self.bassLevel = self.smoothedBass
                    self.beatIntensity = self.smoothedPunch
                    self.bands = nextBands
                } else {
                    // Graceful adaptive fallback only for un-tappable remote HLS streams
                    phase += 0.16
                    let kick = pow(0.5 + 0.5 * sin(phase), 3.2)
                    let groove = 0.5 + 0.5 * sin(phase * 0.5 + 0.8)
                    let targetPunch = CGFloat(min(1.0, max(0.05, kick * 0.85)))
                    let targetBass = CGFloat(min(1.0, max(0.12, kick * 0.55 + groove * 0.35)))
                    self.smoothedPunch += (targetPunch - self.smoothedPunch) * (targetPunch > self.smoothedPunch ? 0.55 : 0.22)
                    self.smoothedBass += (targetBass - self.smoothedBass) * 0.28

                    var nextBands = Array(repeating: CGFloat(0), count: Self.bandCount)
                    for i in 0..<Self.bandCount {
                        let normIdx = Double(i) / Double(Self.bandCount - 1)
                        let bassBias = max(0.0, 1.0 - normIdx * 1.4)
                        let wave = 0.5 + 0.5 * sin(phase * (1.2 + normIdx * 2.1) + Double(i) * 0.45)
                        let val = CGFloat(min(1.0, max(0.06, Double(self.smoothedBass) * bassBias * 0.85 + wave * 0.35)))
                        self.smoothedBands[i] += (val - self.smoothedBands[i]) * 0.35
                        nextBands[i] = self.smoothedBands[i]
                    }

                    self.beatPunch = self.smoothedPunch
                    self.bassLevel = self.smoothedBass
                    self.beatIntensity = self.smoothedPunch
                    self.bands = nextBands
                }
            }
        }
    }

    private func decayToZero() {
        smoothedPunch = 0
        smoothedBass = 0
        for i in 0..<smoothedBands.count {
            smoothedBands[i] = 0
        }
        if beatPunch > 0.001 { beatPunch = 0 }
        if bassLevel > 0.001 { bassLevel = 0 }
        if beatIntensity > 0.001 { beatIntensity = 0 }
        if bands.contains(where: { $0 > 0.001 }) {
            bands = Array(repeating: 0, count: Self.bandCount)
        }
    }
}
