import SwiftUI

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    var openPlayer: () -> Void
    @State private var importing = false
    @State private var query = ""

    private var shown: [Track] {
        query.isEmpty ? library.tracks : library.tracks.filter { "\($0.title) \($0.artist) \($0.album ?? "")".localizedStandardContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(shown) { track in
                    Button {
                        player.play(track, queue: shown)
                        openPlayer()
                    } label: { TrackRow(track: track) }.buttonStyle(.plain)
                }
                .onDelete { offsets in
                    let ids = offsets.map { shown[$0].id }
                    library.delete(IndexSet(library.tracks.indices.filter { ids.contains(library.tracks[$0].id) }))
                }
            }
            .overlay {
                if library.tracks.isEmpty {
                    ContentUnavailableView {
                        Label("No music yet", systemImage: "music.note")
                    } description: {
                        Text("Add songs from Files. Lyrics are found automatically, and you can attach a music video to each song.")
                    } actions: { Button("Add songs") { importing = true }.buttonStyle(.borderedProminent) }
                } else if shown.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query)
            .navigationTitle("Library")
            .toolbar { Button("Add songs", systemImage: "plus") { importing = true } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await library.importAudio(urls) }
                case .failure(let error): library.errorMessage = error.localizedDescription
                }
            }
            .alert("Library", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {} message: {
                Text(library.errorMessage ?? "")
            }
        }
    }
}

struct TrackRow: View {
    let track: Track
    var body: some View {
        HStack(spacing: 12) {
            CoverArt(track: track).frame(width: 50, height: 50).clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer()
            if track.videoFile != nil { Image(systemName: "film").foregroundStyle(.secondary).accessibilityLabel("Has a music video") }
        }.contentShape(.rect)
    }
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
