import Foundation
import AVFoundation
import AudioToolbox
import Combine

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
    private let limiter = AVAudioUnitEffect(
        audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
    )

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
    private var saveConfigTask: Task<Void, Never>?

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
        saveConfigTask?.cancel()
        let snapshot = config
        saveConfigTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, self != nil else { return }
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: Self.defaultsKey)
            }
        }
    }

    func flushConfig() {
        saveConfigTask?.cancel()
        saveConfigTask = nil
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
        engine.attach(limiter)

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

        let limiterAU = limiter.audioUnit
        AudioUnitSetParameter(limiterAU, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, -1.0, 0)
        AudioUnitSetParameter(limiterAU, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 1.0, 0)
        AudioUnitSetParameter(limiterAU, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.002, 0)
        AudioUnitSetParameter(limiterAU, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.05, 0)
        AudioUnitSetParameter(limiterAU, kDynamicsProcessorParam_OverallGain, kAudioUnitScope_Global, 0, 0.0, 0)

        let outputSR = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let initialSR = (outputSR.isFinite && outputSR > 0) ? outputSR : 44100
        let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: initialSR, channels: 2)
        engine.connect(nodeA, to: subMixer, format: stereoFormat)
        engine.connect(nodeB, to: subMixer, format: stereoFormat)
        engine.connect(subMixer, to: timePitch, format: nil)
        engine.connect(timePitch, to: eq, format: nil)
        engine.connect(eq, to: reverb, format: nil)
        engine.connect(reverb, to: limiter, format: nil)
        engine.connect(limiter, to: engine.mainMixerNode, format: nil)

        installBeatTapIfNeeded()
        applyEffectsParameters()
    }

    private func installBeatTapIfNeeded() {
        guard !hasBeatTap else { return }
        hasBeatTap = true
        timePitch.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard AudioBeatStore.shouldProcessAudioTap,
                  let channelData = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0 else { return }
            AudioBeatStore.processAudioSamples(
                channelData[0],
                frameCount: frameCount,
                sampleRate: buffer.format.sampleRate
            )
        }
    }

    private func observeConfigurationChanges() {
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self,
                      self.isPlaying,
                      AudioPlayerManager.shared.isPlaying,
                      let url = self.activeFileURL else { return }
                let resumeAt = self.currentTime()
                if self.hasBeatTap {
                    self.timePitch.removeTap(onBus: 0)
                    self.hasBeatTap = false
                }
                self.installBeatTapIfNeeded()
                do {
                    try self.loadAndPlay(url: url, startTime: resumeAt, autoPlay: true)
                } catch {
                    self.isPlaying = false
                }
            }
        }
    }

    func resetAfterMediaServicesReset() {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        fadeTask?.cancel()
        fadeTask = nil
        activeScheduleToken = UUID()
        if hasBeatTap {
            timePitch.removeTap(onBus: 0)
            hasBeatTap = false
        }
        stopBothNodes()
        if isEngineConfigured {
            engine.stop()
            engine.detach(nodeA)
            engine.detach(nodeB)
            engine.detach(subMixer)
            engine.detach(timePitch)
            engine.detach(eq)
            engine.detach(reverb)
            engine.detach(limiter)
            engine.reset()
            isEngineConfigured = false
        }
        activeFile = nil
        activeFileURL = nil
        secondaryFile = nil
        seekFrameOffset = 0
        duration = 0
        isPlaying = false
    }

    private func ensureEngineRunning() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func applyEffectsParameters() {
        let safeRate = config.speedRate.isFinite ? config.speedRate : 1.0
        let safePitch = config.pitchCents.isFinite ? config.pitchCents : 0.0
        let safeReverb = config.reverbMix.isFinite ? config.reverbMix : 0.0
        timePitch.rate = min(max(safeRate, 0.6), 1.5)
        timePitch.pitch = min(max(safePitch, -600), 600)
        reverb.wetDryMix = min(max(safeReverb, 0), 60)

        for (i, gain) in config.bandGains.prefix(8).enumerated() {
            let safeGain = gain.isFinite ? gain : 0.0
            eq.bands[i].gain = min(max(safeGain, -12), 12)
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
        isPlaying = false

        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            isPlaying = false
            throw error
        }
        try loadAndPlay(file: file, url: url, startTime: startTime, autoPlay: autoPlay, fadeInDuration: fadeInDuration)
    }

    func loadAndPlay(file: AVAudioFile, url: URL, startTime: Double = 0, autoPlay: Bool = true, fadeInDuration: Double = 0) throws {
        ensureEngineGraphConfigured()
        crossfadeTask?.cancel()
        fadeTask?.cancel()
        stopBothNodes()
        isPlaying = false

        let sr = file.processingFormat.sampleRate
        activeFile = file
        activeFileURL = url
        activeSampleRate = (sr.isFinite && sr > 0) ? sr : 44100
        activeTotalFrames = file.length
        duration = Double(activeTotalFrames) / activeSampleRate

        if engine.isRunning {
            engine.pause()
        }
        engine.disconnectNodeOutput(nodeA)
        engine.disconnectNodeOutput(nodeB)
        engine.connect(nodeA, to: subMixer, format: file.processingFormat)
        engine.connect(nodeB, to: subMixer, format: file.processingFormat)
        do {
            try ensureEngineRunning()
        } catch {
            isPlaying = false
            throw error
        }

        usingNodeA = true
        let safeStartInput = startTime.isFinite ? startTime : 0
        let safeStart = max(0, min(safeStartInput, max(duration - 0.1, 0)))
        scheduleSegment(on: activeNode, file: file, startTime: safeStart)

        let safeFade = (fadeInDuration.isFinite && fadeInDuration > 0) ? fadeInDuration : 0
        if autoPlay {
            subMixer.outputVolume = 1.0
            activeNode.volume = safeFade > 0 ? 0.0 : 1.0
            activeNode.play()
            isPlaying = true
            if safeFade > 0 {
                rampVolume(of: activeNode, from: 0.0, to: 1.0, duration: safeFade)
            }
        } else {
            isPlaying = false
        }
    }

    func crossfadeTo(url: URL, duration fadeDuration: Double) throws {
        ensureEngineGraphConfigured()
        crossfadeTask?.cancel()
        fadeTask?.cancel()

        let safeFadeDuration = (fadeDuration.isFinite && fadeDuration > 0) ? fadeDuration : 0.3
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
            // Keep activeFile/metadata pointing at the outgoing track until reconfiguration actually occurs.
            let halfDuration = min(max(safeFadeDuration * 0.4, 0.15), 0.6)
            let outSteps = max(Int((halfDuration * 60.0).rounded()), 9)
            let outStepNs = UInt64(max(halfDuration / Double(outSteps), 0.001) * 1_000_000_000)
            let outStartVol = outgoing.volume

            activeScheduleToken = UUID()
            secondaryFile = file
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
                self.activeFile = file
                self.activeFileURL = url
                let sr = newFormat.sampleRate
                self.activeSampleRate = (sr.isFinite && sr > 0) ? sr : 44100
                self.activeTotalFrames = file.length
                self.duration = Double(self.activeTotalFrames) / self.activeSampleRate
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
        let sr = newFormat.sampleRate
        activeSampleRate = (sr.isFinite && sr > 0) ? sr : 44100
        activeTotalFrames = file.length
        duration = Double(activeTotalFrames) / activeSampleRate

        scheduleSegment(on: incoming, file: file, startTime: 0)
        incoming.volume = 0.0
        incoming.play()
        isPlaying = true

        let steps = max(Int((safeFadeDuration * 60.0).rounded()), 12)
        let stepNs = UInt64(max(safeFadeDuration / Double(steps), 0.001) * 1_000_000_000)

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
        let safeStart = startTime.isFinite ? max(0, startTime) : 0
        let safeSR = (activeSampleRate.isFinite && activeSampleRate > 0) ? activeSampleRate : 44100
        let maxStartFrame = max(activeTotalFrames - 1, 0)
        let rawStartFrame = min(safeStart * safeSR, Double(maxStartFrame))
        let clampedStart = AVAudioFramePosition(rawStartFrame)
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
            isPlaying = false
            return
        }
        subMixer.outputVolume = 1.0
        let safeFade = (fadeDuration.isFinite && fadeDuration > 0) ? fadeDuration : 0
        if safeFade > 0 {
            activeNode.volume = 0.0
            activeNode.play()
            isPlaying = true
            rampVolume(of: activeNode, from: 0.0, to: 1.0, duration: safeFade)
        } else {
            activeNode.volume = 1.0
            activeNode.play()
            isPlaying = true
        }
    }

    func pause(fadeDuration: Double = 0.25) {
        crossfadeTask?.cancel()
        fadeTask?.cancel()
        inactiveNode.stop()
        inactiveNode.volume = 1.0
        secondaryFile = nil
        guard isPlaying else { return }
        isPlaying = false

        let safeFade = (fadeDuration.isFinite && fadeDuration > 0) ? fadeDuration : 0
        if safeFade > 0 {
            let node = activeNode
            let startVol = node.volume
            let steps = max(Int((safeFade * 60.0).rounded()), 12)
            let stepNs = UInt64(max(safeFade / Double(steps), 0.001) * 1_000_000_000)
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
            activeNode.volume = 1.0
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
        let safeVol = vol.isFinite ? vol : 1.0
        subMixer.outputVolume = min(max(safeVol, 0), 1)
    }

    func setNormalizationGainDB(_ gainDB: Float) {
        let safeGain = gainDB.isFinite ? gainDB : 0.0
        eq.globalGain = min(max(safeGain, -24.0), 12.0)
    }

    func seek(to seconds: Double) {
        guard let file = activeFile else { return }
        let wasPlaying = isPlaying
        let safeSeconds = seconds.isFinite ? seconds : 0
        let target = max(0, min(safeSeconds, max(duration - 0.05, 0)))

        crossfadeTask?.cancel()
        fadeTask?.cancel()
        activeScheduleToken = UUID()
        inactiveNode.stop()
        inactiveNode.volume = 1.0
        secondaryFile = nil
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
        let safeSR = (activeSampleRate.isFinite && activeSampleRate > 0) ? activeSampleRate : 44100
        if let nodeTime = activeNode.lastRenderTime,
           nodeTime.isSampleTimeValid,
           let playerTime = activeNode.playerTime(forNodeTime: nodeTime) {
            let seconds = (Double(seekFrameOffset) + Double(playerTime.sampleTime)) / safeSR
            guard seconds.isFinite else { return 0 }
            return max(0, min(seconds, duration))
        }
        let fallback = Double(seekFrameOffset) / safeSR
        return fallback.isFinite ? max(0, fallback) : 0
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
        let safeDuration = (duration.isFinite && duration > 0) ? duration : 0.05
        let steps = max(Int((safeDuration * 60.0).rounded()), 12)
        let stepNs = UInt64(max(safeDuration / Double(steps), 0.001) * 1_000_000_000)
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
