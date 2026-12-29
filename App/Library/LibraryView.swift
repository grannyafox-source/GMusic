import SwiftUI
import UniformTypeIdentifiers
import LyricsKit

struct LibraryView: View {
    enum Part: String, CaseIterable, Identifiable { case songs = "Songs", albums = "Albums", playlists = "Playlists"; var id: Self { self } }
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    var openPlayer: () -> Void
    @AppStorage("library.part") private var part = Part.songs
    @State private var importing = false
    @State private var transferring = false
    @State private var naming = false
    @State private var newName = ""
    @State private var query = ""

    private var shown: [Track] { query.isEmpty ? library.tracks : library.tracks.filter { matches("\($0.title) \($0.artist) \($0.album ?? "")") } }
    private func matches(_ text: String) -> Bool { query.isEmpty || text.localizedStandardContains(query) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Show", selection: $part) { ForEach(Part.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).padding(.horizontal).padding(.bottom, 8)
                switch part {
                case .songs: songs
                case .albums: albums
                case .playlists: playlists
                }
            }
            .searchable(text: $query)
            .navigationTitle("Library")
            .navigationDestination(for: Track.self) { SongDetailView(track: $0) }
            .navigationDestination(for: Album.self) { AlbumView(album: $0, openPlayer: openPlayer) }
            .navigationDestination(for: Playlist.self) { PlaylistView(id: $0.id, openPlayer: openPlayer) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Add", systemImage: "plus") {
                        Button("Add songs from Files", systemImage: "folder") { importing = true }
                        Button("New playlist", systemImage: "music.note.list") { naming = true }
                        Button("Transfer from another service", systemImage: "arrow.down.circle") { transferring = true }
                    }
                }
                if library.isTidying { ToolbarItem(placement: .topBarLeading) { ProgressView().accessibilityLabel("Finding album details") } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie, UTType(filenameExtension: "ec3") ?? .audio, UTType(filenameExtension: "eac3") ?? .audio], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await library.importAudio(urls) }
                case .failure(let error): library.errorMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $transferring) { TransferView() }
            .alert("New playlist", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Create") { library.addPlaylist(newName.isEmpty ? "New playlist" : newName); newName = ""; part = .playlists }
                Button("Cancel", role: .cancel) { newName = "" }
            }
            .alert("Library", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {} message: {
                Text(library.errorMessage ?? "")
            }
        }
    }

    private var songs: some View {
        List {
            if !shown.isEmpty { PlayButtons(tracks: shown, openPlayer: openPlayer) }
            ForEach(shown) { SongRow(track: $0, queue: shown, openPlayer: openPlayer) }
                .onDelete { offsets in library.delete(Set(offsets.map { shown[$0].id })) }
        }
        .listStyle(.plain)
        .overlay {
            if library.tracks.isEmpty {
                ContentUnavailableView {
                    Label("No music yet", systemImage: "music.note")
                } description: { Text("Add songs from Files, or bring your library over from another service.") } actions: {
                    Button("Add songs") { importing = true }.buttonStyle(.borderedProminent)
                    Button("Transfer a library") { transferring = true }
                }
            } else if shown.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }

    private var albums: some View {
        let list = library.albums.filter { matches("\($0.name) \($0.artist)") }
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
                ForEach(list) { album in
                    NavigationLink(value: album) {
                        VStack(alignment: .leading, spacing: 4) {
                            Color.clear.aspectRatio(1, contentMode: .fit).overlay { CoverArt(track: album.cover) }.clipShape(.rect(cornerRadius: 12))
                            Text(album.name).fontWeight(.medium).lineLimit(1)
                            Text([album.kind == .album ? nil : album.kind.rawValue, album.artist].compactMap { $0 }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.buttonStyle(.plain)
                }
            }.padding()
        }.overlay { if list.isEmpty { ContentUnavailableView("No albums", systemImage: "square.stack", description: Text("Albums and EPs appear here from your songs' album names.")) } }
    }

    private var playlists: some View {
        let list = library.playlists.filter { matches($0.name) }
        return List {
            ForEach(list) { playlist in
                NavigationLink(value: playlist) {
                    HStack(spacing: 12) {
                        if let first = library.tracks(in: playlist).first { CoverArt(track: first).frame(width: 50, height: 50).clipShape(.rect(cornerRadius: 8)) }
                        VStack(alignment: .leading) { Text(playlist.name); Text("\(playlist.trackIDs.count) songs").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }.onDelete { library.deletePlaylists(Set($0.map { list[$0].id })) }
        }
        .listStyle(.plain)
        .overlay { if list.isEmpty { ContentUnavailableView("No playlists", systemImage: "music.note.list", description: Text("Create one with the plus button, or transfer them from another service.")) } }
    }
}

struct PlayButtons: View {
    @Environment(PlaybackEngine.self) private var player
    let tracks: [Track]
    var openPlayer: () -> Void
    var body: some View {
        let ready = tracks.filter { !$0.isMissing }
        HStack {
            Button { if let first = ready.first { player.play(first, queue: ready); openPlayer() } } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
            Button { player.shuffle(ready); openPlayer() } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
        }.buttonStyle(.bordered).controlSize(.large).disabled(ready.isEmpty).listRowSeparator(.hidden)
    }
}

struct SongRow: View {
    @Environment(PlaybackEngine.self) private var player
    @Environment(LibraryStore.self) private var library
    let track: Track
    let queue: [Track]
    var number: Int?
    var openPlayer: () -> Void

    var body: some View {
        Group {
            if track.isMissing { NavigationLink(value: track) { TrackRow(track: track, number: number).opacity(0.55) } }
            else { Button { player.play(track, queue: queue); openPlayer() } label: { TrackRow(track: track, number: number) }.buttonStyle(.plain) }
        }
        .contextMenu {
            NavigationLink(value: track) { Label("About this song", systemImage: "info.circle") }
            Menu("Add to playlist", systemImage: "text.badge.plus") {
                ForEach(library.playlists) { list in Button(list.name) { library.add([track.id], to: list.id) } }
                Button("New playlist") { library.addPlaylist(track.album ?? track.title, [track.id]) }
            }
        }
    }
}

struct TrackRow: View {
    let track: Track
    var number: Int?
    var body: some View {
        HStack(spacing: 12) {
            if let number { Text("\(number)").foregroundStyle(.secondary).frame(width: 28).monospacedDigit() }
            else { CoverArt(track: track).frame(width: 50, height: 50).clipShape(.rect(cornerRadius: 8)) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) { Text(track.title); if track.isExplicit == true { ExplicitTag() } }
                Text(track.isMissing ? "\(track.artist), no file yet" : track.artist).font(.subheadline).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer()
            SoundBadge(track: track)
            if track.videoFile != nil { Image(systemName: "film").foregroundStyle(.secondary).accessibilityLabel("Has a music video") }
        }.contentShape(.rect)
    }
}

/// Names special sound: real Dolby files, and Apple Music songs that come in Atmos.
struct SoundBadge: View {
    let track: Track
    var body: some View {
        let text = track.sound == .atmos ? "Dolby Atmos" : track.sound == .dolby ? "Dolby" : track.isRemastered == true ? "Remaster" : nil
        if let text { Text(text).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: .capsule).fixedSize() }
    }
}

struct ExplicitTag: View {
    var body: some View { Text("E").font(.caption2.bold()).padding(.horizontal, 4).padding(.vertical, 1).background(.quaternary, in: .rect(cornerRadius: 3)).accessibilityLabel("Explicit") }
}

struct CoverArt: View {
    let track: Track
    var body: some View {
        if let url = MediaFolder.file(track.coverFile), let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().scaledToFill()
        } else if let url = track.artworkURL {
            AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.3) }
        } else {
            ZStack { Rectangle().fill(Color.orange.gradient); Image(systemName: "music.note").foregroundStyle(.white) }
        }
    }
}
