import SwiftUI
import LyricsKit

struct SearchView: View {
    enum Service: String, CaseIterable, Identifiable { case youtube = "YouTube", apple = "Apple Music"; var id: Self { self } }
    var openPlayer: () -> Void
    @AppStorage("search.service") private var service = Service.youtube

    var body: some View {
        NavigationStack {
            Group {
                switch service {
                case .youtube: YouTubeSearchView()
                case .apple: AppleMusicView(openPlayer: openPlayer)
                }
            }
            .navigationTitle("Search")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Picker("Service", selection: $service) { ForEach(Service.allCases) { Text($0.rawValue).tag($0) } }
                }
            }
        }
    }
}

struct YouTubeSearchView: View {
    struct SavedPlaylist: Codable, Identifiable, Hashable { var id: String; var title: String }

    @State private var query = ""
    @State private var results: [YouTubeVideo] = []
    @State private var problem: String?
    @State private var isBusy = false
    @State private var hasKey = Secrets.youtube.value != nil
    @State private var playing: YouTubeQueue?
    @State private var playlists: [SavedPlaylist] = Self.load()
    @State private var addsPlaylist = false
    @State private var link = ""

    var body: some View {
        Group {
            if !hasKey {
                ContentUnavailableView("Add a YouTube key", systemImage: "key",
                                       description: Text("Search uses YouTube's official Data API. Create a free key at console.cloud.google.com, then paste it in Settings under API keys."))
            } else {
                List {
                    if results.isEmpty {
                        Section("Playlists") {
                            ForEach(playlists) { playlist in Button(playlist.title) { Task { await open(playlist.id) } } }
                                .onDelete { playlists.remove(atOffsets: $0); save() }
                            Button("Add a playlist link", systemImage: "plus") { addsPlaylist = true }
                        }
                    }
                    ForEach(results) { video in
                        Button { playing = YouTubeQueue(videos: results, start: video) } label: { VideoRow(video: video) }.buttonStyle(.plain)
                    }
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                .overlay { if isBusy { ProgressView() } }
                .searchable(text: $query, prompt: "Songs and videos")
                // Searches cost quota, so they run when Search is tapped and not on every letter.
                .onSubmit(of: .search) { Task { await search() } }
                .onChange(of: query) { if query.isEmpty { results = []; problem = nil } }
            }
        }
        .onAppear { hasKey = Secrets.youtube.value != nil }
        .fullScreenCover(item: $playing) { YouTubePlayerScreen(queue: $0) }
        .alert("Add a playlist", isPresented: $addsPlaylist) {
            TextField("YouTube or YouTube Music link", text: $link)
            Button("Add") { let text = link; link = ""; Task { await add(text) } }
            Button("Cancel", role: .cancel) { link = "" }
        } message: { Text("It must be public or unlisted.") }
    }

    private func work(_ job: (YouTubeData) async throws -> Void) async {
        guard let key = Secrets.youtube.value else { hasKey = false; return }
        isBusy = true; problem = nil
        do { try await job(YouTubeData(key: key)) } catch { problem = error.localizedDescription }
        isBusy = false
    }
    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        await work { results = try await $0.search(text); if results.isEmpty { problem = "Nothing found." } }
    }
    private func open(_ id: String) async {
        await work { let videos = try await $0.playlist(id).videos; if let first = videos.first { playing = YouTubeQueue(videos: videos, start: first) } else { problem = "That playlist is empty." } }
    }
    private func add(_ text: String) async {
        guard let id = YouTubeData.playlistID(from: text) else { problem = "That is not a playlist link."; return }
        await work { let found = try await $0.playlist(id); playlists.removeAll { $0.id == id }; playlists.append(SavedPlaylist(id: id, title: found.title)); save() }
    }
    private static func load() -> [SavedPlaylist] {
        UserDefaults.standard.data(forKey: "youtube.playlists").flatMap { try? JSONDecoder().decode([SavedPlaylist].self, from: $0) } ?? []
    }
    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(playlists), forKey: "youtube.playlists") }
}

struct VideoRow: View {
    let video: YouTubeVideo
    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: video.thumbnail) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.3) }
                .frame(width: 96, height: 54).clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(video.title).lineLimit(2)
                Text(video.channel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.contentShape(.rect)
    }
}
