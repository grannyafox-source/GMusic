import SwiftUI
import LyricsKit

struct AlbumView: View {
    @Environment(LibraryStore.self) private var library
    let album: Album
    var openPlayer: () -> Void
    @State private var full: [CatalogSong] = []

    private var missing: [CatalogSong] { full.filter { song in !album.tracks.contains { $0.storeID == song.trackId || TrackMatcher.score($0.identity, song.identity) >= TrackMatcher.threshold } } }

    var body: some View {
        List {
            VStack(spacing: 8) {
                CoverArt(track: album.cover).frame(width: 230, height: 230).clipShape(.rect(cornerRadius: 16)).shadow(radius: 14, y: 8)
                Text(album.name).font(.title2.bold()).multilineTextAlignment(.center)
                Text(album.artist).foregroundStyle(.secondary)
                Text([album.kind.rawValue, album.tracks.compactMap(\.genre).first, album.year].compactMap { $0 }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).listRowSeparator(.hidden)
            PlayButtons(tracks: album.tracks, openPlayer: openPlayer)
            Section { ForEach(Array(album.tracks.enumerated()), id: \.element.id) { i, track in SongRow(track: track, queue: album.tracks, number: track.trackNumber ?? i + 1, openPlayer: openPlayer) } }
            if !missing.isEmpty {
                Section("Not in your library") {
                    ForEach(missing) { song in
                        HStack(spacing: 12) {
                            Text("\(song.trackNumber ?? 0)").frame(width: 28).monospacedDigit()
                            Text(song.trackName).lineLimit(1); if song.isExplicit { ExplicitTag() }
                        }.foregroundStyle(.secondary)
                    }
                }
            }
            Section { CollectionTools(name: album.name, tracks: album.tracks) }
        }
        .listStyle(.plain).navigationBarTitleDisplayMode(.inline)
        .task { if let id = album.tracks.compactMap(\.albumID).first { full = (try? await Catalog.album(id)) ?? [] } }
    }
}

struct PlaylistView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    var openPlayer: () -> Void
    @State private var adding = false
    @State private var name = ""
    @State private var renaming = false

    var body: some View {
        if let playlist = library.playlists.first(where: { $0.id == id }) {
            let tracks = library.tracks(in: playlist)
            List {
                PlayButtons(tracks: tracks, openPlayer: openPlayer)
                let waiting = tracks.filter(\.isMissing).count
                if waiting > 0 { Text("\(waiting) of \(tracks.count) songs have no file yet. Add their files to your library and they are filled in by themselves.").font(.footnote).foregroundStyle(.secondary) }
                Section {
                    ForEach(tracks) { SongRow(track: $0, queue: tracks, openPlayer: openPlayer) }
                        .onDelete { offsets in var new = playlist; let gone = Set(offsets.map { tracks[$0].id }); new.trackIDs.removeAll { gone.contains($0) }; library.update(new) }
                        .onMove { from, to in var new = playlist; new.trackIDs = tracks.map(\.id); new.trackIDs.move(fromOffsets: from, toOffset: to); library.update(new) }
                }
                Section { CollectionTools(name: playlist.name, tracks: tracks, playlist: playlist) }
            }
            .listStyle(.plain).navigationTitle(playlist.name)
            .toolbar {
                EditButton()
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Add songs", systemImage: "plus") { adding = true }
                    Button("Rename", systemImage: "pencil") { name = playlist.name; renaming = true }
                }
            }
            .sheet(isPresented: $adding) { SongPicker(playlist: id) }
            .alert("Rename playlist", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Save") { var new = playlist; if !name.isEmpty { new.name = name }; library.update(new) }
                Button("Cancel", role: .cancel) {}
            }
        } else { ContentUnavailableView("Playlist deleted", systemImage: "music.note.list") }
    }
}

private struct SongPicker: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    let playlist: UUID
    @State private var picked: Set<UUID> = []
    @State private var query = ""
    var body: some View {
        NavigationStack {
            List(library.tracks.filter { query.isEmpty || "\($0.title) \($0.artist)".localizedStandardContains(query) }, selection: $picked) { TrackRow(track: $0) }
                .environment(\.editMode, .constant(.active)).searchable(text: $query)
                .navigationTitle("Add songs").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Add") { library.add(library.tracks.map(\.id).filter(picked.contains), to: playlist); dismiss() }.disabled(picked.isEmpty) }
                }
        }
    }
}

/// AI lyrics for every song, and saving the whole collection as one package.
struct CollectionTools: View {
    @Environment(LyricsAI.self) private var ai
    @Environment(LyricsController.self) private var lyrics
    let name: String
    let tracks: [Track]
    var playlist: Playlist?
    @State private var package: MusicPackage?
    @State private var saving = false
    @State private var saved: String?

    var body: some View {
        if let batch = ai.batch {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(batch.done), total: Double(max(1, batch.total))) { Text(batch.isFinished ? "AI lyrics finished" : "AI lyrics: \(batch.current)") }
                Text(batch.summary).font(.caption).foregroundStyle(.secondary)
                Button(batch.isFinished ? "Clear" : "Stop", role: batch.isFinished ? nil : .destructive) { ai.endBatch() }
            }
        } else {
            Button("AI lyrics for all songs", systemImage: "sparkles") { ai.startBatch(tracks, lyrics: lyrics) }.disabled(!tracks.contains { $0.audioFile != nil } || ai.isWorking)
        }
        if let download = lyrics.download {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(download.done), total: Double(max(1, download.total))) { Text(download.isFinished ? "Lyrics saved on this iPhone" : "Saving lyrics, \(download.done) of \(download.total)") }
                if download.missing > 0 { Text("\(download.missing) songs had no lyrics in any source.").font(.caption).foregroundStyle(.secondary) }
                Button(download.isFinished ? "Clear" : "Stop") { lyrics.stopDownload() }
            }
        } else {
            Button("Save lyrics for offline", systemImage: "arrow.down.doc") { lyrics.downloadAll(tracks) }
        }
        Button("Save as a package", systemImage: "shippingbox") { package = MusicPackage(tracks: tracks, playlists: playlist.map { [$0] } ?? [Playlist(name: name, trackIDs: tracks.map(\.id))]); saving = true }
            .fileExporter(isPresented: $saving, document: package, contentType: .folder, defaultFilename: name) { result in
                if case .failure(let error) = result { saved = error.localizedDescription } else { saved = "Saved with its songs, videos, artwork and lyrics." }
                package = nil
            }
        if let saved { Text(saved).font(.caption).foregroundStyle(.secondary) }
    }
}
