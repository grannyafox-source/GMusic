import AVFoundation
import Observation

@MainActor @Observable
final class LibraryStore {
    private(set) var tracks: [Track] = []
    var errorMessage: String?
    private let index = URL.documentsDirectory.appending(path: "library.json")

    init() {
        guard let data = try? Data(contentsOf: index) else { return }
        do { tracks = try JSONDecoder().decode([Track].self, from: data) }
        catch {
            // Set the file aside, so that the next save cannot overwrite it.
            let aside = URL.documentsDirectory.appending(path: "library-unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: index, to: aside)
            errorMessage = "The library file could not be read. It was kept as \(aside.lastPathComponent)."
        }
    }

    func importAudio(_ urls: [URL]) async {
        for url in urls {
            do {
                let name = try MediaFolder.adopt(url)
                tracks.append(await Self.describe(name, fallback: url.deletingPathExtension().lastPathComponent))
                save()
            } catch { errorMessage = "\(url.lastPathComponent) could not be added. \(error.localizedDescription)" }
        }
    }

    enum Attachment { case video, loop }
    @discardableResult
    func attach(_ url: URL, as kind: Attachment, to id: Track.ID) -> Track? {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return nil }
        do {
            let name = try MediaFolder.adopt(url)
            let old = kind == .video ? tracks[i].videoFile : tracks[i].loopFile
            if kind == .video { tracks[i].videoFile = name } else { tracks[i].loopFile = name }
            remove(old); save()
            return tracks[i]
        } catch { errorMessage = "That video could not be added. \(error.localizedDescription)"; return nil }
    }

    func delete(_ offsets: IndexSet) {
        for i in offsets { [tracks[i].audioFile, tracks[i].videoFile, tracks[i].loopFile, tracks[i].coverFile].forEach(remove) }
        for i in offsets.sorted(by: >) { tracks.remove(at: i) }
        save()
    }

    private func remove(_ name: String?) { if let url = MediaFolder.file(name) { try? FileManager.default.removeItem(at: url) } }
    private func save() {
        do { try JSONEncoder().encode(tracks).write(to: index, options: .atomic) }
        catch { errorMessage = "The library could not be saved. \(error.localizedDescription)" }
    }

    private static func describe(_ name: String, fallback: String) async -> Track {
        let asset = AVURLAsset(url: MediaFolder.url.appending(path: name))
        var track = Track(title: fallback, artist: "Unknown artist", audioFile: name)
        track.duration = try? await asset.load(.duration).seconds
        let items = (try? await asset.load(.commonMetadata)) ?? []
        for item in items {
            switch item.commonKey {
            case .commonKeyTitle?: if let text = try? await item.load(.stringValue) { track.title = text }
            case .commonKeyArtist?: if let text = try? await item.load(.stringValue) { track.artist = text }
            case .commonKeyAlbumName?: track.album = try? await item.load(.stringValue)
            case .commonKeyArtwork?:
                if let data = try? await item.load(.dataValue) {
                    let cover = "\(UUID().uuidString).img"
                    if (try? data.write(to: MediaFolder.url.appending(path: cover))) != nil { track.coverFile = cover }
                }
            default: break
            }
        }
        return track
    }
}
