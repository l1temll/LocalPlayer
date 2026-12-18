import Foundation
import AVFoundation
import MediaToolbox

/// Attaches a zero-allocation `MTAudioProcessingTap` to `AVPlayerItem` for real-time FFT visualization
/// even when `AudioEffectsEngine` is bypassed (direct `AVPlayer` mode).
enum AudioTapProcessor {
    private final class TapContext {
        var sampleRate: Double = 44100
        var isFloat: Bool = true
        var isSignedInt16: Bool = false
        var isNonInterleaved: Bool = true
        var channelsPerBuffer: Int = 1
        var scratchBuffer: [Float] = []

        func prepare(maxFrames: Int, asbd: AudioStreamBasicDescription) {
            sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 44100
            let flags = asbd.mFormatFlags
            isFloat = (flags & kAudioFormatFlagIsFloat) != 0
            isSignedInt16 = !isFloat && (flags & kAudioFormatFlagIsSignedInteger) != 0 && asbd.mBitsPerChannel == 16
            isNonInterleaved = (flags & kAudioFormatFlagIsNonInterleaved) != 0
            channelsPerBuffer = isNonInterleaved ? 1 : max(1, Int(asbd.mChannelsPerFrame))

            let capacity = max(maxFrames, 1024)
            if scratchBuffer.count < capacity {
                scratchBuffer = Array(repeating: 0, count: capacity)
            }
        }

        func process(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
            guard frameCount > 0 else { return }
            let abl = UnsafeMutableAudioBufferListPointer(bufferList)
            guard let firstBuf = abl.first, let mData = firstBuf.mData else { return }

            if isFloat {
                let floatPtr = mData.assumingMemoryBound(to: Float.self)
                if channelsPerBuffer == 1 {
                    AudioBeatStore.shared.processAudioThreadSamples(floatPtr, frameCount: frameCount, sampleRate: sampleRate)
                } else {
                    let count = min(frameCount, scratchBuffer.count)
                    guard count > 0 else { return }
                    let stride = channelsPerBuffer
                    scratchBuffer.withUnsafeMutableBufferPointer { dst in
                        guard let dstBase = dst.baseAddress else { return }
                        for i in 0..<count {
                            dstBase[i] = floatPtr[i * stride]
                        }
                        AudioBeatStore.shared.processAudioThreadSamples(dstBase, frameCount: count, sampleRate: sampleRate)
                    }
                }
            } else if isSignedInt16 {
                let intPtr = mData.assumingMemoryBound(to: Int16.self)
                let count = min(frameCount, scratchBuffer.count)
                guard count > 0 else { return }
                let stride = channelsPerBuffer
                let invScale: Float = 1.0 / 32768.0
                scratchBuffer.withUnsafeMutableBufferPointer { dst in
                    guard let dstBase = dst.baseAddress else { return }
                    for i in 0..<count {
                        dstBase[i] = Float(intPtr[i * stride]) * invScale
                    }
                    AudioBeatStore.shared.processAudioThreadSamples(dstBase, frameCount: count, sampleRate: sampleRate)
                }
            }
        }
    }

    static func buildAudioMix(for asset: AVAsset) async -> AVMutableAudioMix? {
        if let urlAsset = asset as? AVURLAsset {
            let ext = urlAsset.url.pathExtension.lowercased()
            let urlStr = urlAsset.url.absoluteString.lowercased()
            // iOS AVFoundation does not deliver PCM frames to MTAudioProcessingTap on remote HLS playlists
            if !urlAsset.url.isFileURL && (ext == "m3u8" || urlStr.contains(".m3u8")) {
                return nil
            }
        }

        let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        guard !Task.isCancelled, let audioTrack = tracks.first else { return nil }

        let context = TapContext()
        let clientInfo = Unmanaged.passRetained(context).toOpaque()

        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: clientInfo,
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let ptr = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<TapContext>.fromOpaque(ptr).release()
            },
            prepare: { tap, maxFrames, processingFormat in
                let ptr = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<TapContext>.fromOpaque(ptr).takeUnretainedValue()
                ctx.prepare(maxFrames: Int(maxFrames), asbd: processingFormat.pointee)
            },
            unprepare: nil,
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                var sourceFlags = MTAudioProcessingTapFlags(0)
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    &sourceFlags,
                    nil,
                    numberFramesOut
                )
                flagsOut.pointee = sourceFlags
                guard status == noErr, AudioBeatStore.shared.shouldProcessAudioTap else { return }

                let ptr = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<TapContext>.fromOpaque(ptr).takeUnretainedValue()
                ctx.process(bufferList: bufferListInOut, frameCount: Int(numberFramesOut.pointee))
            }
        )

        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PreEffects,
            &tap
        )
        guard status == noErr, let createdTap = tap else {
            // Release retained clientInfo if MTAudioProcessingTapCreate failed before init/finalize
            Unmanaged<TapContext>.fromOpaque(clientInfo).release()
            return nil
        }

        let params = AVMutableAudioMixInputParameters(track: audioTrack)
        params.audioTapProcessor = createdTap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }

    static func attachTapIfSupported(to item: AVPlayerItem) {
        guard item.audioMix == nil else { return }
        let asset = item.asset
        if let urlAsset = asset as? AVURLAsset {
            let ext = urlAsset.url.pathExtension.lowercased()
            let urlStr = urlAsset.url.absoluteString.lowercased()
            if !urlAsset.url.isFileURL && (ext == "m3u8" || urlStr.contains(".m3u8")) {
                return
            }
        }

        Task.detached(priority: .utility) { [weak item] in
            guard let mix = await buildAudioMix(for: asset) else { return }
            await MainActor.run { [weak item] in
                guard let item, item.status != .failed, item.audioMix == nil else { return }
                item.audioMix = mix
            }
        }
    }
}
