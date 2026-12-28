import Foundation

/// A song in Apple's public store search, used for facts about songs: explicit tag, album, track number, genre.
public struct CatalogSong: Codable, Hashable, Identifiable, Sendable {
    public var trackId: Int
    public var trackName: String
    public var artistName: String
    public var collectionId: Int?
    public var collectionName: String?
    public var collectionArtistName: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var trackTimeMillis: Double?
    public var trackExplicitness: String?
    public var primaryGenreName: String?
    public var releaseDate: String?
    public var artworkUrl100: URL?
    public var id: Int { trackId }
    public var isExplicit: Bool { trackExplicitness == "explicit" }
    public var identity: TrackIdentity { TrackIdentity(title: trackName, artist: artistName, album: collectionName, duration: trackTimeMillis.map { $0 / 1000 }) }
    public var artwork: URL? { artworkUrl100.flatMap { URL(string: $0.absoluteString.replacingOccurrences(of: "100x100", with: "1000x1000")) } }
}

public enum AlbumKind: String, Codable, Sendable {
    case album = "Album", ep = "EP", single = "Single"
    /// The store writes the kind into the name: "Broken - EP".
    public static func split(_ name: String) -> (name: String, kind: AlbumKind) {
        for (suffix, kind) in [(" - EP", AlbumKind.ep), (" - Single", .single), (" EP", .ep)] where name.hasSuffix(suffix) {
            return (suffix == " EP" ? name : String(name.dropLast(suffix.count)), kind)
        }
        return (name, .album)
    }
}

public enum Catalog {
    private struct Page: Decodable { var results: [Row] }
    /// Rows can be albums, which have no track id, so each row may fail on its own.
    private struct Row: Decodable { var song: CatalogSong?; init(from decoder: Decoder) throws { song = try? CatalogSong(from: decoder) } }

    public static func search(_ text: String, limit: Int = 12) async throws -> [CatalogSong] {
        guard let data = try await HTTP.get("https://itunes.apple.com/search", ["term": text, "entity": "song", "limit": String(limit)]) else { return [] }
        return try JSONDecoder().decode(Page.self, from: data).results.compactMap(\.song)
    }
    /// The same recording as `track`, or nil when nothing is a safe match. Prefers the album the file names.
    public static func match(_ track: TrackIdentity) async throws -> CatalogSong? {
        best(for: track, in: try await search("\(TrackMatcher.core(track.title)) \(track.artist)"))
    }
    static func best(for track: TrackIdentity, in songs: [CatalogSong]) -> CatalogSong? {
        songs.map { song -> (CatalogSong, Double) in
            var score = TrackMatcher.score(track, song.identity)
            if score >= TrackMatcher.threshold, let a = track.album, let b = song.collectionName, TrackMatcher.tokens(AlbumKind.split(a).name) == TrackMatcher.tokens(AlbumKind.split(b).name) { score += 0.5 }
            return (song, score)
        }.filter { $0.1 >= TrackMatcher.threshold }.max { $0.1 < $1.1 }?.0
    }
    public static func album(_ id: Int) async throws -> [CatalogSong] {
        guard let data = try await HTTP.get("https://itunes.apple.com/lookup", ["id": String(id), "entity": "song", "limit": "200"]) else { return [] }
        return try JSONDecoder().decode(Page.self, from: data).results.compactMap(\.song).sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) }
    }
}

/// Paxsenix's public Apple Music route, and its keyed API when the user has a key.
public struct PaxsenixProvider: LyricsProvider {
    public let id = "paxsenix", name = "Paxsenix"
    private let key: String?
    public init(key: String?) { self.key = key }

    public func lyrics(for track: TrackIdentity) async throws -> [LyricsResult] {
        guard let song = try await Catalog.match(track) else { return [] }
        let data: Data?
        if let key { data = try await HTTP.get("https://api.paxsenix.org/lyrics/applemusic", ["id": String(song.trackId), "ttml": "true"], headers: ["Authorization": "Bearer \(key)"]) }
        else { data = try await HTTP.get("https://lyrics.paxsenix.org/apple-music/lyrics", ["id": String(song.trackId), "ttml": "true"]) }
        guard let data, let document = PaxsenixFormat.parse(data) else { return [] }
        return [LyricsResult(id: "paxsenix-\(song.trackId)", providerID: id, providerName: name, document: document,
                             match: TrackMatcher.score(track, song.identity), attribution: "Lyrics through Paxsenix", page: URL(string: "https://lyrics.paxsenix.org"))]
    }
}

public enum PaxsenixFormat {
    private struct Lines: Decodable { var content: [Line] }
    private struct Line: Decodable { var timestamp: Double?; var endtime: Double?; var text: [Piece]; var background: Bool?; var backgroundText: [Piece]?; var oppositeTurn: Bool? }
    private struct Piece: Decodable { var text: String; var timestamp: Double?; var endtime: Double?; var part: Bool? }

    /// The answer is TTML, a JSON wrapper around TTML, or lines of timed pieces in milliseconds.
    public static func parse(_ data: Data) -> LyricsDocument? {
        if let lines = try? JSONDecoder().decode(Lines.self, from: data), !lines.content.isEmpty { return document(lines.content) }
        if let text = String(data: data, encoding: .utf8), text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") { return try? LyricsImporter.parse(text) }
        guard let root = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return nil }
        return find(root)
    }
    private static func find(_ value: Any) -> LyricsDocument? {
        if let text = value as? String { return text.contains("<tt") || text.hasPrefix("[") ? try? LyricsImporter.parse(text) : nil }
        guard let object = value as? [String: Any] else { return nil }
        for key in ["ttmlContent", "ttml", "lyrics", "lrc", "elrc", "content", "data"] { if let inner = object[key], let found = find(inner) { return found } }
        return nil
    }
    private static func words(_ pieces: [Piece], end: Double?) -> [Word] {
        var out: [Word] = [], joins = false
        for (i, piece) in pieces.enumerated() {
            let text = piece.text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { joins = false; continue }
            let start = piece.timestamp.map { $0 / 1000 }
            let stop = (piece.endtime ?? (i + 1 < pieces.count ? pieces[i + 1].timestamp : nil)).map { $0 / 1000 } ?? end
            let syllable = Syllable(text, start: start, end: stop)
            if joins, !out.isEmpty { out[out.count - 1].syllables.append(syllable) } else { out.append(Word([syllable])) }
            joins = piece.part == true
        }
        return out
    }
    private static func document(_ lines: [Line]) -> LyricsDocument? {
        var out: [LyricLine] = []
        for (i, line) in lines.enumerated() {
            let end = (line.endtime ?? (i + 1 < lines.count ? lines[i + 1].timestamp : nil)).map { $0 / 1000 }
            var list = words(line.text, end: end)
            if line.text.count == 1, let only = line.text.first, only.text.contains(" ") { list = plainWords(only.text) }
            guard !list.isEmpty else { continue }
            out.append(LyricLine(id: out.count, start: line.timestamp.map { $0 / 1000 }, end: end, words: list,
                                 background: words(line.backgroundText ?? [], end: end), isSecondVoice: line.oppositeTurn ?? false))
        }
        return out.isEmpty ? nil : LyricsDocument(lines: out)
    }
}
