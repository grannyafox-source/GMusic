import Foundation

public struct TransferList: Hashable, Sendable {
    public var name: String
    public var tracks: [TrackIdentity]
    public init(name: String, tracks: [TrackIdentity]) { self.name = name; self.tracks = tracks }
}

public enum TransferError: LocalizedError {
    case notRecognized
    public var errorDescription: String? { "No songs were found in this file. GMusic reads CSV exports, the iTunes library XML, Spotify's account data JSON, M3U playlists, and text with one \"Artist - Title\" per line." }
}

/// Reads libraries and playlists that other services and tools export.
public enum TransferReader {
    public static func read(_ data: Data, name: String) throws -> [TransferList] {
        var lists: [TransferList] = []
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], plist["Tracks"] != nil { lists = itunes(plist) }
        else if let json = try? JSONSerialization.jsonObject(with: data) { lists = spotify(json) }
        else if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: .isoLatin1) {
            let clean = text.replacingOccurrences(of: "\u{FEFF}", with: "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            lists = clean.contains("#EXTM3U") || clean.contains("#EXTINF") ? [m3u(clean, name)] : csv(clean, name) ?? [plain(clean, name)]
        }
        lists = lists.filter { !$0.tracks.isEmpty }
        guard !lists.isEmpty else { throw TransferError.notRecognized }
        return lists
    }

    private static func itunes(_ root: [String: Any]) -> [TransferList] {
        var songs: [Int: TrackIdentity] = [:], order: [Int] = []
        for (key, value) in root["Tracks"] as? [String: [String: Any]] ?? [:] {
            guard let id = Int(key), let title = value["Name"] as? String, value["Podcast"] == nil, value["Has Video"] == nil else { continue }
            songs[id] = TrackIdentity(title: title, artist: value["Artist"] as? String ?? "", album: value["Album"] as? String, duration: (value["Total Time"] as? Double).map { $0 / 1000 })
            order.append(id)
        }
        var lists = [TransferList(name: "Apple Music library", tracks: order.sorted().compactMap { songs[$0] })]
        for list in root["Playlists"] as? [[String: Any]] ?? [] where list["Master"] == nil && list["Distinguished Kind"] == nil && list["Folder"] == nil {
            let ids = (list["Playlist Items"] as? [[String: Any]] ?? []).compactMap { $0["Track ID"] as? Int }
            lists.append(TransferList(name: list["Name"] as? String ?? "Playlist", tracks: ids.compactMap { songs[$0] }))
        }
        return lists
    }

    private static func spotify(_ json: Any) -> [TransferList] {
        guard let root = json as? [String: Any] else { return [] }
        var lists: [TransferList] = []
        for list in root["playlists"] as? [[String: Any]] ?? [] {
            let tracks = (list["items"] as? [[String: Any]] ?? []).compactMap { item -> TrackIdentity? in
                guard let track = item["track"] as? [String: Any], let title = track["trackName"] as? String else { return nil }
                return TrackIdentity(title: title, artist: track["artistName"] as? String ?? "", album: track["albumName"] as? String)
            }
            lists.append(TransferList(name: list["name"] as? String ?? "Playlist", tracks: tracks))
        }
        let liked = (root["tracks"] as? [[String: Any]] ?? []).compactMap { track -> TrackIdentity? in
            guard let title = track["track"] as? String else { return nil }
            return TrackIdentity(title: title, artist: track["artist"] as? String ?? "", album: track["album"] as? String)
        }
        return lists + [TransferList(name: "Spotify Liked Songs", tracks: liked)]
    }

    private static func csv(_ text: String, _ name: String) -> [TransferList]? {
        guard let first = text.split(separator: "\n").first else { return nil }
        let separator = [",", ";", "\t"].map(Character.init).max { a, b in first.filter { $0 == a }.count < first.filter { $0 == b }.count }!
        let table = rows(text, separator)
        guard let header = table.first?.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) else { return nil }
        func column(_ names: [String]) -> Int? { names.lazy.compactMap { header.firstIndex(of: $0) }.first }
        guard let title = column(["track name", "title", "track title", "song", "song name", "name", "track"]),
              let artist = column(["artist name(s)", "artist name", "artist", "artists", "track artist(s)"]) else { return nil }
        let album = column(["album name", "album"]), isrc = column(["isrc"]), list = column(["playlist name", "playlist"])
        let ms = column(["track duration (ms)", "duration (ms)", "duration_ms"])
        var order: [String] = [], groups: [String: [TrackIdentity]] = [:]
        for row in table.dropFirst() where row.count > max(title, artist) && !row[title].isEmpty {
            func cell(_ i: Int?) -> String? { i.flatMap { row.indices.contains($0) && !row[$0].isEmpty ? row[$0] : nil } }
            let group = cell(list) ?? name
            if groups[group] == nil { order.append(group) }
            groups[group, default: []].append(TrackIdentity(title: row[title], artist: row[artist].replacingOccurrences(of: ";", with: ", "), album: cell(album),
                                                            duration: cell(ms).flatMap(Double.init).map { $0 / 1000 }, isrc: cell(isrc)))
        }
        return order.map { TransferList(name: $0, tracks: groups[$0] ?? []) }
    }

    /// Quoted cells may hold separators, doubled quotes and line breaks.
    static func rows(_ text: String, _ separator: Character) -> [[String]] {
        var out: [[String]] = [], row: [String] = [], cell = "", quoted = false
        let all = Array(text)
        var i = 0
        while i < all.count {
            let c = all[i]
            if quoted {
                if c == "\"" { if i + 1 < all.count, all[i + 1] == "\"" { cell.append("\""); i += 1 } else { quoted = false } } else { cell.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == separator { row.append(cell); cell = "" }
            else if c == "\n" { row.append(cell); cell = ""; if row != [""] { out.append(row) }; row = [] }
            else { cell.append(c) }
            i += 1
        }
        row.append(cell)
        if row != [""] { out.append(row) }
        return out
    }

    private static func pair(_ text: String) -> TrackIdentity? {
        for dash in [" - ", " – ", " — "] { if let cut = text.range(of: dash) {
            let artist = text[..<cut.lowerBound].trimmingCharacters(in: .whitespaces), title = text[cut.upperBound...].trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty, !title.isEmpty { return TrackIdentity(title: title, artist: artist) }
        } }
        return nil
    }
    private static func m3u(_ text: String, _ name: String) -> TransferList {
        TransferList(name: name, tracks: text.components(separatedBy: "\n").compactMap { line in
            guard line.hasPrefix("#EXTINF:"), let comma = line.firstIndex(of: ","), var song = pair(String(line[line.index(after: comma)...])) else { return nil }
            song.duration = Double(line[line.index(line.startIndex, offsetBy: 8)..<comma].prefix { $0.isNumber || $0 == "." }).flatMap { $0 > 0 ? $0 : nil }
            return song
        })
    }
    private static func plain(_ text: String, _ name: String) -> TransferList { TransferList(name: name, tracks: text.components(separatedBy: "\n").compactMap(pair)) }
}
