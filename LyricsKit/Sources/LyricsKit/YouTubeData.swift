import Foundation

public struct YouTubeVideo: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var channel: String
    public var duration: Double?
    public var thumbnail: URL?
    /// The song behind the video, worked out from its title and channel.
    public var identity: TrackIdentity { YouTubeData.identity(title: title, channel: channel, duration: duration, id: id) }
}

/// YouTube's official Data API with the user's own key. It finds videos and playlists; it has no audio.
public struct YouTubeData: Sendable {
    private let key: String
    private static let base = "https://www.googleapis.com/youtube/v3/"
    public init(key: String) { self.key = key }

    public func search(_ text: String) async throws -> [YouTubeVideo] {
        let page = try await get("search", ["part": "snippet", "type": "video", "videoCategoryId": "10", "videoEmbeddable": "true", "maxResults": "25", "q": text])
        return try await videos(page.items.compactMap { $0.id?.videoId })
    }

    /// Public and unlisted playlists, up to 500 videos.
    public func playlist(_ id: String) async throws -> (title: String, videos: [YouTubeVideo]) {
        let info = try await get("playlists", ["part": "snippet", "id": id])
        guard let title = info.items.first?.snippet?.title else { throw YouTubeError.noPlaylist }
        var ids: [String] = [], next: String?
        repeat {
            let page = try await get("playlistItems", ["part": "contentDetails", "playlistId": id, "maxResults": "50", "pageToken": next])
            ids += page.items.compactMap { $0.contentDetails?.videoId }
            next = page.nextPageToken
        } while next != nil && ids.count < 500
        var seen = Set<String>()
        return (Self.unescape(title), try await videos(ids.filter { seen.insert($0).inserted }))
    }

    private func videos(_ ids: [String]) async throws -> [YouTubeVideo] {
        var out: [YouTubeVideo] = []
        for start in stride(from: 0, to: ids.count, by: 50) {
            let batch = ids[start..<min(start + 50, ids.count)].joined(separator: ",")
            let page = try await get("videos", ["part": "snippet,contentDetails", "id": batch, "maxResults": "50"])
            out += page.items.compactMap { item in
                guard let id = item.plainID, let snippet = item.snippet else { return nil }
                return YouTubeVideo(id: id, title: Self.unescape(snippet.title ?? ""), channel: Self.unescape(snippet.channelTitle ?? ""),
                                    duration: item.contentDetails?.duration.flatMap(Self.seconds), thumbnail: snippet.thumbnails?["medium"]?.url)
            }
        }
        return out
    }

    private func get(_ path: String, _ query: [String: String?]) async throws -> Page {
        do {
            guard let data = try await HTTP.get(Self.base + path, query.merging(["key": key]) { $1 }) else { throw YouTubeError.noPlaylist }
            return try JSONDecoder().decode(Page.self, from: data)
        } catch ProviderError.http(let code) where code == 400 || code == 401 { throw YouTubeError.badKey }
        catch ProviderError.http(403) { throw YouTubeError.refused }
    }

    struct Page: Decodable { var items: [Item]; var nextPageToken: String? }
    struct Item: Decodable {
        struct ID: Decodable { var videoId: String? }
        struct Snippet: Decodable { var title: String?; var channelTitle: String?; var thumbnails: [String: Image]? }
        struct Image: Decodable { var url: URL? }
        struct Details: Decodable { var duration: String?; var videoId: String? }
        var id: ID?, plainID: String?, snippet: Snippet?, contentDetails: Details?
        enum CodingKeys: String, CodingKey { case id, snippet, contentDetails }
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            // Search answers with an object here, every other call with a string.
            plainID = try? box.decode(String.self, forKey: .id)
            id = try? box.decode(ID.self, forKey: .id)
            snippet = try box.decodeIfPresent(Snippet.self, forKey: .snippet)
            contentDetails = try box.decodeIfPresent(Details.self, forKey: .contentDetails)
        }
    }

    // MARK: Text

    /// "PT1H2M3S" to seconds.
    static func seconds(_ iso: String) -> Double? {
        guard iso.hasPrefix("PT") else { return nil }
        var total = 0.0, digits = ""
        for c in iso.dropFirst(2) {
            if c.isNumber { digits.append(c); continue }
            guard let value = Double(digits), let unit = ["H": 3600.0, "M": 60, "S": 1][String(c)] else { return nil }
            total += value * unit; digits = ""
        }
        return total
    }
    static func unescape(_ text: String) -> String {
        [("&#39;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
    /// Reads a playlist id out of a pasted YouTube or YouTube Music link.
    public static func playlistID(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = URLComponents(string: trimmed)?.queryItems?.first { $0.name == "list" }?.value ?? trimmed
        return id.count >= 13 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) } ? id : nil
    }
    static func identity(title: String, channel: String, duration: Double?, id: String) -> TrackIdentity {
        // "Name - Topic" channels hold the plain audio release, with a clean title.
        if channel.hasSuffix(" - Topic") { return TrackIdentity(title: title, artist: String(channel.dropLast(8)), duration: duration, youtubeID: id) }
        let clean = title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*(official|video|audio|lyric|visuali[sz]er|remaster|4k|hd)[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
        for dash in [" - ", " – ", " — "] {
            if let cut = clean.range(of: dash) {
                return TrackIdentity(title: String(clean[cut.upperBound...]).trimmingCharacters(in: .whitespaces),
                                     artist: String(clean[..<cut.lowerBound]).trimmingCharacters(in: .whitespaces), duration: duration, youtubeID: id)
            }
        }
        return TrackIdentity(title: clean, artist: channel.replacingOccurrences(of: "VEVO", with: ""), duration: duration, youtubeID: id)
    }
}

public enum YouTubeError: LocalizedError, Equatable {
    case badKey, refused, noPlaylist
    public var errorDescription: String? {
        switch self {
        case .badKey: return "YouTube did not accept the API key. Check it in Settings."
        case .refused: return "YouTube refused the request. Today's quota may be used up, or the YouTube Data API is not switched on for this key."
        case .noPlaylist: return "That playlist was not found. It must be public or unlisted."
        }
    }
}
