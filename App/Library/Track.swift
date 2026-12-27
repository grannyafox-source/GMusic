import Foundation
import LyricsKit

struct Track: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var artist: String
    var album: String?
    var duration: Double?
    var isrc: String?
    var origin: AudioOrigin = .localFile
    /// File names inside the app's Media folder.
    var audioFile: String?
    var videoFile: String?
    var loopFile: String?
    var coverFile: String?
    /// Apple Music only.
    var catalogID: String?
    var artworkURL: URL?
    /// YouTube only.
    var youtubeID: String?

    var identity: TrackIdentity { TrackIdentity(title: title, artist: artist, album: album, duration: duration, isrc: isrc, youtubeID: youtubeID) }
}

enum MediaFolder {
    static let url: URL = {
        let folder = URL.documentsDirectory.appending(path: "Media", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
    static func file(_ name: String?) -> URL? { name.map { url.appending(path: $0) } }

    /// Copies a file picked in the Files app and returns its new name.
    static func adopt(_ source: URL) throws -> String {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let name = "\(UUID().uuidString).\(source.pathExtension.lowercased())"
        try FileManager.default.copyItem(at: source, to: url.appending(path: name))
        return name
    }
}
