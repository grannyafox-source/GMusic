import AVFoundation
import LyricsKit

/// Reads a song as one channel of plain numbers for analysis.
enum SongSamples {
    static func mono(_ url: URL, rate: Double) throws -> [Float] { try read(url, rate: rate, channels: 1)[0] }
    static func stereo(_ url: URL, rate: Double) throws -> StereoSound { let both = try read(url, rate: rate, channels: 2); return StereoSound(left: both[0], right: both[1]) }

    static func write(_ sound: StereoSound, rate: Double, to url: URL, settings: [String: Any]) throws {
        let part = url.deletingLastPathComponent().appending(path: UUID().uuidString + "." + url.pathExtension)
        defer { try? FileManager.default.removeItem(at: part) }
        try {
            let file = try AVAudioFile(forWriting: part, settings: settings.merging([AVSampleRateKey: rate, AVNumberOfChannelsKey: 2]) { a, _ in a }, commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65536), let data = buffer.floatChannelData else { throw CocoaError(.fileWriteUnknown) }
            var at = 0
            while at < sound.count {
                let n = min(65536, sound.count - at)
                for (c, x) in [sound.left, sound.right].enumerated() { x.withUnsafeBufferPointer { data[c].update(from: $0.baseAddress! + at, count: n) } }
                buffer.frameLength = AVAudioFrameCount(n)
                try file.write(from: buffer); at += n
            }
        }()
        // The file only gets its real name once it is whole.
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
    }

    private static func read(_ url: URL, rate: Double, channels: Int) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        guard let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: out),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32768),
              let output = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: 32768) else { throw CocoaError(.fileReadCorruptFile) }
        converter.downmix = file.processingFormat.channelCount > AVAudioChannelCount(channels)
        var samples = [[Float]](repeating: [], count: channels)
        for c in 0..<channels { samples[c].reserveCapacity(Int(Double(file.length) / file.processingFormat.sampleRate * rate) + 1) }
        while true {
            try Task.checkCancellation()
            var problem: NSError?
            let status = converter.convert(to: output, error: &problem) { _, state in
                input.frameLength = 0
                try? file.read(into: input)
                state.pointee = input.frameLength == 0 ? .endOfStream : .haveData
                return input.frameLength == 0 ? nil : input
            }
            if let problem { throw problem }
            if let data = output.floatChannelData, output.frameLength > 0 { for c in 0..<channels { samples[c].append(contentsOf: UnsafeBufferPointer(start: data[c], count: Int(output.frameLength))) } }
            if status == .endOfStream || output.frameLength == 0 { return samples }
        }
    }
}

/// Beat maps are worked out once per song and kept.
actor BeatLibrary {
    static let shared = BeatLibrary()
    private let folder: URL = {
        let url = URL.cachesDirectory.appending(path: "Beats", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    func map(for track: Track) -> BeatMap? {
        guard let name = track.audioFile, let song = MediaFolder.file(name) else { return nil }
        let saved = folder.appending(path: name + ".json")
        if let data = try? Data(contentsOf: saved), let map = try? JSONDecoder().decode(BeatMap.self, from: data) { return map }
        guard let samples = try? SongSamples.mono(song, rate: 11025), let map = BeatMap.analyze(samples, sampleRate: 11025) else { return nil }
        try? JSONEncoder().encode(map).write(to: saved)
        return map
    }
}
