import AVFoundation
import Observation
import LyricsKit

struct Playlist: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var trackIDs: [UUID] = []
    var note: String?
}

struct Album: Identifiable, Hashable {
    var id: String
    var name: String
    var kind: AlbumKind
    var artist: String
    var tracks: [Track]
    var cover: Track { tracks.first { $0.coverFile != nil } ?? tracks.first { $0.artworkURL != nil } ?? tracks[0] }
    var year: String? { tracks.compactMap(\.year).first }
}

@MainActor @Observable
final class LibraryStore {
    private(set) var tracks: [Track] = []
    private(set) var playlists: [Playlist] = []
    var errorMessage: String?
    private(set) var isTidying = false
    private let index = URL.documentsDirectory.appending(path: "library.json")
    private let lists = URL.documentsDirectory.appending(path: "playlists.json")

    init() {
        tracks = read(index) ?? []
        playlists = read(lists) ?? []
        Task { await checkSound() }
    }

    /// Looks for Dolby sound in songs added before this version.
    private func checkSound() async {
        for track in tracks where track.sound == nil {
            guard let url = MediaFolder.file(track.audioFile) else { continue }
            let kind = await AtmosDeck.kind(of: url)
            if let i = tracks.firstIndex(where: { $0.id == track.id }) { tracks[i].sound = kind }
        }
        save()
    }
    private func read<T: Decodable>(_ file: URL) -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch {
            // Set the file aside, so that the next save cannot overwrite it.
            let aside = URL.documentsDirectory.appending(path: "unreadable-\(Int(Date.now.timeIntervalSince1970))-\(file.lastPathComponent)")
            try? FileManager.default.moveItem(at: file, to: aside)
            errorMessage = "The library file could not be read. It was kept as \(aside.lastPathComponent)."
            return nil
        }
    }

    // MARK: Songs

    func track(_ id: UUID) -> Track? { tracks.first { $0.id == id } }

    func importAudio(_ urls: [URL]) async {
        var added: [UUID] = []
        for url in urls {
            do {
                let name = try MediaFolder.adopt(url)
                var new = await Self.describe(name, fallback: url.deletingPathExtension().lastPathComponent)
                try await Self.splitVideo(&new)
                // A file for a song that was transferred earlier fills that song in, so playlists stay whole.
                if let i = tracks.firstIndex(where: { $0.isMissing && TrackMatcher.score($0.identity, new.identity) >= TrackMatcher.threshold }) {
                    tracks[i].audioFile = new.audioFile; tracks[i].sound = new.sound; tracks[i].videoFile = tracks[i].videoFile ?? new.videoFile; tracks[i].duration = new.duration; tracks[i].coverFile = new.coverFile ?? tracks[i].coverFile
                    added.append(tracks[i].id)
                } else { tracks.append(new); added.append(new.id) }
                save()
            } catch { errorMessage = "\(url.lastPathComponent) could not be added. \(error.localizedDescription)" }
        }
        await tidy(added)
    }

    /// Fills in the explicit tag, album, track number and artwork from Apple's public store search. What the file says is kept.
    func tidy(_ ids: [UUID]) async {
        isTidying = true
        defer { isTidying = false }
        for id in ids {
            guard let track = track(id), track.storeID == nil, let song = try? await Catalog.match(track.identity) else { continue }
            guard let i = tracks.firstIndex(where: { $0.id == id }) else { continue }
            tracks[i].storeID = song.trackId; tracks[i].albumID = song.collectionId; tracks[i].isExplicit = song.isExplicit
            tracks[i].album = tracks[i].album ?? song.collectionName
            tracks[i].albumArtist = song.collectionArtistName ?? song.artistName
            tracks[i].trackNumber = tracks[i].trackNumber ?? song.trackNumber; tracks[i].discNumber = song.discNumber
            tracks[i].genre = song.primaryGenreName; tracks[i].releaseDate = song.releaseDate
            if tracks[i].coverFile == nil { tracks[i].artworkURL = song.artwork }
            save()
            // The store allows about 20 searches a minute.
            if ids.count > 15 { try? await Task.sleep(for: .seconds(3)) }
        }
    }

    enum Attachment { case video, loop, audio }
    @discardableResult
    func attach(_ url: URL, as kind: Attachment, to id: Track.ID) -> Track? {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return nil }
        do {
            let name = try MediaFolder.adopt(url)
            let old: String?
            switch kind {
            case .video: old = tracks[i].videoFile; tracks[i].videoFile = name
            case .loop: old = tracks[i].loopFile; tracks[i].loopFile = name
            case .audio: remove(tracks[i].otherAudio); tracks[i].otherAudio = nil; tracks[i].isRemastered = nil
                old = tracks[i].audioFile; tracks[i].audioFile = name; tracks[i].duration = nil; tracks[i].sound = nil
                Task { await checkSound() }
            }
            // A video can be both the picture and the sound of a song.
            if let old, !tracks[i].files.contains(old) { remove(old) }
            save()
            return tracks[i]
        } catch { errorMessage = "That file could not be added. \(error.localizedDescription)"; return nil }
    }

    /// Keeps the original next to the new version.
    func addRemaster(_ url: URL, to id: Track.ID) -> Track? {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return nil }
        do {
            let name = try MediaFolder.adopt(url)
            if tracks[i].isRemastered == true { remove(tracks[i].audioFile) } else { remove(tracks[i].otherAudio); tracks[i].otherAudio = tracks[i].audioFile }
            tracks[i].audioFile = name; tracks[i].isRemastered = true; save()
            return tracks[i]
        } catch { errorMessage = "The remaster could not be saved. \(error.localizedDescription)"; return nil }
    }
    /// Switches between the original and the remaster.
    func swapVersions(_ id: Track.ID) -> Track? {
        guard let i = tracks.firstIndex(where: { $0.id == id }), let other = tracks[i].otherAudio else { return nil }
        tracks[i].otherAudio = tracks[i].audioFile; tracks[i].audioFile = other; tracks[i].isRemastered = !(tracks[i].isRemastered ?? false); save()
        return tracks[i]
    }
    func removeRemaster(_ id: Track.ID) -> Track? {
        guard let i = tracks.firstIndex(where: { $0.id == id }), let other = tracks[i].otherAudio else { return nil }
        let made = tracks[i].isRemastered == true ? tracks[i].audioFile : other
        if tracks[i].isRemastered == true { tracks[i].audioFile = other }
        tracks[i].otherAudio = nil; tracks[i].isRemastered = nil; remove(made); save()
        return tracks[i]
    }

    func delete(_ ids: Set<UUID>) {
        for track in tracks where ids.contains(track.id) {
            track.files.forEach(remove)
            LyricsController.forget(track.lyricsKey)
        }
        tracks.removeAll { ids.contains($0.id) }
        for i in playlists.indices { playlists[i].trackIDs.removeAll { ids.contains($0) } }
        save()
    }

    // MARK: Albums and playlists

    var albums: [Album] {
        let groups = Dictionary(grouping: tracks.filter { $0.album != nil }) { track in
            "\(AlbumKind.split(track.album!).name.lowercased())|\((track.albumArtist ?? track.artist).lowercased())"
        }
        return groups.map { key, songs in
            let sorted = songs.sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 999, $0.title) < ($1.discNumber ?? 1, $1.trackNumber ?? 999, $1.title) }
            let names = songs.compactMap(\.album).map(AlbumKind.split)
            return Album(id: key, name: names[0].name, kind: names.first { $0.kind != .album }?.kind ?? .album, artist: sorted[0].albumArtist ?? sorted[0].artist, tracks: sorted)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func tracks(in playlist: Playlist) -> [Track] {
        let all = Dictionary(tracks.map { ($0.id, $0) }) { a, _ in a }
        return playlist.trackIDs.compactMap { all[$0] }
    }
    @discardableResult func addPlaylist(_ name: String, _ ids: [UUID] = []) -> Playlist {
        let new = Playlist(name: name, trackIDs: ids)
        playlists.append(new); save()
        return new
    }
    func update(_ playlist: Playlist) { if let i = playlists.firstIndex(where: { $0.id == playlist.id }) { playlists[i] = playlist; save() } }
    func add(_ ids: [UUID], to playlist: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist }) else { return }
        playlists[i].trackIDs += ids.filter { !playlists[i].trackIDs.contains($0) }; save()
    }
    func deletePlaylists(_ ids: Set<UUID>) { playlists.removeAll { ids.contains($0.id) }; save() }

    // MARK: Transfers and packages

    struct TransferReport: Identifiable { let id = UUID(); var lists = 0, matched = 0, waiting = 0; var newIDs: [UUID] = [] }

    /// Songs already here are reused. The others are saved as entries that wait for a file.
    func bring(_ incoming: [TransferList]) -> TransferReport {
        var report = TransferReport()
        // Looking up by title first keeps large libraries quick.
        var byTitle = Dictionary(grouping: tracks.indices) { TrackMatcherKey.of(tracks[$0].title) }
        for list in incoming {
            var ids: [UUID] = []
            for song in list.tracks {
                let near = byTitle[TrackMatcherKey.of(song.title)] ?? []
                if let i = near.first(where: { TrackMatcher.score(song, tracks[$0].identity) >= TrackMatcher.threshold }) {
                    if !ids.contains(tracks[i].id) { ids.append(tracks[i].id) }
                    if tracks[i].isMissing { if !report.newIDs.contains(tracks[i].id) { report.waiting += 1 } } else { report.matched += 1 }
                } else {
                    let new = Track(title: song.title, artist: song.artist, album: song.album, duration: song.duration, isrc: song.isrc)
                    tracks.append(new); ids.append(new.id); report.newIDs.append(new.id); report.waiting += 1
                    byTitle[TrackMatcherKey.of(song.title), default: []].append(tracks.count - 1)
                }
            }
            playlists.append(Playlist(name: list.name, trackIDs: ids)); report.lists += 1
        }
        save()
        return report
    }
    /// Adds the contents of a GMusic package. Songs with the same id are left as they are.
    func merge(_ package: MusicPackage.Contents) {
        let known = Set(tracks.map(\.id))
        tracks += package.tracks.filter { !known.contains($0.id) }
        for list in package.playlists { if let i = playlists.firstIndex(where: { $0.id == list.id }) { playlists[i] = list } else { playlists.append(list) } }
        save()
    }

    private func remove(_ name: String?) { if let url = MediaFolder.file(name) { try? FileManager.default.removeItem(at: url) } }
    private func save() {
        do {
            try JSONEncoder().encode(tracks).write(to: index, options: .atomic)
            try JSONEncoder().encode(playlists).write(to: lists, options: .atomic)
        } catch { errorMessage = "The library could not be saved. \(error.localizedDescription)" }
    }

    /// A music video added as a song keeps its picture as the video and gets its sound as a separate file.
    private static func splitVideo(_ track: inout Track) async throws {
        guard let name = track.audioFile, let url = MediaFolder.file(name) else { return }
        track.sound = await AtmosDeck.kind(of: url)
        let asset = AVURLAsset(url: url)
        guard let picture = try? await asset.loadTracks(withMediaType: .video), !picture.isEmpty, ["mp4", "mov", "m4v"].contains(url.pathExtension) else { return }
        guard let sounds = try? await asset.loadTracks(withMediaType: .audio), !sounds.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "This video has no sound. Add it to a song from the player's menu instead."])
        }
        track.videoFile = name
        // Dolby sound is played straight from the video, since copying it out can lose the Atmos description.
        if track.sound != .standard { return }
        let sound = "\(UUID().uuidString).m4a", target = MediaFolder.url.appending(path: sound)
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] {
            guard let export = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            if preset == AVAssetExportPresetPassthrough {
                // Only the sound track is copied.
                let only = AVMutableComposition()
                guard let source = sounds.first, let length = try? await asset.load(.duration), let line = only.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try? line.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: .zero)
                guard let copy = AVAssetExportSession(asset: only, presetName: preset) else { continue }
                if (try? await copy.export(to: target, as: .m4a)) != nil, (try? AVAudioFile(forReading: target)) != nil { track.audioFile = sound; return }
            } else if (try? await export.export(to: target, as: .m4a)) != nil { track.audioFile = sound; return }
            try? FileManager.default.removeItem(at: target)
        }
        throw CocoaError(.fileReadCorruptFile)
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
        if track.artist == "Unknown artist", let cut = fallback.range(of: " - ") {
            track.artist = String(fallback[..<cut.lowerBound]); if track.title == fallback { track.title = String(fallback[cut.upperBound...]) }
        }
        return track
    }
}

enum TrackMatcherKey {
    /// The first word of a title, without brackets or accents: enough to narrow a search.
    static func of(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.first { $0 != "the" }.map(String.init) ?? ""
    }
}
