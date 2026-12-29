import AVFoundation
import MediaToolbox
import os
import LyricsKit

/// Puts the equalizer on the sound of a local video. AVPlayer hands each piece of sound to this tap before it is heard.
final class VideoSound: @unchecked Sendable {
    private struct State { var curve: EqualizerCurve?; var filter: EqualizerFilter? }
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Only the audio thread uses these.
    private var filter: EqualizerFilter?
    private var channels: [UnsafeMutablePointer<Float>] = []

    func set(_ curve: EqualizerCurve?) { state.withLock { $0.curve = curve; $0.filter?.set(curve) } }

    /// Nil when the video has no sound.
    func mix(for asset: AVAsset) async -> AVAudioMix? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        var callbacks = MTAudioProcessingTapCallbacks(version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in Unmanaged<VideoSound>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in Unmanaged<VideoSound>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee) },
            unprepare: { _ in },
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                Unmanaged<VideoSound>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().process(buffers, framesOut.pointee)
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr, let tap else { return nil }
        let input = AVMutableAudioMixInputParameters(track: track)
        input.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [input]
        return mix
    }

    private func prepare(_ format: AudioStreamBasicDescription) {
        // Taps give separate channels of floating point numbers. Anything else is passed through unchanged.
        let plain = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 && format.mBitsPerChannel == 32
        let made = plain ? EqualizerFilter(channels: Int(format.mChannelsPerFrame), rate: format.mSampleRate, curve: state.withLock { $0.curve }) : nil
        channels = []; channels.reserveCapacity(Int(format.mChannelsPerFrame))
        filter = made
        state.withLock { $0.filter = made; made?.set($0.curve) }
    }
    private func process(_ buffers: UnsafeMutablePointer<AudioBufferList>, _ frames: CMItemCount) {
        guard let filter else { return }
        channels.removeAll(keepingCapacity: true)
        for buffer in UnsafeMutableAudioBufferListPointer(buffers) { if let data = buffer.mData { channels.append(data.assumingMemoryBound(to: Float.self)) } }
        filter.process(channels, frames: Int(frames))
    }
}
