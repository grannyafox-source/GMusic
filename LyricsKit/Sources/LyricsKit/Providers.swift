import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct LyricsResult: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var providerID: String
    public var providerName: String
    public var document: LyricsDocument
    /// How sure the matcher is that this is the right recording, 0 to 1.
    public var match: Double
    public var attribution: String?
    public var isVerified: Bool
    /// The person who timed or submitted these lyrics.
    public var submitter: Credit?
    /// The lyrics' own page at the source.
    public var page: URL?
    public init(id: String, providerID: String, providerName: String, document: LyricsDocument, match: Double, attribution: String? = nil, isVerified: Bool = false, submitter: Credit? = nil, page: URL? = nil) {
        self.id = id; self.providerID = providerID; self.providerName = providerName; self.document = document
        self.match = match; self.attribution = attribution; self.isVerified = isVerified
        self.submitter = submitter; self.page = page
    }
}

public struct Credit: Codable, Hashable, Sendable {
    public var name: String
    public var url: URL?
    public init(name: String, url: URL? = nil) { self.name = name; self.url = url }
}

/// Every lyric source is one type that conforms to this.
public protocol LyricsProvider: Sendable {
    var id: String { get }
    var name: String { get }
    func lyrics(for track: TrackIdentity) async throws -> [LyricsResult]
}

public enum ProviderError: LocalizedError {
    case http(Int)
    public var errorDescription: String? { if case .http(let code) = self { return code == 429 ? "Too many requests for now. Try again in an hour." : "The server answered with error \(code)." } else { return nil } }
}

struct HTTP: Sendable {
    static let userAgent = "GMusic/0.1 (iOS lyrics client)"
    static func get(_ base: String, _ query: [String: String?], headers: [String: String] = [:], timeout: Double = 8) async throws -> Data? {
        var parts = URLComponents(string: base)!
        parts.queryItems = (parts.queryItems ?? []) + query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }.sorted { $0.name < $1.name }
        if parts.queryItems?.isEmpty == true { parts.queryItems = nil }
        // URLComponents leaves "+" alone, and servers read it as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: parts.url!, timeoutInterval: timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200..<300).contains(code) else { throw ProviderError.http(code) }
        return data
    }
}

/// LRCLIB: open, no key, line-synced and plain lyrics.
public struct LRCLIBProvider: LyricsProvider {
    public let id = "lrclib", name = "LRCLIB"
    public init() {}
    private struct Entry: Decodable {
        var id: Int; var trackName: String; var artistName: String; var albumName: String?
        var duration: Double?; var syncedLyrics: String?; var plainLyrics: String?
    }
    public func lyrics(for track: TrackIdentity) async throws -> [LyricsResult] {
        guard let data = try await HTTP.get("https://lrclib.net/api/search", ["track_name": track.title, "artist_name": track.artist]) else { return [] }
        return try JSONDecoder().decode([Entry].self, from: data).compactMap { entry in
            guard let text = entry.syncedLyrics ?? entry.plainLyrics, let document = try? LyricsImporter.parse(text) else { return nil }
            let found = TrackIdentity(title: entry.trackName, artist: entry.artistName, album: entry.albumName, duration: entry.duration)
            return LyricsResult(id: "lrclib-\(entry.id)", providerID: id, providerName: name, document: document,
                                match: TrackMatcher.score(track, found), attribution: "Lyrics from LRCLIB")
        }
    }
}

/// Unison: community lyrics up to syllable timing. The project requires the attribution line to be shown.
public struct UnisonProvider: LyricsProvider {
    public let id = "unison", name = "Better Lyrics Unison"
    public init() {}
    private struct Envelope: Decodable { var success: Bool; var data: Entry? }
    private struct Entry: Decodable {
        struct Submitter: Decodable { var displayName: String?; var keyId: String? }
        var id: LossyString; var song: String?; var artist: String?; var lyrics: String; var videoId: String?; var submitter: Submitter?
    }
    public func lyrics(for track: TrackIdentity) async throws -> [LyricsResult] {
        let query: [String: String?] = ["v": track.youtubeID, "isrc": track.isrc, "song": track.title, "artist": track.artist,
                                        "album": track.album, "duration": track.duration.map { String(Int($0.rounded())) }]
        guard let data = try await HTTP.get("https://unison.betterlyrics.org/lyrics", query),
              let entry = try JSONDecoder().decode(Envelope.self, from: data).data else { return [] }
        let found = TrackIdentity(title: entry.song ?? "", artist: entry.artist ?? "")
        return [LyricsResult(id: "unison-\(entry.id.value)", providerID: id, providerName: name,
                             document: try LyricsImporter.parse(entry.lyrics), match: TrackMatcher.score(track, found),
                             attribution: "Lyrics from Unison",
                             submitter: entry.submitter.flatMap { person in person.displayName.map { name in
                                 Credit(name: name, url: person.keyId.flatMap { URL(string: "https://unison.betterlyrics.org/curator/\($0)") }) } },
                             page: URL(string: entry.videoId.map { "https://unison.betterlyrics.org/song/\($0)" } ?? "https://unison.betterlyrics.org"))]
    }
}

/// The API's id may be a number or a string.
struct LossyString: Decodable {
    var value: String
    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if let number = try? box.decode(Int.self) { value = String(number) } else { value = try box.decode(String.self) }
    }
}

public struct LyricsLookup: Codable, Sendable {
    public var results: [LyricsResult]
    public var failures: [String: String]
    public init(results: [LyricsResult], failures: [String: String]) { self.results = results; self.failures = failures }
}

public struct ProviderManager: Sendable {
    public var providers: [any LyricsProvider]
    /// When true the user's source order beats better timing.
    public var strictOrder: Bool
    public init(providers: [any LyricsProvider], strictOrder: Bool = false) { self.providers = providers; self.strictOrder = strictOrder }

    private struct Outcome: Sendable { var id: String; var results: [LyricsResult]; var failure: String? }

    /// Asks every enabled source at once. One source failing never hides the others.
    /// `found` is called with everything so far each time a source answers, so a slow source doesn't hold up the lyrics.
    public func lookUp(_ track: TrackIdentity, found report: (@Sendable ([LyricsResult]) async -> Void)? = nil) async -> LyricsLookup {
        await withTaskGroup(of: Outcome.self) { group in
            for provider in providers {
                group.addTask {
                    do { return Outcome(id: provider.id, results: try await provider.lyrics(for: track), failure: nil) }
                    catch { return Outcome(id: provider.id, results: [], failure: error.localizedDescription) }
                }
            }
            var found: [LyricsResult] = [], failures: [String: String] = [:]
            for await outcome in group {
                found += outcome.results
                if let failure = outcome.failure { failures[outcome.id] = failure }
                if let report, !outcome.results.isEmpty { await report(Self.rank(found, order: providers.map(\.id), strictOrder: strictOrder)) }
            }
            return LyricsLookup(results: Self.rank(found, order: providers.map(\.id), strictOrder: strictOrder), failures: failures)
        }
    }

    public static func rank(_ results: [LyricsResult], order: [String], strictOrder: Bool) -> [LyricsResult] {
        func place(_ result: LyricsResult) -> Int { order.firstIndex(of: result.providerID) ?? order.count }
        return results.filter { $0.match >= TrackMatcher.threshold }.sorted { a, b in
            if strictOrder, place(a) != place(b) { return place(a) < place(b) }
            if a.document.level != b.document.level { return a.document.level > b.document.level }
            if place(a) != place(b) { return place(a) < place(b) }
            return a.match > b.match
        }
    }
}

/// Sources that were asked for but cannot be switched on yet, with the reason shown to the user.
public struct UnavailableSource: Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let reason: String
    public static let all: [UnavailableSource] = [
        .init(name: "Spotify", reason: "No official lyrics API. Tools that read them sign in with your private Spotify cookie."),
        .init(name: "Apple Music", reason: "Apple's API gives apps no access to lyric text."),
        .init(name: "YouTube Music", reason: "No official lyrics API. Some of its lyrics reach you through lrcmux."),
        .init(name: "SimpMusic Lyrics", reason: "Its server only answers SimpMusic's own apps. Needs the project's permission."),
        .init(name: "LyricsPlus", reason: "Relays other services' lyrics. Terms still to be confirmed."),
        .init(name: "Spicy Lyrics", reason: "No public API found. Import its TTML files and add the maker's name under Lyrics sources."),
        .init(name: "QQ Music", reason: "No public API, and neither Lyrica nor lrcmux reads it. Some of its timings reach you through Better Lyrics and KuGou."),
        .init(name: "Genius words", reason: "Genius gives apps meanings and credits, but not the words. Your own Lyrica server can add them. You can also open the Genius page in the app."),
        .init(name: "LyricFind", reason: "Needs a commercial contract."),
    ]
}
