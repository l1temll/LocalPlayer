import Foundation
import AVFoundation
import Accelerate
import os

struct LoudnessResult: Sendable {
    let loudnessDB: Double
    let peakLinear: Double
}

final class LoudnessAnalyzer: Sendable {
    static let shared = LoudnessAnalyzer()

    static let targetDB: Double = -15.0
    private static let gateThresholdLinear: Float = 0.00316227766 // -50 dBFS
    private static let chunkFrameCount: AVAudioFrameCount = 65536

    private let inFlightLock = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    private let bgWorkerRunningLock = OSAllocatedUnfairLock<Bool>(initialState: false)

    private init() {}

    static func normalizationGain(
        loudnessDB: Double?,
        peakLinear: Double?,
        enabled: Bool,
        isStream: Bool
    ) -> (gainDB: Float, linear: Float) {
        guard enabled else { return (0.0, 1.0) }

        if let ldb = loudnessDB, ldb.isFinite {
            let rawGainDB = min(max(targetDB - ldb, -12.0), 9.0)
            let peak = max(peakLinear ?? 0.98, 0.001)
            let maxSafeLinear = 0.98 / peak
            let desiredLinear = pow(10.0, rawGainDB / 20.0)
            let safeLinear = min(desiredLinear, maxSafeLinear)
            let safeGainDB = Float(20.0 * log10(max(safeLinear, 0.0001)))
            return (safeGainDB, Float(min(max(safeLinear, 0.05), 2.5)))
        }

        if isStream {
            return (-3.1, 0.70)
        }
        return (0.0, 1.0)
    }

    func analyzeFile(at url: URL) -> LoudnessResult? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let file = try? AVAudioFile(forReading: url) else { return nil }

        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard channelCount > 0 else { return nil }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.chunkFrameCount) else {
            return nil
        }

        var activeEnergySum: Double = 0
        var activeChunkCount: Int = 0
        var totalEnergySum: Double = 0
        var totalChunkCount: Int = 0
        var overallPeak: Float = 0

        while true {
            buffer.frameLength = 0
            do {
                try file.read(into: buffer, frameCount: Self.chunkFrameCount)
            } catch {
                break
            }
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }

            guard let channelData = buffer.floatChannelData else { break }
            let n = vDSP_Length(frames)

            var chEnergySum: Double = 0
            var chunkPeak: Float = 0
            for ch in 0..<channelCount {
                let ptr = channelData[ch]
                var rms: Float = 0
                var maxMag: Float = 0
                vDSP_rmsqv(ptr, 1, &rms, n)
                vDSP_maxmgv(ptr, 1, &maxMag, n)
                chEnergySum += Double(rms) * Double(rms)
                if maxMag > chunkPeak {
                    chunkPeak = maxMag
                }
            }

            if chunkPeak > overallPeak {
                overallPeak = chunkPeak
            }

            let chunkMeanSquare = chEnergySum / Double(channelCount)
            let chunkRMS = Float(sqrt(max(chunkMeanSquare, 0)))

            totalEnergySum += chunkMeanSquare
            totalChunkCount += 1

            if chunkRMS >= Self.gateThresholdLinear {
                activeEnergySum += chunkMeanSquare
                activeChunkCount += 1
            }
        }

        let finalMeanSquare: Double
        if activeChunkCount > 0 {
            finalMeanSquare = activeEnergySum / Double(activeChunkCount)
        } else if totalChunkCount > 0 {
            finalMeanSquare = totalEnergySum / Double(totalChunkCount)
        } else {
            return nil
        }

        let finalRMS = max(sqrt(finalMeanSquare), 1e-6)
        let loudnessDB = 20.0 * log10(finalRMS)
        let peak = min(max(Double(overallPeak), 0.0001), 1.5)
        return LoudnessResult(loudnessDB: loudnessDB, peakLinear: peak)
    }

    func analyzeTrackIfNeeded(
        trackID: String,
        relativeAudioPath: String? = nil,
        onCompleted: (@Sendable (String, Double, Double) -> Void)? = nil
    ) {
        let inserted = inFlightLock.withLock { $0.insert(trackID).inserted }
        guard inserted else { return }

        Task.detached(priority: .utility) { [self] in
            defer {
                _ = self.inFlightLock.withLock { $0.remove(trackID) }
            }

            let resolvedRel: String?
            if let rel = relativeAudioPath {
                resolvedRel = rel
            } else {
                let dbTrack = DatabaseManager.shared.fetchTrack(id: trackID)
                if dbTrack?.loudnessDB != nil { return }
                resolvedRel = dbTrack?.relativeAudioPath
            }

            guard let rel = resolvedRel else { return }
            let url = StorageManager.shared.resolveAudioURL(relativePath: rel)
            guard let result = self.analyzeFile(at: url) else { return }

            DatabaseManager.shared.updateTrackLoudness(
                trackID: trackID,
                loudnessDB: result.loudnessDB,
                peakLinear: result.peakLinear
            )
            onCompleted?(trackID, result.loudnessDB, result.peakLinear)
        }
    }

    func startBackgroundQueueAnalysisIfNeeded(onTrackAnalyzed: (@Sendable (String, Double, Double) -> Void)? = nil) {
        let alreadyRunning = bgWorkerRunningLock.withLock { running -> Bool in
            if running { return true }
            running = true
            return false
        }
        guard !alreadyRunning else { return }

        Task.detached(priority: .utility) { [self] in
            defer {
                self.bgWorkerRunningLock.withLock { $0 = false }
            }

            var failedIDs = Set<String>()
            while !Task.isCancelled {
                guard let track = DatabaseManager.shared.fetchNextTrackNeedingLoudnessAnalysis(excludingIDs: failedIDs) else {
                    break
                }
                guard let rel = track.relativeAudioPath else {
                    failedIDs.insert(track.id)
                    continue
                }
                let url = StorageManager.shared.resolveAudioURL(relativePath: rel)
                if let result = self.analyzeFile(at: url) {
                    DatabaseManager.shared.updateTrackLoudness(
                        trackID: track.id,
                        loudnessDB: result.loudnessDB,
                        peakLinear: result.peakLinear
                    )
                    onTrackAnalyzed?(track.id, result.loudnessDB, result.peakLinear)
                } else {
                    failedIDs.insert(track.id)
                }
                try? await Task.sleep(nanoseconds: 450_000_000)
            }
        }
    }
}
