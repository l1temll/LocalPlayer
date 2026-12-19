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
        var isSignedInt32: Bool = false
        var isNonInterleaved: Bool = true
        var channelsPerBuffer: Int = 1
        var scratchBuffer: [Float] = []

        func prepare(maxFrames: Int, asbd: AudioStreamBasicDescription) {
            sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 44100
            let flags = asbd.mFormatFlags
            isFloat = (flags & kAudioFormatFlagIsFloat) != 0
            let isSignedInt = !isFloat && (flags & kAudioFormatFlagIsSignedInteger) != 0
            isSignedInt16 = isSignedInt && asbd.mBitsPerChannel == 16
            isSignedInt32 = isSignedInt && asbd.mBitsPerChannel == 32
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
            let byteSize = Int(firstBuf.mDataByteSize)
            guard byteSize > 0 else { return }
            let stride = max(channelsPerBuffer, 1)

            if isFloat {
                let availableFrames = byteSize / (stride * MemoryLayout<Float>.size)
                let safeFrames = min(frameCount, availableFrames)
                guard safeFrames > 0 else { return }

                let floatPtr = mData.assumingMemoryBound(to: Float.self)
                if stride == 1 {
                    AudioBeatStore.processAudioSamples(floatPtr, frameCount: safeFrames, sampleRate: sampleRate)
                } else {
                    let count = min(safeFrames, scratchBuffer.count)
                    guard count > 0 else { return }
                    scratchBuffer.withUnsafeMutableBufferPointer { dst in
                        guard let dstBase = dst.baseAddress else { return }
                        for i in 0..<count {
                            dstBase[i] = floatPtr[i * stride]
                        }
                        AudioBeatStore.processAudioSamples(dstBase, frameCount: count, sampleRate: sampleRate)
                    }
                }
            } else if isSignedInt16 {
                let availableFrames = byteSize / (stride * MemoryLayout<Int16>.size)
                let count = min(min(frameCount, availableFrames), scratchBuffer.count)
                guard count > 0 else { return }

                let intPtr = mData.assumingMemoryBound(to: Int16.self)
                let invScale: Float = 1.0 / 32768.0
                scratchBuffer.withUnsafeMutableBufferPointer { dst in
                    guard let dstBase = dst.baseAddress else { return }
                    for i in 0..<count {
                        dstBase[i] = Float(intPtr[i * stride]) * invScale
                    }
                    AudioBeatStore.processAudioSamples(dstBase, frameCount: count, sampleRate: sampleRate)
                }
            } else if isSignedInt32 {
                let availableFrames = byteSize / (stride * MemoryLayout<Int32>.size)
                let count = min(min(frameCount, availableFrames), scratchBuffer.count)
                guard count > 0 else { return }

                let intPtr = mData.assumingMemoryBound(to: Int32.self)
                let invScale: Float = 1.0 / 2147483648.0
                scratchBuffer.withUnsafeMutableBufferPointer { dst in
                    guard let dstBase = dst.baseAddress else { return }
                    for i in 0..<count {
                        dstBase[i] = Float(intPtr[i * stride]) * invScale
                    }
                    AudioBeatStore.processAudioSamples(dstBase, frameCount: count, sampleRate: sampleRate)
                }
            }
        }
    }

    private static func isRemoteHLS(_ asset: AVAsset) -> Bool {
        guard let urlAsset = asset as? AVURLAsset else { return false }
        let ext = urlAsset.url.pathExtension.lowercased()
        let urlStr = urlAsset.url.absoluteString.lowercased()
        return !urlAsset.url.isFileURL && (ext == "m3u8" || urlStr.contains(".m3u8"))
    }

    static func buildAudioMix(for asset: AVAsset) async -> AVMutableAudioMix? {
        // iOS AVFoundation does not deliver PCM frames to MTAudioProcessingTap on remote HLS playlists
        if isRemoteHLS(asset) {
            return nil
        }

        let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        guard !Task.isCancelled, let audioTrack = tracks.first else { return nil }

        let context = TapContext()
        let clientInfo = Unmanaged.passUnretained(context).toOpaque()

        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: clientInfo,
            init: { _, clientInfo, tapStorageOut in
                guard let clientInfo else {
                    tapStorageOut.pointee = nil
                    return
                }
                tapStorageOut.pointee = Unmanaged<TapContext>.fromOpaque(clientInfo).retain().toOpaque()
            },
            finalize: { tap in
                let rawStorage: UnsafeMutableRawPointer? = MTAudioProcessingTapGetStorage(tap)
                guard let ptr = rawStorage, Int(bitPattern: ptr) != 0 else { return }
                Unmanaged<TapContext>.fromOpaque(ptr).release()
            },
            prepare: { tap, maxFrames, processingFormat in
                let rawStorage: UnsafeMutableRawPointer? = MTAudioProcessingTapGetStorage(tap)
                guard let ptr = rawStorage, Int(bitPattern: ptr) != 0 else { return }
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
                guard status == noErr else { return }
                flagsOut.pointee = sourceFlags
                guard AudioBeatStore.shouldProcessAudioTap else { return }

                let rawStorage: UnsafeMutableRawPointer? = MTAudioProcessingTapGetStorage(tap)
                guard let ptr = rawStorage, Int(bitPattern: ptr) != 0 else { return }
                let ctx = Unmanaged<TapContext>.fromOpaque(ptr).takeUnretainedValue()
                ctx.process(bufferList: bufferListInOut, frameCount: Int(numberFramesOut.pointee))
            }
        )

        var tap: MTAudioProcessingTap?
        let status = withExtendedLifetime(context) {
            MTAudioProcessingTapCreate(
                kCFAllocatorDefault,
                &callbacks,
                kMTAudioProcessingTapCreationFlag_PreEffects,
                &tap
            )
        }
        guard status == noErr, let createdTap = tap else {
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
        if isRemoteHLS(asset) {
            return
        }

        Task.detached(priority: .utility) { [weak item] in
            guard let mix = await buildAudioMix(for: asset) else { return }
            await MainActor.run { [weak item] in
                guard let item,
                      item.status != .failed,
                      item.audioMix == nil,
                      (item.status == .unknown || item.currentTime() == .zero) else { return }
                item.audioMix = mix
            }
        }
    }
}
