import SwiftUI
import UniformTypeIdentifiers
import LyricsKit

/// A folder with everything: songs, videos, artwork, lyrics and playlists. It opens in the Files app like any other folder.
struct MusicPackage: FileDocument {
    struct Contents: Codable { var version = 1; var tracks: [Track]; var playlists: [Playlist] }
    static let readableContentTypes: [UTType] = [.folder]
    var contents: Contents

    init(tracks: [Track], playlists: [Playlist]) { contents = Contents(tracks: tracks, playlists: playlists) }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) } // Packages are opened by `open`.

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        var media: [String: FileWrapper] = [:], lyrics: [String: FileWrapper] = [:]
        for track in contents.tracks {
            for name in [track.audioFile, track.videoFile, track.loopFile, track.coverFile].compactMap({ $0 }) { if let url = MediaFolder.file(name) { media[name] = try? FileWrapper(url: url) } }
            let words = LyricsController.file(track.lyricsKey)
            if FileManager.default.fileExists(atPath: words.path) { lyrics[words.lastPathComponent] = try? FileWrapper(url: words) }
        }
        return FileWrapper(directoryWithFileWrappers: [
            "gmusic.json": FileWrapper(regularFileWithContents: try JSONEncoder().encode(contents)),
            "Media": FileWrapper(directoryWithFileWrappers: media), "Lyrics": FileWrapper(directoryWithFileWrappers: lyrics),
        ])
    }

    static func open(_ folder: URL) throws -> Contents {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let contents = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: folder.appending(path: "gmusic.json")))
        func copy(_ name: String?, from part: String, to target: URL) {
            // Names come from the package, so anything that is not a plain file name is ignored.
            guard let name, !name.contains("/"), !name.hasPrefix("."), !FileManager.default.fileExists(atPath: target.path) else { return }
            try? FileManager.default.copyItem(at: folder.appending(path: part).appending(path: name), to: target)
        }
        for track in contents.tracks {
            for name in [track.audioFile, track.videoFile, track.loopFile, track.coverFile] { if let name { copy(name, from: "Media", to: MediaFolder.url.appending(path: name)) } }
            let words = LyricsController.file(track.lyricsKey)
            copy(words.lastPathComponent, from: "Lyrics", to: words)
        }
        return contents
    }
}
