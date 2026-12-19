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

    private struct BgWorkerState: Sendable {
        var workerID: UUID?
        var task: Task<Void, Never>?
    }

    private let inFlightLock = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    private let bgWorkerLock = OSAllocatedUnfairLock(initialState: BgWorkerState())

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
            let rawPeak = peakLinear ?? 0.98
            let peak = rawPeak.isFinite ? max(rawPeak, 0.001) : 0.98
            let maxSafeLinear = 0.98 / peak
            let desiredLinear = pow(10.0, rawGainDB / 20.0)
            let safeLinear = min(max(min(desiredLinear, maxSafeLinear), 0.05), 2.5)
            let safeGainDB = Float(20.0 * log10(max(safeLinear, 0.0001)))
            return (safeGainDB, Float(safeLinear))
        }

        if isStream {
            return (-3.1, 0.70)
        }
        return (0.0, 1.0)
    }

    func analyzeFile(at url: URL, checkCancellation: Bool = true) -> LoudnessResult? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let file = try? AVAudioFile(forReading: url) else { return nil }

        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard channelCount > 0, format.commonFormat == .pcmFormatFloat32 else { return nil }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.chunkFrameCount) else {
            return nil
        }

        var activeEnergySum: Double = 0
        var activeChunkCount: Int = 0
        var totalEnergySum: Double = 0
        var totalChunkCount: Int = 0
        var overallPeak: Float = 0

        while true {
            if checkCancellation && Task.isCancelled { return nil }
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
            var validChannels = 0
            var chunkPeak: Float = 0
            for ch in 0..<channelCount {
                let ptr = channelData[ch]
                var rms: Float = 0
                var maxMag: Float = 0
                vDSP_rmsqv(ptr, 1, &rms, n)
                vDSP_maxmgv(ptr, 1, &maxMag, n)
                guard rms.isFinite && maxMag.isFinite else { continue }
                chEnergySum += Double(rms) * Double(rms)
                validChannels += 1
                if maxMag > chunkPeak {
                    chunkPeak = maxMag
                }
            }
            guard validChannels > 0 else { continue }

            if chunkPeak > overallPeak {
                overallPeak = chunkPeak
            }

            let chunkMeanSquare = chEnergySum / Double(validChannels)
            guard chunkMeanSquare.isFinite else { continue }
            let chunkRMS = Float(sqrt(max(chunkMeanSquare, 0)))
            guard chunkRMS.isFinite else { continue }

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

        guard finalMeanSquare.isFinite else { return nil }
        let finalRMS = max(sqrt(max(finalMeanSquare, 0)), 1e-6)
        let loudnessDB = 20.0 * log10(finalRMS)
        let peak = min(max(Double(overallPeak), 0.0001), 1.5)
        guard loudnessDB.isFinite && peak.isFinite else { return nil }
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
            guard let result = self.analyzeFile(at: url, checkCancellation: true) else { return }

            DatabaseManager.shared.updateTrackLoudness(
                trackID: trackID,
                loudnessDB: result.loudnessDB,
                peakLinear: result.peakLinear
            )
            onCompleted?(trackID, result.loudnessDB, result.peakLinear)
        }
    }

    func cancelBackgroundQueueAnalysis() {
        let taskToCancel = bgWorkerLock.withLock { state -> Task<Void, Never>? in
            let task = state.task
            state.task = nil
            state.workerID = nil
            return task
        }
        taskToCancel?.cancel()
    }

    func startBackgroundQueueAnalysisIfNeeded(onTrackAnalyzed: (@Sendable (String, Double, Double) -> Void)? = nil) {
        let newWorkerID = UUID()
        let acquired = bgWorkerLock.withLock { state -> Bool in
            if state.workerID != nil { return false }
            state.workerID = newWorkerID
            return true
        }
        guard acquired else { return }

        let workerTask = Task.detached(priority: .utility) { [self] in
            defer {
                self.bgWorkerLock.withLock { state in
                    if state.workerID == newWorkerID {
                        state.workerID = nil
                        state.task = nil
                    }
                }
            }

            var failedIDs = Set<String>()
            while !Task.isCancelled {
                guard let track = DatabaseManager.shared.fetchNextTrackNeedingLoudnessAnalysis(excludingIDs: failedIDs) else {
                    break
                }
                let inserted = self.inFlightLock.withLock { $0.insert(track.id).inserted }
                guard inserted else {
                    failedIDs.insert(track.id)
                    continue
                }
                defer {
                    _ = self.inFlightLock.withLock { $0.remove(track.id) }
                }
                guard let rel = track.relativeAudioPath else {
                    failedIDs.insert(track.id)
                    continue
                }
                let url = StorageManager.shared.resolveAudioURL(relativePath: rel)
                if let result = self.analyzeFile(at: url, checkCancellation: true) {
                    if Task.isCancelled { break }
                    DatabaseManager.shared.updateTrackLoudness(
                        trackID: track.id,
                        loudnessDB: result.loudnessDB,
                        peakLinear: result.peakLinear
                    )
                    onTrackAnalyzed?(track.id, result.loudnessDB, result.peakLinear)
                } else if Task.isCancelled {
                    break
                } else {
                    failedIDs.insert(track.id)
                }
                try? await Task.sleep(nanoseconds: 450_000_000)
            }
        }

        let cancelledEarly = bgWorkerLock.withLock { state -> Bool in
            guard state.workerID == newWorkerID else { return true }
            state.task = workerTask
            return false
        }
        if cancelledEarly {
            workerTask.cancel()
        }
    }
}
