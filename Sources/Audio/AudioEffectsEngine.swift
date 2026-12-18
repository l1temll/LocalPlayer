import Foundation
import AVFoundation
import Combine
import QuartzCore

enum EqualizerPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case flat = "Выкл (Flat)"
    case slowedReverb = "Slowed + Reverb"
    case nightcore = "Nightcore"
    case bassBoost = "Bass Boost"
    case vocal = "Вокал"
    case electronic = "Электроника"
    case rock = "Рок"
    case softEvening = "Мягкий вечер"
    case custom = "Свой"

    var id: String { rawValue }

    var defaultConfig: EqualizerConfig {
        switch self {
        case .flat:
            return EqualizerConfig(preset: .flat, bandGains: [0, 0, 0, 0, 0, 0, 0, 0], speedRate: 1.0, pitchCents: 0, reverbMix: 0)
        case .slowedReverb:
            return EqualizerConfig(preset: .slowedReverb, bandGains: [3.5, 2.5, 0.5, 0, -0.5, -1.0, -1.5, -2.0], speedRate: 0.84, pitchCents: -200, reverbMix: 32)
        case .nightcore:
            return EqualizerConfig(preset: .nightcore, bandGains: [1.5, 0.5, 0, 0.5, 1.5, 2.5, 2.0, 1.5], speedRate: 1.22, pitchCents: 250, reverbMix: 0)
        case .bassBoost:
            return EqualizerConfig(preset: .bassBoost, bandGains: [8.0, 6.0, 2.5, 0, 0, 0.5, 1.0, 1.0], speedRate: 1.0, pitchCents: 0, reverbMix: 0)
        case .vocal:
            return EqualizerConfig(preset: .vocal, bandGains: [-2.5, -1.5, 1.5, 4.5, 5.5, 3.0, 1.0, 0], speedRate: 1.0, pitchCents: 0, reverbMix: 0)
        case .electronic:
            return EqualizerConfig(preset: .electronic, bandGains: [5.5, 4.0, 0, -1.0, 1.5, 4.0, 5.0, 4.5], speedRate: 1.0, pitchCents: 0, reverbMix: 0)
        case .rock:
            return EqualizerConfig(preset: .rock, bandGains: [4.5, 3.0, -1.0, -0.5, 2.5, 4.5, 5.5, 4.5], speedRate: 1.0, pitchCents: 0, reverbMix: 0)
        case .softEvening:
            return EqualizerConfig(preset: .softEvening, bandGains: [2.5, 2.0, 1.0, 0, -1.5, -2.5, -3.5, -4.5], speedRate: 1.0, pitchCents: 0, reverbMix: 12)
        case .custom:
            return EqualizerConfig(preset: .custom, bandGains: [0, 0, 0, 0, 0, 0, 0, 0], speedRate: 1.0, pitchCents: 0, reverbMix: 0)
        }
    }
}

struct EqualizerConfig: Codable, Equatable, Sendable {
    static let bandFrequencies: [Float] = [60, 150, 400, 1000, 2400, 6000, 12000, 16000]
    static let bandLabels: [String] = ["60", "150", "400", "1K", "2.4K", "6K", "12K", "16K"]

    var preset: EqualizerPreset = .flat
    var bandGains: [Float] = Array(repeating: 0, count: 8)
    var speedRate: Float = 1.0
    var pitchCents: Float = 0.0
    var reverbMix: Float = 0.0

    var isEffectActive: Bool {
        if preset != .flat { return true }
        if abs(speedRate - 1.0) > 0.01 { return true }
        if abs(pitchCents) > 5.0 { return true }
        if reverbMix > 0.5 { return true }
        return bandGains.contains { abs($0) > 0.1 }
    }
}

@MainActor
final class AudioEffectsEngine: ObservableObject {
    static let shared = AudioEffectsEngine()

    @Published var config: EqualizerConfig {
        didSet {
            saveConfig()
            applyEffectsParameters()
        }
    }

    var onTrackFinished: (() -> Void)?

    private let engine = AVAudioEngine()
    private let nodeA = AVAudioPlayerNode()
    private let nodeB = AVAudioPlayerNode()
    private let subMixer = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: 8)
    private let reverb = AVAudioUnitReverb()

    private var usingNodeA = true
    private var isEngineConfigured = false
    private var hasBeatTap = false

    private var activeFile: AVAudioFile?
    private var activeFileURL: URL?
    private var activeSampleRate: Double = 44100
    private var activeTotalFrames: AVAudioFramePosition = 0
    private var seekFrameOffset: AVAudioFramePosition = 0
    private var activeScheduleToken = UUID()

    private var secondaryFile: AVAudioFile?
    private var fadeTask: Task<Void, Never>?
    private var crossfadeTask: Task<Void, Never>?

    private(set) var isPlaying = false
    private(set) var duration: Double = 0

    private static let defaultsKey = "lp_equalizer_config_v1"

    private var activeNode: AVAudioPlayerNode { usingNodeA ? nodeA : nodeB }
    private var inactiveNode: AVAudioPlayerNode { usingNodeA ? nodeB : nodeA }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(EqualizerConfig.self, from: data),
           decoded.bandGains.count == 8 {
            self.config = decoded
        } else {
            self.config = EqualizerPreset.flat.defaultConfig
        }
        observeConfigurationChanges()
    }

    private func saveConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    func applyPreset(_ preset: EqualizerPreset) {
        if preset == .custom {
            config.preset = .custom
        } else {
            config = preset.defaultConfig
        }
    }

    func resetToFlat() {
        config = EqualizerPreset.flat.defaultConfig
    }

    private func ensureEngineGraphConfigured() {
        guard !isEngineConfigured else { return }
        isEngineConfigured = true

        engine.attach(nodeA)
        engine.attach(nodeB)
        engine.attach(subMixer)
        engine.attach(timePitch)
        engine.attach(eq)
        engine.attach(reverb)

        for (i, freq) in EqualizerConfig.bandFrequencies.enumerated() {
            let band = eq.bands[i]
            band.filterType = .parametric
            band.frequency = freq
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }

        reverb.loadFactoryPreset(.largeHall2)
        reverb.wetDryMix = 0

        let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)
        engine.connect(nodeA, to: subMixer, format: stereoFormat)
        engine.connect(nodeB, to: subMixer, format: stereoFormat)
        engine.connect(subMixer, to: timePitch, format: nil)
        engine.connect(timePitch, to: eq, format: nil)
        engine.connect(eq, to: reverb, format: nil)
        engine.connect(reverb, to: engine.mainMixerNode, format: nil)

        installBeatTapIfNeeded()
        applyEffectsParameters()
    }

    private func installBeatTapIfNeeded() {
        guard !hasBeatTap else { return }
        hasBeatTap = true
        reverb.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard AudioBeatStore.shared.shouldProcessAudioTap,
                  AudioBeatStore.shared.canDispatchAudioTapSample(now: CACurrentMediaTime()),
                  let channelData = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0 else { return }
            let samples = channelData[0]
            var lp: Float = 0
            var sumSq: Float = 0
            let strideStep = max(1, frameCount / 256)
            var count = 0
            var idx = 0
            while idx < frameCount {
                let s = samples[idx]
                lp += 0.18 * (s - lp)
                sumSq += lp * lp
                count += 1
                idx += strideStep
            }
            guard count > 0 else { return }
            let rms = sqrtf(sumSq / Float(count))
            let normalized = Double(min(max(rms * 5.2, 0), 1))
            AudioBeatStore.shared.pushAudioEngineLevel(normalized)
        }
    }

    private func observeConfigurationChanges() {
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.isPlaying,
                      AudioPlayerManager.shared.isPlaying,
                      let url = self.activeFileURL else { return }
                let resumeAt = self.currentTime()
                try? self.loadAndPlay(url: url, startTime: resumeAt, autoPlay: true)
            }
        }
    }

    private func ensureEngineRunning() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func applyEffectsParameters() {
        timePitch.rate = min(max(config.speedRate, 0.6), 1.5)
        timePitch.pitch = min(max(config.pitchCents, -600), 600)
        reverb.wetDryMix = min(max(config.reverbMix, 0), 60)

        for (i, gain) in config.bandGains.prefix(8).enumerated() {
            eq.bands[i].gain = min(max(gain, -12), 12)
        }
    }

    func canOpenFile(_ url: URL) -> Bool {
        (try? AVAudioFile(forReading: url)) != nil
    }

    func loadAndPlay(url: URL, startTime: Double = 0, autoPlay: Bool = true, fadeInDuration: Double = 0) throws {
        ensureEngineGraphConfigured()
        crossfadeTask?.cancel()
        fadeTask?.cancel()
        stopBothNodes()

        let file = try AVAudioFile(forReading: url)
        activeFile = file
        activeFileURL = url
        activeSampleRate = max(file.processingFormat.sampleRate, 1)
        activeTotalFrames = file.length
        duration = Double(activeTotalFrames) / activeSampleRate

        if engine.isRunning {
            engine.pause()
        }
        engine.disconnectNodeOutput(nodeA)
        engine.disconnectNodeOutput(nodeB)
        engine.connect(nodeA, to: subMixer, format: file.processingFormat)
        engine.connect(nodeB, to: subMixer, format: file.processingFormat)
        try ensureEngineRunning()

        usingNodeA = true
        let safeStart = max(0, min(startTime, max(duration - 0.1, 0)))
        scheduleSegment(on: activeNode, file: file, startTime: safeStart)

        if autoPlay {
            subMixer.outputVolume = 1.0
            activeNode.volume = fadeInDuration > 0 ? 0.0 : 1.0
            activeNode.play()
            isPlaying = true
            if fadeInDuration > 0 {
                rampVolume(of: activeNode, from: 0.0, to: 1.0, duration: fadeInDuration)
            }
        } else {
            isPlaying = false
        }
    }

    func crossfadeTo(url: URL, duration fadeDuration: Double) throws {
        ensureEngineGraphConfigured()
        crossfadeTask?.cancel()
        fadeTask?.cancel()

        let file = try AVAudioFile(forReading: url)
        let newFormat = file.processingFormat
        let outgoing = activeNode
        let incoming = inactiveNode
        let activeFormat = activeFile?.processingFormat ?? outgoing.outputFormat(forBus: 0)
        let incomingBusFormat = incoming.outputFormat(forBus: 0)

        let formatsMatch = abs(newFormat.sampleRate - activeFormat.sampleRate) < 1.0
            && newFormat.channelCount == activeFormat.channelCount
            && abs(newFormat.sampleRate - incomingBusFormat.sampleRate) < 1.0
            && newFormat.channelCount == incomingBusFormat.channelCount

        guard formatsMatch else {
            // Reconfiguring bus formats on a live running AVAudioEngine graph can crash;
            // perform a smooth fade-out, pause/reconfigure graph safely, then fade in.
            let halfDuration = min(max(fadeDuration * 0.4, 0.15), 0.6)
            let outSteps = max(Int(halfDuration * 20), 4)
            let outStepNs = UInt64((halfDuration / Double(outSteps)) * 1_000_000_000)
            let outStartVol = outgoing.volume

            activeScheduleToken = UUID()
            secondaryFile = activeFile
            activeFile = file
            activeFileURL = url
            activeSampleRate = max(newFormat.sampleRate, 1)
            activeTotalFrames = file.length
            duration = Double(activeTotalFrames) / activeSampleRate
            isPlaying = true

            crossfadeTask = Task { @MainActor [weak self] in
                for step in 1...outSteps {
                    try? await Task.sleep(nanoseconds: outStepNs)
                    if Task.isCancelled { return }
                    let t = Float(step) / Float(outSteps)
                    outgoing.volume = outStartVol * (1.0 - t)
                }
                guard let self = self, !Task.isCancelled else { return }

                self.stopBothNodes()
                if self.engine.isRunning {
                    self.engine.pause()
                }
                self.engine.disconnectNodeOutput(self.nodeA)
                self.engine.disconnectNodeOutput(self.nodeB)
                self.engine.connect(self.nodeA, to: self.subMixer, format: newFormat)
                self.engine.connect(self.nodeB, to: self.subMixer, format: newFormat)
                do {
                    try self.ensureEngineRunning()
                } catch {
                    self.secondaryFile = nil
                    self.isPlaying = false
                    return
                }

                self.usingNodeA = true
                self.secondaryFile = nil
                self.scheduleSegment(on: self.activeNode, file: file, startTime: 0)
                self.activeNode.volume = 0.0
                self.activeNode.play()

                for step in 1...outSteps {
                    try? await Task.sleep(nanoseconds: outStepNs)
                    if Task.isCancelled { return }
                    let t = Float(step) / Float(outSteps)
                    self.activeNode.volume = t * t * (3 - 2 * t)
                }
                if !Task.isCancelled {
                    self.activeNode.volume = 1.0
                }
            }
            return
        }

        try ensureEngineRunning()

        usingNodeA.toggle()
        secondaryFile = activeFile
        activeFile = file
        activeFileURL = url
        activeSampleRate = max(newFormat.sampleRate, 1)
        activeTotalFrames = file.length
        duration = Double(activeTotalFrames) / activeSampleRate

        scheduleSegment(on: incoming, file: file, startTime: 0)
        incoming.volume = 0.0
        incoming.play()
        isPlaying = true

        let steps = max(Int(fadeDuration * 20), 6)
        let stepNs = UInt64((fadeDuration / Double(steps)) * 1_000_000_000)

        crossfadeTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: stepNs)
                if Task.isCancelled { return }
                let t = Float(step) / Float(steps)
                let smooth = t * t * (3 - 2 * t)
                outgoing.volume = 1.0 - smooth
                incoming.volume = smooth
            }
            guard let self = self, !Task.isCancelled else { return }
            outgoing.stop()
            outgoing.volume = 1.0
            incoming.volume = 1.0
            self.secondaryFile = nil
        }
    }

    private func scheduleSegment(on node: AVAudioPlayerNode, file: AVAudioFile, startTime: Double) {
        let startFrame = AVAudioFramePosition(max(0, startTime) * activeSampleRate)
        let clampedStart = min(startFrame, max(activeTotalFrames - 1, 0))
        let remaining = AVAudioFrameCount(max(activeTotalFrames - clampedStart, 0))
        seekFrameOffset = clampedStart

        let token = UUID()
        activeScheduleToken = token

        guard remaining > 0 else {
            Task { @MainActor [weak self] in
                guard let self = self, self.activeScheduleToken == token else { return }
                self.isPlaying = false
                self.onTrackFinished?()
            }
            return
        }

        node.scheduleSegment(
            file,
            startingFrame: clampedStart,
            frameCount: remaining,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                guard self.activeScheduleToken == token, self.activeNode === node else { return }
                self.isPlaying = false
                self.onTrackFinished?()
            }
        }
    }

    func play(fadeDuration: Double = 0.25) {
        guard activeFile != nil else { return }
        ensureEngineGraphConfigured()
        fadeTask?.cancel()
        do {
            try ensureEngineRunning()
        } catch {
            return
        }
        subMixer.outputVolume = 1.0
        if fadeDuration > 0 {
            activeNode.volume = 0.0
            activeNode.play()
            isPlaying = true
            rampVolume(of: activeNode, from: 0.0, to: 1.0, duration: fadeDuration)
        } else {
            activeNode.volume = 1.0
            activeNode.play()
            isPlaying = true
        }
    }

    func pause(fadeDuration: Double = 0.25) {
        crossfadeTask?.cancel()
        fadeTask?.cancel()
        guard isPlaying else { return }
        isPlaying = false

        if fadeDuration > 0 {
            let node = activeNode
            let startVol = node.volume
            let steps = 6
            let stepNs = UInt64((fadeDuration / Double(steps)) * 1_000_000_000)
            fadeTask = Task { @MainActor [weak self] in
                for s in 1...steps {
                    try? await Task.sleep(nanoseconds: stepNs)
                    if Task.isCancelled { return }
                    node.volume = startVol * (1.0 - Float(s) / Float(steps))
                }
                guard let self = self, !self.isPlaying else { return }
                node.pause()
                node.volume = 1.0
            }
        } else {
            activeNode.pause()
        }
    }

    func stop() {
        crossfadeTask?.cancel()
        fadeTask?.cancel()
        activeScheduleToken = UUID()
        stopBothNodes()
        activeFile = nil
        activeFileURL = nil
        secondaryFile = nil
        seekFrameOffset = 0
        duration = 0
        isPlaying = false
        if engine.isRunning {
            engine.pause()
        }
    }

    func setMasterVolume(_ vol: Float) {
        subMixer.outputVolume = min(max(vol, 0), 1)
    }

    func seek(to seconds: Double) {
        guard let file = activeFile else { return }
        let wasPlaying = isPlaying
        let target = max(0, min(seconds, max(duration - 0.05, 0)))

        crossfadeTask?.cancel()
        fadeTask?.cancel()
        activeScheduleToken = UUID()
        activeNode.stop()
        scheduleSegment(on: activeNode, file: file, startTime: target)
        if wasPlaying {
            activeNode.volume = 1.0
            activeNode.play()
            isPlaying = true
        }
    }

    func currentTime() -> Double {
        guard activeFile != nil else { return 0 }
        if let nodeTime = activeNode.lastRenderTime,
           nodeTime.isSampleTimeValid,
           let playerTime = activeNode.playerTime(forNodeTime: nodeTime) {
            let seconds = (Double(seekFrameOffset) + Double(playerTime.sampleTime)) / activeSampleRate
            return max(0, min(seconds, duration))
        }
        return max(0, Double(seekFrameOffset) / activeSampleRate)
    }

    private func stopBothNodes() {
        activeScheduleToken = UUID()
        nodeA.stop()
        nodeB.stop()
        nodeA.volume = 1.0
        nodeB.volume = 1.0
    }

    private func rampVolume(of node: AVAudioPlayerNode, from start: Float, to end: Float, duration: Double) {
        fadeTask?.cancel()
        let steps = max(Int(duration * 24), 4)
        let stepNs = UInt64((duration / Double(steps)) * 1_000_000_000)
        fadeTask = Task { @MainActor in
            for s in 1...steps {
                try? await Task.sleep(nanoseconds: stepNs)
                if Task.isCancelled { return }
                let t = Float(s) / Float(steps)
                node.volume = start + (end - start) * t
            }
            node.volume = end
        }
    }
}
