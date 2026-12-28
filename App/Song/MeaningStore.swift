import Foundation
import LyricsKit

/// Genius notes, fetched once per song and kept on the phone.
actor MeaningStore {
    static let shared = MeaningStore()
    private let folder: URL = {
        let url = URL.cachesDirectory.appending(path: "Meanings", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    func meaning(for track: Track) async -> SongMeaning? {
        let file = folder.appending(path: track.lyricsKey + ".json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(SongMeaning.self, from: data) { return saved }
        guard let token = Secrets.genius.value, let found = try? await Genius(token: token).meaning(of: track.identity) else { return nil }
        try? JSONEncoder().encode(found).write(to: file)
        return found
    }
}
