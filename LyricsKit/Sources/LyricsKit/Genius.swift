import Foundation

public struct SongMeaning: Codable, Hashable, Sendable {
    public struct Note: Codable, Hashable, Identifiable, Sendable {
        public var id: Int
        public var fragment: String
        public var text: String
        public var isVerified: Bool
        public var votes: Int
        public var authors: [String]
        public var url: URL?
    }
    public var songID: Int
    public var about: String?
    public var writers: [String]
    public var producers: [String]
    public var releaseDate: String?
    public var album: String?
    public var page: URL?
    public var notes: [Note]
}

/// Genius's official API with the user's own client access token: meanings, writers and producers. It has no lyric text.
public struct Genius: Sendable {
    private let token: String
    public init(token: String) { self.token = token }
    private static let base = "https://api.genius.com"

    private struct Box<T: Decodable>: Decodable { var response: T }
    private struct Hits: Decodable {
        struct Hit: Decodable { var type: String?; var result: Song }
        var hits: [Hit]
    }
    private struct Name: Decodable { var name: String }
    private struct Text: Decodable { var plain: String? }
    private struct Song: Decodable {
        var id: Int; var title: String; var artist_names: String?; var primary_artist: Name?; var url: URL?
        var description: Text?; var writer_artists: [Name]?; var producer_artists: [Name]?; var release_date_for_display: String?; var album: Name?
    }
    private struct SongBox: Decodable { var song: Song }
    private struct Referents: Decodable { var referents: [Referent] }
    private struct Referent: Decodable {
        struct Annotation: Decodable {
            struct Author: Decodable { struct User: Decodable { var name: String? }; var user: User? }
            var id: Int; var body: Text; var verified: Bool?; var votes_total: Int?; var authors: [Author]?; var url: URL?; var share_url: URL?
        }
        var fragment: String; var is_description: Bool?; var annotations: [Annotation]
    }

    public func meaning(of track: TrackIdentity) async throws -> SongMeaning? {
        guard let hits: Hits = try await get("/search", ["q": "\(TrackMatcher.core(track.title)) \(track.artist)"]) else { return nil }
        var wanted = track; wanted.duration = nil // Genius does not know lengths.
        let ranked = hits.hits.filter { $0.type == nil || $0.type == "song" }.map { hit in
            (hit.result, TrackMatcher.score(wanted, TrackIdentity(title: hit.result.title, artist: hit.result.artist_names ?? hit.result.primary_artist?.name ?? "")))
        }.filter { $0.1 >= TrackMatcher.threshold }
        guard let id = ranked.max(by: { $0.1 < $1.1 })?.0.id,
              let song = (try await get("/songs/\(id)", ["text_format": "plain"]) as SongBox?)?.song else { return nil }
        var notes: [SongMeaning.Note] = []
        for page in 1...4 {
            let list = (try await get("/referents", ["song_id": String(id), "text_format": "plain", "per_page": "50", "page": String(page)]) as Referents?)?.referents ?? []
            for item in list where item.is_description != true {
                guard let note = item.annotations.first, let text = note.body.plain, !text.isEmpty else { continue }
                notes.append(.init(id: note.id, fragment: item.fragment, text: text, isVerified: note.verified ?? false, votes: note.votes_total ?? 0,
                                   authors: (note.authors ?? []).compactMap { $0.user?.name }, url: note.share_url ?? note.url))
            }
            if list.count < 50 { break }
        }
        let about = song.description?.plain.flatMap { ["", "?"].contains($0) ? nil : $0 }
        return SongMeaning(songID: id, about: about, writers: (song.writer_artists ?? []).map(\.name), producers: (song.producer_artists ?? []).map(\.name),
                           releaseDate: song.release_date_for_display, album: song.album?.name, page: song.url, notes: notes)
    }
    private func get<T: Decodable>(_ path: String, _ query: [String: String?]) async throws -> T? {
        guard let data = try await HTTP.get(Self.base + path, query, headers: ["Authorization": "Bearer \(token)"]) else { return nil }
        return try JSONDecoder().decode(Box<T>.self, from: data).response
    }
}

public enum NoteMatcher {
    /// Which notes belong to which lines, whatever source the lyrics came from.
    public static func place(_ notes: [SongMeaning.Note], on document: LyricsDocument) -> [Int: [SongMeaning.Note]] {
        let lines = document.lines.map { ($0.id, AIAlignment.key($0.text)) }
        var out: [Int: [SongMeaning.Note]] = [:]
        for note in notes {
            // Section labels such as "[Chorus]" are not sung.
            let parts = note.fragment.components(separatedBy: .newlines).map(AIAlignment.key).filter { $0.count >= 4 }
            for (id, line) in lines where line.count >= 4 {
                let hit = parts.contains { part in
                    if part == line || (part.count >= 8 && line.contains(part)) || (line.count >= 8 && part.contains(line)) { return true }
                    return min(part.count, line.count) >= 8 && AIAlignment.similarity(part, line) >= 0.8
                }
                if hit { out[id, default: []].append(note) }
            }
        }
        return out
    }
}
