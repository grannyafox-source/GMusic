import Foundation
import Observation
import UIKit
import WhisperKit
import LyricsKit

/// Listens to a song on the phone and drafts lyrics. The audio never leaves the device; only the
/// speech model is downloaded, once.
@MainActor @Observable
final class LyricsAI {
    enum Job: String, CaseIterable, Identifiable { case write, time; var id: Self { self } }
    enum Phase: Equatable { case idle, downloading(Double), loading, listening(Double), done, failed(String) }
    enum Model: String, CaseIterable, Identifiable {
        case fast = "openai_whisper-base"
        case best = "openai_whisper-large-v3-v20240930_626MB"
        var id: Self { self }
        var label: String { self == .fast ? "Fast, less accurate" : "Best (626 MB)" }
    }

    private(set) var phase = Phase.idle
    private(set) var draft: LyricsDocument?
    private(set) var songID: UUID?
    var model: Model = LyricsAI.savedModel() { didSet { UserDefaults.standard.set(model.rawValue, forKey: "ai.model"); if model != oldValue { kit = nil } } }

    @ObservationIgnored private var kit: WhisperKit?
    @ObservationIgnored private var job: Task<Void, Never>?

    static var canUseBest: Bool { WhisperKit.recommendedModels().supported.contains(Model.best.rawValue) }
    private static func savedModel() -> Model {
        UserDefaults.standard.string(forKey: "ai.model").flatMap(Model.init(rawValue:)) ?? (canUseBest ? .best : .fast)
    }

    var isWorking: Bool {
        switch phase { case .downloading, .loading, .listening: return true; default: return false }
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
                draft = task == .time && words != nil ? try AIAlignment.align(words!, to: heard)
                    : try AIAlignment.draft(from: heard, language: results.first?.language)
                phase = .done
            } catch is CancellationError {
                phase = .idle
            } catch {
                phase = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }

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
