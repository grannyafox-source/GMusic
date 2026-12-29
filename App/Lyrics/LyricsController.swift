import Foundation
import Observation
import LyricsKit

/// Finds, stores and switches lyrics for the current song. Imported files always win.
@MainActor @Observable
final class LyricsController {
    enum Phase: Equatable { case idle, searching, ready, missing }
    private(set) var phase = Phase.idle
    private(set) var results: [LyricsResult] = []
    private(set) var failures: [String: String] = [:]
    private(set) var current: LyricsResult? { didSet { placeNotes() } }
    /// From Genius, when the user has added a key.
    private(set) var meaning: SongMeaning? { didSet { placeNotes() } }
    private(set) var notes: [Int: [SongMeaning.Note]] = [:]
    var errorMessage: String?
    var offset = 0.0 { didSet { if let trackKey { UserDefaults.standard.set(offset, forKey: "offset." + trackKey) } } }

    /// Built-in sources in the user's order.
    var order: [String] = LyricsController.savedOrder() {
        didSet { UserDefaults.standard.set(order, forKey: "sources.order") }
    }
    var disabled: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "sources.disabled") ?? ["netease"]) {
        didSet { UserDefaults.standard.set(Array(disabled), forKey: "sources.disabled") }
    }
    var strictOrder = UserDefaults.standard.bool(forKey: "sources.strict") {
        didSet { UserDefaults.standard.set(strictOrder, forKey: "sources.strict") }
    }
    /// Built when needed, so a key added in Settings is used straight away.
    static var available: [any LyricsProvider] {
        [UnisonProvider(), LRCRedProvider(), BetterLyricsProvider(key: Secrets.betterLyrics.value), PaxsenixProvider(key: Secrets.paxsenix.value), LRCLIBProvider(),
         LrcmuxProvider.best, LrcmuxProvider.genius, LyricaProvider(address: UserDefaults.standard.string(forKey: "lyrica.address")), MusixmatchProvider(key: Secrets.musixmatch.value), NetEaseProvider()]
    }
    /// The saved order, with sources added by an update placed at the end.
    private static func savedOrder() -> [String] {
        let saved = UserDefaults.standard.stringArray(forKey: "sources.order") ?? []
        return saved + available.map(\.id).filter { !saved.contains($0) }
    }

    @ObservationIgnored private var trackKey: String?
    private nonisolated static let folder: URL = {
        let url = URL.documentsDirectory.appending(path: "Lyrics", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func load(for track: Track) async {
        let key = track.lyricsKey
        trackKey = key
        offset = UserDefaults.standard.double(forKey: "offset." + key)
        results = []; failures = [:]; current = nil; meaning = nil; phase = .searching

        if let saved = Self.saved(for: key) {
            results = [saved]; current = saved; phase = .ready
        }
        userChose = false
        async let story = MeaningStore.shared.meaning(for: track)
        if let kept = Self.found(for: key) { show(kept.lookup.results) }
        let found = await lookUp(track) { [weak self] partial in await self?.arrived(partial, for: key) }
        guard trackKey == key else { return } // The song changed while we were waiting.
        failures = found.failures
        show(found.results)
        phase = current == nil ? .missing : .ready
        let about = await story
        if trackKey == key { meaning = about }
    }

    @ObservationIgnored private var userChose = false
    private func arrived(_ partial: [LyricsResult], for key: String) { if trackKey == key, !partial.isEmpty { show(partial) } }
    /// Better timing replaces what is on screen, unless the listener picked a version or it is their own file.
    private func show(_ found: [LyricsResult]) {
        results = results.filter { $0.providerID == "imported" } + found
        guard let best = found.first else { return }
        guard let now = current else { current = best; phase = .ready; return }
        if !userChose, now.providerID != "imported", now.id != best.id, best.document.level > now.document.level { current = best }
    }

    // MARK: Kept lyrics

    /// Everything the sources answered is kept on the phone, so lyrics work offline and the free servers are asked less.
    private struct Kept: Codable { var date: Date; var lookup: LyricsLookup }
    private nonisolated static let keptFolder: URL = {
        let url = URL.applicationSupportDirectory.appending(path: "FoundLyrics", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private nonisolated static func keptFile(_ key: String) -> URL { keptFolder.appending(path: key + ".json") }
    private static func found(for key: String) -> Kept? { (try? Data(contentsOf: keptFile(key))).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }
    static func hasLyrics(_ track: Track) -> Bool { FileManager.default.fileExists(atPath: file(track.lyricsKey).path) || found(for: track.lyricsKey)?.lookup.results.isEmpty == false }
    static func forget(_ key: String) { try? FileManager.default.removeItem(at: file(key)); try? FileManager.default.removeItem(at: keptFile(key)) }

    struct Download { var total: Int; var done = 0; var missing = 0; var isFinished = false }
    private(set) var download: Download?
    @ObservationIgnored private var downloading: Task<Void, Never>?
    /// Fetches and keeps lyrics for songs that have none on the phone yet.
    func downloadAll(_ tracks: [Track]) {
        guard download == nil || download?.isFinished == true else { return }
        let wanted = tracks.filter { !Self.hasLyrics($0) }
        download = Download(total: wanted.count, isFinished: wanted.isEmpty)
        downloading = Task {
            for track in wanted {
                guard !Task.isCancelled else { break }
                if await lookUp(track).results.isEmpty { download?.missing += 1 }
                download?.done += 1
                // Spaced out, because the servers are free and run by volunteers.
                try? await Task.sleep(for: .seconds(2))
            }
            download?.isFinished = true
        }
    }
    func stopDownload() { downloading?.cancel(); download = nil }

    func searchAgain(_ track: Track) async {
        try? FileManager.default.removeItem(at: Self.keptFile(track.lyricsKey))
        await load(for: track)
    }

    /// Kept lyrics with word timing are used as they are. Others are looked up again after three days.
    func lookUp(_ track: Track, found: (@Sendable ([LyricsResult]) async -> Void)? = nil) async -> LyricsLookup {
        let key = track.lyricsKey, kept = Self.found(for: key)
        if let kept, kept.lookup.results.first?.document.level ?? .unsynced >= .word || Date.now.timeIntervalSince(kept.date) < 3 * 86400 { return kept.lookup }
        var fresh = await askSources(track, found: found)
        // A source that failed this time keeps its earlier answer.
        if let kept {
            let old = kept.lookup.results.filter { fresh.failures[$0.providerID] != nil }
            if !old.isEmpty { fresh.results = ProviderManager.rank(fresh.results + old, order: order, strictOrder: strictOrder) }
        }
        if !fresh.results.isEmpty { try? JSONEncoder().encode(Kept(date: .now, lookup: LyricsLookup(results: fresh.results, failures: [:]))).write(to: Self.keptFile(key), options: .atomic) }
        return fresh
    }

    /// Asks the sources that are switched on.
    private func askSources(_ track: Track, found: (@Sendable ([LyricsResult]) async -> Void)?) async -> LyricsLookup {
        let available = Self.available
        let providers = order.compactMap { id in available.first { $0.id == id } }.filter { !disabled.contains($0.id) }
        return await ProviderManager(providers: providers, strictOrder: strictOrder).lookUp(track.identity, found: found)
    }

    private func placeNotes() { notes = meaning.flatMap { story in current.map { NoteMatcher.place(story.notes, on: $0.document) } } ?? [:] }

    /// Everyone to thank for the lyrics on screen.
    var credits: [CreditRow] {
        guard let current else { return [] }
        var rows: [CreditRow] = []
        let writers = meaning?.writers.isEmpty == false ? meaning!.writers : current.document.songwriters ?? []
        if !writers.isEmpty { rows.append(CreditRow(label: "Written by", text: writers.joined(separator: ", "))) }
        if let producers = meaning?.producers, !producers.isEmpty { rows.append(CreditRow(label: "Produced by", text: producers.joined(separator: ", "))) }
        rows.append(CreditRow(label: "", text: current.attribution ?? "Lyrics from \(current.providerName)", url: current.page))
        if let person = current.submitter { rows.append(CreditRow(label: "Synced by", text: person.name, url: person.url)) }
        else if let maker = current.document.maker { rows.append(CreditRow(label: "Synced by", text: maker)) }
        if let page = meaning?.page { rows.append(CreditRow(label: "Meanings from", text: "Genius", url: page)) }
        rows.append(CreditRow(label: "", text: current.document.level.label))
        return rows
    }
    /// Names the person who made an imported file.
    func setMaker(_ name: String) {
        guard var result = current, result.providerID == "imported", let trackKey else { return }
        result.document.maker = name.isEmpty ? nil : name
        do { try Self.save(result, for: trackKey) } catch { errorMessage = error.localizedDescription }
        if let i = results.firstIndex(where: { $0.id == result.id }) { results[i] = result }
        current = result
    }

    func choose(_ result: LyricsResult) { userChose = true; current = result; phase = .ready }

    /// TTML, LRC, enhanced LRC, SRT, VTT or plain text.
    func importFile(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            use(try LyricsImporter.parse(text), name: url.lastPathComponent)
        } catch { errorMessage = error.localizedDescription }
    }

    /// Attaches a document (imported or made in the Studio) to the current song and remembers it.
    func use(_ document: LyricsDocument, name: String) {
        guard let trackKey else { errorMessage = "Play a song first, then add its lyrics."; return }
        let result = LyricsResult(id: "imported", providerID: "imported", providerName: name, document: document, match: 1)
        do { try Self.save(result, for: trackKey) }
        catch { errorMessage = "The lyrics are showing but could not be saved. \(error.localizedDescription)" }
        results.removeAll { $0.providerID == "imported" }
        results.insert(result, at: 0)
        choose(result)
    }

    var hasImported: Bool { results.contains { $0.providerID == "imported" } }

    func removeImported() {
        guard let trackKey else { return }
        try? FileManager.default.removeItem(at: Self.file(trackKey))
        results.removeAll { $0.providerID == "imported" }
        if current?.providerID == "imported" { current = results.first; phase = current == nil ? .missing : .ready }
    }
    nonisolated static func file(_ key: String) -> URL { folder.appending(path: key + ".json") }
    static func saved(for key: String) -> LyricsResult? { (try? Data(contentsOf: file(key))).flatMap { try? JSONDecoder().decode(LyricsResult.self, from: $0) } }
    static func save(_ result: LyricsResult, for key: String) throws { try JSONEncoder().encode(result).write(to: file(key), options: .atomic) }
    /// Saves lyrics for a song that may not be playing, and shows them if it is.
    func store(_ document: LyricsDocument, name: String, for track: Track) throws {
        let result = LyricsResult(id: "imported", providerID: "imported", providerName: name, document: document, match: 1)
        try Self.save(result, for: track.lyricsKey)
        if trackKey == track.lyricsKey { results.removeAll { $0.providerID == "imported" }; results.insert(result, at: 0); choose(result) }
    }
}
