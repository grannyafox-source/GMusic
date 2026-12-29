import MusicKit
import SwiftUI

/// Shown inside SearchView. Search and playback through Apple's own MusicKit. Needs the MusicKit service switched on for the App ID.
struct AppleMusicView: View {
    @Environment(PlaybackEngine.self) private var player
    var openPlayer: () -> Void
    @State private var status = MusicAuthorization.currentStatus
    @State private var query = ""
    @State private var songs: [Song] = []
    @State private var problem: String?
    @State private var searching = false

    var body: some View {
        Group {
            Group {
                if status == .authorized {
                    List(songs) { song in
                        Button { play(song) } label: { TrackRow(track: makeTrack(song)) }.buttonStyle(.plain)
                    }
                    .overlay {
                        if searching { ProgressView() }
                        else if let problem { ContentUnavailableView("Search failed", systemImage: "wifi.exclamationmark", description: Text(problem)) }
                        else if songs.isEmpty {
                            if query.isEmpty { ContentUnavailableView("Search Apple Music", systemImage: "magnifyingglass") }
                            else { ContentUnavailableView.search(text: query) }
                        }
                    }
                    .searchable(text: $query)
                    .task(id: query) { await search() }
                } else {
                    ContentUnavailableView {
                        Label("Connect Apple Music", systemImage: "music.note.list")
                    } description: { Text("Search and play the catalog with your own subscription.") } actions: {
                        Button("Connect") { Task { status = await MusicAuthorization.request() } }.buttonStyle(.borderedProminent)
                        if status == .denied { Text("Access is off. Turn it on for GMusic in the Settings app.").font(.caption) }
                    }
                }
            }
        }
    }

    private func search() async {
        problem = nil
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { songs = []; return }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            var request = MusicCatalogSearchRequest(term: term, types: [Song.self])
            request.limit = 25
            let response = try await request.response()
            if !Task.isCancelled { songs = Array(response.songs) }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func makeTrack(_ song: Song) -> Track {
        // A stable id per catalog song keeps imported lyrics attached to it.
        var track = Track(title: song.title, artist: song.artistName, album: song.albumTitle, duration: song.duration, isrc: song.isrc,
              origin: .appleMusic, catalogID: song.id.rawValue, artworkURL: song.artwork?.url(width: 600, height: 600))
        if song.audioVariants?.contains(.dolbyAtmos) == true { track.sound = .atmos }
        return track
    }

    private func play(_ song: Song) {
        ApplicationMusicPlayer.shared.queue = [song]
        let track = makeTrack(song)
        player.play(track, queue: [track])
        openPlayer()
    }
}
