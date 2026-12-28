import AVFoundation
import LyricsKit

/// Reads a song as one channel of plain numbers for analysis.
enum SongSamples {
    static func mono(_ url: URL, rate: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: out),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32768),
              let output = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: 32768) else { throw CocoaError(.fileReadCorruptFile) }
        converter.downmix = true
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) / file.processingFormat.sampleRate * rate) + 1)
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
            if let data = output.floatChannelData?[0], output.frameLength > 0 { samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(output.frameLength))) }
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
