import Foundation

/// LRC.RED: a free catalog filed by ISRC. Asks for a visible credit.
public struct LRCRedProvider: LyricsProvider {
    public let id = "lrcred", name = "LRC.RED"
    public init() {}
    private struct Search: Decodable { var hits: [Hit]? }
    private struct Hit: Decodable { var isrc: String?; var title: String?; var artist: String?; var album: String?; var duration: Double? }
    struct Song: Decodable {
        /// The original TTML. The reply also carries a parsed copy, which is not needed.
        var source: String?
    }

    public func lyrics(for track: TrackIdentity) async throws -> [LyricsResult] {
        if let isrc = Self.valid(track.isrc), let result = try await song(isrc, match: 1) { return [result] }
        guard let data = try await HTTP.get("https://lrc.red/search.json", ["q": "\(track.title) \(track.artist)"]) else { return [] }
        let hits = try JSONDecoder().decode(Search.self, from: data).hits ?? []
        let ranked = hits.compactMap { hit -> (String, Double)? in
            guard let isrc = Self.valid(hit.isrc), let title = hit.title else { return nil }
            let found = TrackIdentity(title: title, artist: hit.artist ?? "", album: hit.album, duration: hit.duration.map { $0 > 10_000 ? $0 / 1000 : $0 })
            return (isrc, TrackMatcher.score(track, found))
        }.filter { $0.1 >= TrackMatcher.threshold }.sorted { $0.1 > $1.1 }
        for (isrc, match) in ranked.prefix(2) { if let result = try await song(isrc, match: match) { return [result] } }
        return []
    }
    private func song(_ isrc: String, match: Double) async throws -> LyricsResult? {
        guard let data = try await HTTP.get("https://lrc.red/s/\(isrc).song.json", [:]) else { return nil }
        let song = try JSONDecoder().decode(Song.self, from: data)
        guard let source = song.source, !source.isEmpty else { return nil }
        let document: LyricsDocument? = try LyricsImporter.parse(source)
        return document.map { LyricsResult(id: "lrcred-\(isrc)", providerID: id, providerName: name, document: $0, match: match, attribution: "Lyrics from LRC.RED (https://lrc.red)") }
    }
    static func valid(_ isrc: String?) -> String? {
        guard let code = isrc?.uppercased().filter({ $0 != "-" }), code.count == 12, code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return code
    }
}

/// The Better Lyrics API. Songs it already holds are free; new ones need a key from the project.
public struct BetterLyricsProvider: LyricsProvider {
    public let id = "betterlyrics", name = "Better Lyrics"
    private let key: String?
    public init(key: String?) { self.key = key }
    private struct Answer: Decodable { var ttml: String; var score: Double? }

    public func lyrics(for track: TrackIdentity) async throws -> [LyricsResult] {
        let query: [String: String?] = ["s": track.title, "a": track.artist, "al": track.album,
                                        "d": track.duration.map { String(Int($0.rounded())) }, "videoId": track.youtubeID]
        let data: Data?
        do { data = try await HTTP.get("https://api.betterlyrics.org/getLyrics", query, headers: key.map { ["X-API-Key": $0] } ?? [:]) }
        catch ProviderError.http(401) where key == nil { return [] } // Not in its free cache.
        guard let data else { return [] }
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        let document = try LyricsImporter.parse(answer.ttml)
        // The answer names no song, so check that the lyrics at least fit inside this one.
        guard let duration = track.duration, let end = document.lines.compactMap(\.end).max(), end <= duration + 3 else { return [] }
        return [LyricsResult(id: "betterlyrics-\(track.title)-\(track.artist)", providerID: id, providerName: name, document: document,
                             match: answer.score ?? 0.8, attribution: "Lyrics from Better Lyrics (https://better-lyrics.boidu.dev)")]
    }
}

/// Musixmatch's official developer API, with the user's own key. What it returns depends on their plan.
public struct MusixmatchProvider: LyricsProvider {
    public let id = "musixmatch", name = "Musixmatch"
    private let key: String?
    public init(key: String?) { self.key = key }

    public func lyrics(for track: TrackIdentity) async throws -> [LyricsResult] {
        guard let key else { return [] }
        guard let body = try await call("matcher.track.get", ["q_track": track.title, "q_artist": track.artist, "q_album": track.album, "track_isrc": track.isrc], key),
              let song = body["track"] as? [String: Any], let trackID = song["track_id"] as? Int else { return [] }
        let found = TrackIdentity(title: song["track_name"] as? String ?? "", artist: song["artist_name"] as? String ?? "",
                                  duration: (song["track_length"] as? Double).flatMap { $0 > 0 ? $0 : nil }, isrc: song["track_isrc"] as? String)
        let match = TrackMatcher.score(track, found)
        guard match >= TrackMatcher.threshold else { return [] }
        let query = ["track_id": String(trackID)]

        var document: LyricsDocument?, credit: String?
        if let rich = try await call("track.richsync.get", query, key)?["richsync"] as? [String: Any], let text = rich["richsync_body"] as? String {
            document = try? MusixmatchFormat.richSync(text); credit = rich["lyrics_copyright"] as? String
        }
        if document == nil, let lines = try await call("track.subtitle.get", query, key)?["subtitle"] as? [String: Any], let text = lines["subtitle_body"] as? String {
            document = try? LyricsImporter.parse(text); credit = lines["lyrics_copyright"] as? String
        }
        if document == nil, let plain = try await call("track.lyrics.get", query, key)?["lyrics"] as? [String: Any],
           plain["restricted"] as? Int != 1, let text = plain["lyrics_body"] as? String, !text.isEmpty {
            document = try? LyricsImporter.parse(text); credit = plain["lyrics_copyright"] as? String
        }
        guard let document else { return [] }
        let notice = credit.flatMap { $0.isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return [LyricsResult(id: "musixmatch-\(trackID)", providerID: id, providerName: name, document: document, match: match,
                             attribution: ["Lyrics from Musixmatch", notice].compactMap { $0 }.joined(separator: ". "))]
    }

    /// Nil when the song or the plan has nothing to give. A bad key is reported.
    private func call(_ method: String, _ query: [String: String?], _ key: String) async throws -> [String: Any]? {
        guard let data = try await HTTP.get("https://api.musixmatch.com/ws/1.1/\(method)", query.merging(["apikey": key, "format": "json"]) { $1 }),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let message = root["message"] as? [String: Any] else { return nil }
        let status = (message["header"] as? [String: Any])?["status_code"] as? Int ?? 0
        if status == 401 { throw ProviderError.http(401) }
        return status == 200 ? message["body"] as? [String: Any] : nil
    }
}

public enum MusixmatchFormat {
    private struct Line: Decodable { var ts: Double; var te: Double; var l: [Piece] }
    private struct Piece: Decodable { var c: String; var o: Double }

    /// Rich sync: each line has a start, an end, and pieces of text with offsets from the line's start.
    public static func richSync(_ json: String) throws -> LyricsDocument {
        let lines = try JSONDecoder().decode([Line].self, from: Data(json.utf8)).sorted { $0.ts < $1.ts }
        var out: [LyricLine] = []
        for line in lines {
            var words: [Word] = [], gap = true
            for (i, piece) in line.l.enumerated() {
                let text = piece.c.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { gap = true; continue }
                let end = i + 1 < line.l.count ? line.ts + line.l[i + 1].o : line.te
                let syllable = Syllable(text, start: line.ts + piece.o, end: max(end, line.ts + piece.o + 0.05))
                if gap || piece.c.first?.isWhitespace == true || words.isEmpty { words.append(Word([syllable])) }
                else { words[words.count - 1].syllables.append(syllable) }
                gap = piece.c.last?.isWhitespace == true
            }
            if !words.isEmpty { out.append(LyricLine(id: out.count, start: line.ts, end: line.te, words: words)) }
        }
        guard !out.isEmpty else { throw LyricsError.noTimedLines }
        return LyricsDocument(lines: out)
    }
}

/// NetEase Cloud Music through a public relay. NetEase does not offer this to outside apps, so it starts switched off.
public struct NetEaseProvider: LyricsProvider {
    public let id = "netease", name = "NetEase Cloud Music (unofficial)"
    public init() {}
    private static let base = "https://music.xianqiao.wang/neteaseapiv2"
    private struct Search: Decodable { var result: Found? }
    private struct Found: Decodable { var songs: [Song]? }
    private struct Song: Decodable { var id: Int; var name: String; var artists: [Named]?; var album: Named?; var duration: Double? }
    private struct Named: Decodable { var name: String? }
    private struct Answer: Decodable { var lrc: Text?; var klyric: Text?; var tlyric: Text? }
    private struct Text: Decodable { var lyric: String? }

    public func lyrics(for track: TrackIdentity) async throws -> [LyricsResult] {
        guard let data = try await HTTP.get(Self.base + "/search", ["limit": "10", "type": "1", "keywords": "\(TrackMatcher.core(track.title)) \(track.artist)"]) else { return [] }
        let songs = try JSONDecoder().decode(Search.self, from: data).result?.songs ?? []
        let best = songs.map { song in
            (song, TrackMatcher.score(track, TrackIdentity(title: song.name, artist: (song.artists ?? []).compactMap(\.name).joined(separator: ", "),
                                                           album: song.album?.name, duration: song.duration.map { $0 / 1000 })))
        }.filter { $0.1 >= TrackMatcher.threshold }.max { $0.1 < $1.1 }
        guard let (song, match) = best, let body = try await HTTP.get(Self.base + "/lyric", ["id": String(song.id)]) else { return [] }
        let answer = try JSONDecoder().decode(Answer.self, from: body)
        guard let document = NetEaseFormat.parse(karaoke: answer.klyric?.lyric, lines: answer.lrc?.lyric, translation: answer.tlyric?.lyric) else { return [] }
        return [LyricsResult(id: "netease-\(song.id)", providerID: id, providerName: name, document: document, match: match, attribution: "Lyrics from NetEase Cloud Music")]
    }
}

public enum NetEaseFormat {
    /// Lines such as "作词 : name" credit people and are not sung.
    private static let credits = #"^\s*(作?\s*词|作?\s*曲|编\s*曲?|监\s*制?|原唱|翻唱|制作|混音|录音|出品|发行|吉他|贝斯|鼓|钢琴|和声|lrc|lyrics?|composer|producer|publish|vocal|guitar|program|produce|write|mix)[^:：]*[:：]"#
    private static func isCredit(_ text: String) -> Bool { text.range(of: credits, options: [.regularExpression, .caseInsensitive]) != nil }

    public static func parse(karaoke: String?, lines: String?, translation: String?) -> LyricsDocument? {
        if lines?.contains("纯音乐") == true { return nil }
        var document = karaoke.flatMap(words) ?? lines.flatMap { try? LRC.parse($0) }
        document?.lines.removeAll { isCredit($0.text) }
        guard var result = document, !result.lines.isEmpty else { return nil }
        let translated = translation.flatMap { try? LRC.parse($0) }?.lines.filter { !isCredit($0.text) } ?? []
        for i in result.lines.indices {
            result.lines[i].id = i
            let start = result.lines[i].start ?? 0
            if let near = translated.min(by: { abs(($0.start ?? 0) - start) < abs(($1.start ?? 0) - start) }), abs((near.start ?? 0) - start) < 0.4 { result.lines[i].translation = near.text }
        }
        return result
    }

    /// `[start,length](0,508)Don't(0,1) (0,151)want`: milliseconds, with each word's length before it.
    static func words(_ text: String) -> LyricsDocument? {
        guard let head = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\]"#), let piece = try? NSRegularExpression(pattern: #"\(\d+,(\d+)\)([^(]*)"#) else { return nil }
        var out: [LyricLine] = []
        for row in text.components(separatedBy: .newlines) {
            let full = NSRange(row.startIndex..., in: row)
            guard let match = head.firstMatch(in: row, range: full), let a = Range(match.range(at: 1), in: row), let b = Range(match.range(at: 2), in: row),
                  let start = Double(row[a]), let length = Double(row[b]) else { continue }
            var cursor = start / 1000, list: [Word] = [], gap = true
            for part in piece.matches(in: row, range: full) {
                guard let time = Range(part.range(at: 1), in: row), let words = Range(part.range(at: 2), in: row), let ms = Double(row[time]) else { continue }
                let raw = String(row[words]), trimmed = raw.trimmingCharacters(in: .whitespaces), end = cursor + ms / 1000
                if trimmed.isEmpty { gap = true } else {
                    if gap || raw.first == " " || list.isEmpty { list.append(Word([Syllable(trimmed, start: cursor, end: end)])) }
                    else { list[list.count - 1].syllables.append(Syllable(trimmed, start: cursor, end: end)) }
                    gap = raw.last == " "
                }
                cursor = end
            }
            if !list.isEmpty { out.append(LyricLine(id: out.count, start: start / 1000, end: (start + length) / 1000, words: list)) }
        }
        return out.isEmpty ? nil : LyricsDocument(lines: out)
    }
}
