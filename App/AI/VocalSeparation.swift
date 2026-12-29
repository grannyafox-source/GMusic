import AVFoundation
import CoreML
import LyricsKit

/// Demucs on the phone. The finished vocals are kept, so a song is only separated once.
actor VocalSeparation {
    static let shared = VocalSeparation()
    enum Problem: LocalizedError {
        case missing, tooLong
        var errorDescription: String? { self == .missing ? "This build of GMusic has no vocal separation model in it." : "Songs over 15 minutes are too long to separate on a phone." }
    }
    private static var model: URL? { Bundle.main.url(forResource: "VocalSplit", withExtension: "mlmodelc") }
    static var isAvailable: Bool { model != nil }
    private let folder: URL = {
        let url = URL.cachesDirectory.appending(path: "Vocals", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// Returns a file with only the voice.
    func vocals(of song: URL, progress: @escaping @Sendable (Double) -> Void) throws -> URL {
        let made = folder.appending(path: song.lastPathComponent + ".m4a")
        if FileManager.default.fileExists(atPath: made.path) { return made }
        guard let model = Self.model else { throw Problem.missing }
        guard let file = try? AVAudioFile(forReading: song), Double(file.length) / file.processingFormat.sampleRate < 900 else { throw Problem.tooLong }
        let sound = try SongSamples.stereo(song, rate: VocalSplitter.rate)
        var voice: StereoSound
        do { voice = try VocalSplitter(compiled: model, units: .cpuAndGPU).vocals(of: sound, progress: progress) }
        catch is CancellationError { throw CancellationError() }
        // The graphics chip can refuse, for example when memory is short. The processor is slower but always works.
        catch { voice = try VocalSplitter(compiled: model, units: .cpuOnly).vocals(of: sound, progress: progress) }
        try SongSamples.write(voice, rate: VocalSplitter.rate, to: made, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVEncoderBitRateKey: 160_000])
        return made
    }
}
