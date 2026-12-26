import Foundation

public struct TrackIdentity: Codable, Hashable, Sendable {
    public var title: String
    public var artist: String
    public var album: String?
    public var duration: Double?
    public var isrc: String?
    public var youtubeID: String?
    public init(title: String, artist: String, album: String? = nil, duration: Double? = nil, isrc: String? = nil, youtubeID: String? = nil) {
        self.title = title; self.artist = artist; self.album = album
        self.duration = duration; self.isrc = isrc; self.youtubeID = youtubeID
    }
}

/// Decides whether a result belongs to the song that is playing. A matching title alone is never enough.
public enum TrackMatcher {
    public static let threshold = 0.75
    private static let versions = ["live", "remix", "acoustic", "instrumental", "karaoke", "sped up", "slowed", "nightcore", "demo", "cover"]

    /// 0 means "different recording"; 1 means certain.
    public static func score(_ wanted: TrackIdentity, _ found: TrackIdentity) -> Double {
        if let a = wanted.duration, let b = found.duration, abs(a - b) > 4 { return 0 }
        if let a = wanted.isrc, let b = found.isrc, !a.isEmpty, a.uppercased() == b.uppercased() { return 1 }
        guard version(wanted.title) == version(found.title) else { return 0 }
        let title = overlap(tokens(core(wanted.title)), tokens(core(found.title)))
        let artist = containment(tokens(wanted.artist), tokens(found.artist))
        guard title >= 0.6, artist >= 0.5 else { return 0 }
        var score = 0.5 * title + 0.35 * artist
        if let a = wanted.duration, let b = found.duration { score += 0.15 * max(0, 1 - abs(a - b) / 4) } else { score += 0.05 }
        return score
    }

    static func version(_ title: String) -> Set<String> {
        // Only bracketed or dashed suffixes count, so "Live Forever" is not a live version.
        guard let cut = title.firstIndex(where: { "([-–".contains($0) }) else { return [] }
        let tail = " " + tokens(String(title[cut...])).joined(separator: " ") + " "
        return Set(versions.filter { tail.contains(" \($0) ") })
    }
    static func core(_ title: String) -> String {
        title.replacingOccurrences(of: #"\s*[\(\[].*?[\)\]]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+[-–]\s+.*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+(feat\.?|ft\.?)\s.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
    static func tokens(_ text: String) -> [String] {
        let all = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let useful = all.filter { !["feat", "ft", "and", "the"].contains($0) }
        return useful.isEmpty ? all : useful
    }
    private static func overlap(_ a: [String], _ b: [String]) -> Double {
        let x = Set(a), y = Set(b)
        return x.isEmpty && y.isEmpty ? 1 : Double(x.intersection(y).count) / Double(max(1, x.union(y).count))
    }
    /// Services list guests differently, so one artist list may sit inside the other.
    private static func containment(_ a: [String], _ b: [String]) -> Double {
        let x = Set(a), y = Set(b)
        return Double(x.intersection(y).count) / Double(max(1, min(x.count, y.count)))
    }
}
