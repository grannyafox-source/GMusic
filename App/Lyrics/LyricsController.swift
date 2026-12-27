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
    private(set) var current: LyricsResult?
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
        [UnisonProvider(), LRCRedProvider(), BetterLyricsProvider(key: Secrets.betterLyrics.value), LRCLIBProvider(),
         MusixmatchProvider(key: Secrets.musixmatch.value), NetEaseProvider()]
    }
    /// The saved order, with sources added by an update placed at the end.
    private static func savedOrder() -> [String] {
        let saved = UserDefaults.standard.stringArray(forKey: "sources.order") ?? []
        return saved + available.map(\.id).filter { !saved.contains($0) }
    }

    @ObservationIgnored private var trackKey: String?
    private static let folder: URL = {
        let url = URL.documentsDirectory.appending(path: "Lyrics", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func load(for track: Track) async {
        let key = track.catalogID ?? track.youtubeID ?? track.id.uuidString
        trackKey = key
        offset = UserDefaults.standard.double(forKey: "offset." + key)
        results = []; failures = [:]; current = nil; phase = .searching

        if let data = try? Data(contentsOf: file(key)), let saved = try? JSONDecoder().decode(LyricsResult.self, from: data) {
            results = [saved]; current = saved; phase = .ready
        }
        let available = Self.available
        let providers = order.compactMap { id in available.first { $0.id == id } }.filter { !disabled.contains($0.id) }
        let found = await ProviderManager(providers: providers, strictOrder: strictOrder).lookUp(track.identity)
        guard trackKey == key else { return } // The song changed while we were waiting.
        failures = found.failures
        results += found.results
        if current == nil { current = found.results.first }
        phase = current == nil ? .missing : .ready
    }

    func choose(_ result: LyricsResult) { current = result; phase = .ready }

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
        do { try JSONEncoder().encode(result).write(to: file(trackKey), options: .atomic) }
        catch { errorMessage = "The lyrics are showing but could not be saved. \(error.localizedDescription)" }
        results.removeAll { $0.providerID == "imported" }
        results.insert(result, at: 0)
        choose(result)
    }

    var hasImported: Bool { results.contains { $0.providerID == "imported" } }

    func removeImported() {
        guard let trackKey else { return }
        try? FileManager.default.removeItem(at: file(trackKey))
        results.removeAll { $0.providerID == "imported" }
        if current?.providerID == "imported" { current = results.first; phase = current == nil ? .missing : .ready }
    }
    private func file(_ key: String) -> URL { Self.folder.appending(path: key + ".json") }
}
