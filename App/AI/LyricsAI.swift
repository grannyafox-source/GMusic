import Foundation
import Observation
import UIKit
import WhisperKit
import LyricsKit

/// Listens to a song on the phone and drafts lyrics. The audio never leaves the device; only the
/// speech model is downloaded, once.
@MainActor @Observable
final class LyricsAI {
    enum Job: String, CaseIterable, Identifiable { case write, time, mine; var id: Self { self } }
    /// Progress through a playlist.
    struct Batch { var total: Int; var done = 0; var made = 0; var skipped = 0; var failed: [String] = []; var current = ""; var isFinished = false
        var summary: String { "\(done) of \(total). \(made) made, \(skipped) already had good lyrics" + (failed.isEmpty ? "." : ", \(failed.count) failed: \(failed.prefix(3).joined(separator: ", ")).") }
    }
    enum Phase: Equatable { case idle, separating(Double), downloading(Double), loading, listening(Double), done, failed(String) }
    enum Model: String, CaseIterable, Identifiable {
        case fast = "openai_whisper-base"
        case best = "openai_whisper-large-v3-v20240930_626MB"
        var id: Self { self }
        var label: String { self == .fast ? "Fast, less accurate" : "Best (626 MB)" }
    }

    private(set) var phase = Phase.idle
    private(set) var draft: LyricsDocument?
    private(set) var songID: UUID?
    private(set) var batch: Batch?
    var model: Model = LyricsAI.savedModel() { didSet { UserDefaults.standard.set(model.rawValue, forKey: "ai.model"); if model != oldValue { kit = nil } } }

    /// Takes the instruments away before listening. Slower, and much better on loud or busy songs.
    var separates = UserDefaults.standard.object(forKey: "ai.separate") as? Bool ?? true { didSet { UserDefaults.standard.set(separates, forKey: "ai.separate") } }

    @ObservationIgnored private var kit: WhisperKit?
    @ObservationIgnored private var job: Task<Void, Never>?

    static var canUseBest: Bool { WhisperKit.recommendedModels().supported.contains(Model.best.rawValue) }
    private static func savedModel() -> Model {
        UserDefaults.standard.string(forKey: "ai.model").flatMap(Model.init(rawValue:)) ?? (canUseBest ? .best : .fast)
    }

    var isWorking: Bool {
        switch phase { case .separating, .downloading, .loading, .listening: return true; default: return false }
    }

    func start(_ task: Job, track: Track, words: LyricsDocument?, language: String?) {
        guard !isWorking, let file = MediaFolder.file(track.audioFile) else { return }
        draft = nil
        songID = track.id
        phase = .loading
        job = Task {
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            do {
                draft = try await make(from: file, words: task == .write ? nil : words, language: language)
                phase = .done
            } catch is CancellationError {
                phase = .idle
            } catch {
                phase = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    /// Listens, then either keeps the given words or writes its own, and holds each note for as long as it is sung.
    private func make(from song: URL, words: LyricsDocument?, language: String?) async throws -> LyricsDocument {
        var file = song
        if separates, VocalSeparation.isAvailable {
            phase = .separating(0)
            // Both models at once could be too much for the phone's memory.
            kit = nil
            file = try await VocalSeparation.shared.vocals(of: song) { part in Task { @MainActor [weak self] in if case .separating = self?.phase { self?.phase = .separating(part) } } }
            try Task.checkCancellation()
        }
        let kit = try await prepare()
        try Task.checkCancellation()
        phase = .listening(0)
        let watcher = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                if case .listening = phase { phase = .listening(min(1, kit.progress.fractionCompleted)) }
            }
        }
        defer { watcher.cancel() }
        let options = DecodingOptions(task: .transcribe, language: language, detectLanguage: language == nil, skipSpecialTokens: true, wordTimestamps: true)
        let results = try await kit.transcribe(audioPath: file.path, decodeOptions: options) { _ in Task.isCancelled ? false : nil }
        try Task.checkCancellation()
        let heard = results.flatMap(\.allWords).map { HeardWord($0.word, Double($0.start), Double($0.end)) }
        let made = try words.map { try AIAlignment.align($0, to: heard) } ?? AIAlignment.draft(from: heard, language: results.first?.language)
        let voice = try? await Task.detached { try VoiceEnvelope(samples: SongSamples.mono(file, rate: 16000), sampleRate: 16000) }.value
        return AIAlignment.sustain(made, voice: voice, songLength: voice.map { Double($0.levels.count) / VoiceEnvelope.rate })
    }

    // MARK: Whole playlists

    /// Songs that already have word timing are left alone. Known words are timed; only songs with no lyrics anywhere are written from scratch.
    func startBatch(_ tracks: [Track], lyrics: LyricsController) {
        let songs = tracks.filter { $0.audioFile != nil }
        guard !isWorking, !songs.isEmpty else { return }
        batch = Batch(total: songs.count)
        job = Task {
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false; phase = .idle; batch?.isFinished = true }
            for track in songs {
                guard !Task.isCancelled, let file = MediaFolder.file(track.audioFile) else { break }
                batch?.current = track.title
                var known = LyricsController.saved(for: track.lyricsKey)
                if known == nil { known = await lyrics.lookUp(track).results.first }
                if let known, known.document.level >= .word { batch?.skipped += 1; batch?.done += 1; continue }
                do {
                    let made = try await make(from: file, words: known?.document, language: nil)
                    try lyrics.store(made, name: "AI draft (unverified)", for: track)
                    batch?.made += 1
                } catch is CancellationError { break }
                catch { batch?.failed.append(track.title) }
                batch?.done += 1
            }
        }
    }
    func endBatch() { if batch?.isFinished == false { job?.cancel() }; batch = nil }

    func cancel() { job?.cancel(); phase = .idle }
    func reset() { if !isWorking { phase = .idle; draft = nil } }

    private func prepare() async throws -> WhisperKit {
        if let kit { return kit }
        phase = .downloading(0)
        let folder = try await WhisperKit.download(variant: model.rawValue, downloadBase: Self.modelFolder) { progress in
            let part = progress.fractionCompleted
            Task { @MainActor [weak self] in if case .downloading = self?.phase { self?.phase = .downloading(part) } }
        }
        try Task.checkCancellation()
        phase = .loading
        let new = try await WhisperKit(WhisperKitConfig(model: model.rawValue, downloadBase: Self.modelFolder, modelFolder: folder.path, verbose: false, logLevel: .error, load: true, download: false))
        kit = new
        return new
    }

    // MARK: Stored models

    private static var modelFolder: URL {
        var url = URL.applicationSupportDirectory.appending(path: "SpeechModels", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true // It can be downloaded again.
        try? url.setResourceValues(values)
        return url
    }
    static func storedBytes() -> Int64 {
        let files = FileManager.default.enumerator(at: modelFolder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        return (files?.allObjects as? [URL] ?? []).reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0) }
    }
    func deleteModels() {
        guard !isWorking else { return }
        kit = nil
        try? FileManager.default.removeItem(at: Self.modelFolder)
    }
}
