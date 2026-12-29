import Foundation

/// Reads the line lists that lrcmux and Lyrica answer with. Times are in milliseconds.
enum TimedReply {
    static func document(_ rows: [[String: Any]]) -> LyricsDocument? {
        func time(_ row: [String: Any], _ keys: String...) -> Double? { keys.lazy.compactMap { (row[$0] as? NSNumber)?.doubleValue }.first.map { $0 / 1000 } }
        var lines: [LyricLine] = []
        for row in rows {
            let text = (row["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let start = time(row, "start", "start_time"), end = time(row, "end", "end_time")
            var words: [Word] = []
            // Pieces are laid over the line's own text, which shows where one word stops and the next begins.
            var rest = text[...]
            for piece in row["words"] as? [[String: Any]] ?? row["syllables"] as? [[String: Any]] ?? [] {
                let raw = piece["text"] as? String ?? piece["word"] as? String ?? "", clean = raw.trimmingCharacters(in: .whitespaces)
                guard !clean.isEmpty, let from = time(piece, "start", "start_time") else { continue }
                let syllable = Syllable(clean, start: from, end: max(from + 0.05, time(piece, "end", "end_time") ?? from + 0.3))
                let joins = !words.isEmpty && rest.hasPrefix(clean) && !rest.isEmpty
                if let place = rest.range(of: clean) { rest = rest[place.upperBound...] }
                if joins { words[words.count - 1].syllables.append(syllable) } else { words.append(Word([syllable])) }
            }
            if words.isEmpty { words = text.split(whereSeparator: \.isWhitespace).map { Word([Syllable(String($0))]) } }
            guard !words.isEmpty else { continue }
            lines.append(LyricLine(id: lines.count, start: start, end: end, words: words))
        }
        return lines.isEmpty ? nil : LyricsDocument(lines: lines)
    }
}

/// lrcmux (https://lrcmux.dev): an open project that asks Genius, Deezer, KuGou, NetEase, YouTube Music and LRCLIB.
/// The public server allows about 45 requests an hour, so answers are kept on the phone.
public struct LrcmuxProvider: LyricsProvider {
    public let id: String, name: String
    private let sources: String
    private let level: String
    /// The best timing from any of its sources except LRCLIB, which GMusic asks itself.
    public static let best = LrcmuxProvider(id: "lrcmux", name: "lrcmux", sources: "!lrclib", level: "word")
    /// Genius's words. Genius has no timing, so these are for reading or for the AI to time.
    public static let genius = LrcmuxProvider(id: "geniuswords", name: "Genius words", sources: "genius", level: "none")

    public func lyrics(for track: TrackIdentity) async throws -> [LyricsResult] {
        let query: [String: String?] = ["artist": track.artist, "title": track.title, "album": track.album, "isrc": track.isrc,
                                        "duration": track.duration.map { String(Int($0.rounded())) }, "level": level, "sources": sources, "format": "json"]
        guard let data = try await HTTP.get("https://api.lrcmux.dev/get", query, timeout: 14) else { return [] }
        return try read(data, for: track)
    }
    func read(_ data: Data, for track: TrackIdentity) throws -> [LyricsResult] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let rows = root["lines"] as? [[String: Any]], let document = TimedReply.document(rows) else { return [] }
        let song = root["track"] as? [String: Any] ?? [:], source = (root["meta"] as? [String: Any])?["source"] as? [String: Any]
        let found = TrackIdentity(title: song["title"] as? String ?? track.title, artist: song["artist"] as? String ?? track.artist, album: song["album"] as? String,
                                  duration: (song["duration"] as? NSNumber)?.doubleValue.nonZero, isrc: song["isrc"] as? String)
        let origin = source?["name"] as? String
        return [LyricsResult(id: "\(id)-\(track.title)-\(track.artist)", providerID: id, providerName: origin.map { "\($0) through lrcmux" } ?? name, document: document,
                             match: TrackMatcher.score(track, found), attribution: "Lyrics from \(origin.map { "\($0), " } ?? "")found by lrcmux (https://lrcmux.dev)",
                             page: (source?["url"] as? String).flatMap { URL(string: $0) } ?? URL(string: "https://lrcmux.dev"))]
    }
}
private extension Double { var nonZero: Double? { self > 0 ? self : nil } }

/// Lyrica (https://github.com/Wilooper/Lyrica): a lyrics server the user runs on their own computer.
public struct LyricaProvider: LyricsProvider {
    public let id = "lyrica", name = "Lyrica (your server)"
    private let server: URL?
    public init(address: String?) { server = address.flatMap(Self.url) }

    /// Accepts "192.168.1.20:9999" as well as a full address.
    public static func url(_ text: String) -> URL? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !clean.isEmpty, let url = URL(string: clean.contains("://") ? clean : "http://" + clean), url.host != nil, ["http", "https"].contains(url.scheme) else { return nil }
        return url
    }

    public func lyrics(for track: TrackIdentity) async throws -> [LyricsResult] {
        guard server != nil else { return [] }
        async let timed = ask(track, ["timestamps": "true", "word": "true"], tag: "timed")
        // Source 1 is Genius. "pass" stops Lyrica from answering with another source instead.
        async let genius = ask(track, ["sequence": "1", "pass": "true"], tag: "genius")
        let words = (try? await genius) ?? nil
        return [try await timed, words].compactMap { $0 }
    }
    private func ask(_ track: TrackIdentity, _ extra: [String: String], tag: String) async throws -> LyricsResult? {
        guard let server else { return nil }
        let query = extra.merging(["artist": track.artist, "song": track.title]) { $1 }
        guard let data = try await HTTP.get(server.absoluteString + "/lyrics/", query.mapValues { Optional($0) }, timeout: 25) else { return nil }
        return try Self.read(data, for: track, tag: tag)
    }
    static func read(_ data: Data, for track: TrackIdentity, tag: String) throws -> LyricsResult? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["status"] as? String == "success", let body = root["data"] as? [String: Any] else { return nil }
        let rows = body["timed_lyrics"] as? [[String: Any]] ?? []
        guard let document = TimedReply.document(rows) ?? (body["lyrics"] as? String).flatMap({ try? LyricsImporter.parse($0) }) else { return nil }
        let origin = (body["source"] as? String ?? "").replacingOccurrences(of: "_", with: " ").capitalized
        let found = TrackIdentity(title: body["title"] as? String ?? track.title, artist: body["artist"] as? String ?? track.artist)
        return LyricsResult(id: "lyrica-\(tag)-\(track.title)-\(track.artist)", providerID: "lyrica", providerName: "\(origin.isEmpty ? "Lyrics" : origin) through Lyrica", document: document,
                            match: TrackMatcher.score(track, found), attribution: "Lyrics from \(origin.isEmpty ? "" : origin + ", ")found by your Lyrica server")
    }
}
