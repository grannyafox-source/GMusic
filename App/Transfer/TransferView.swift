import SwiftUI
import UniformTypeIdentifiers
import LyricsKit

struct TransferView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var spotify = SpotifyLibrary()
    @State private var clientID = ""
    @State private var hasClient = Secrets.spotify.value != nil
    @State private var link = ""
    @State private var status: String?
    @State private var problem: String?
    @State private var report: LibraryStore.TransferReport?
    @State private var picking = false
    @State private var opensPackage = false

    var body: some View {
        NavigationStack {
            Form {
                if let status { Section { HStack { ProgressView(); Text(status) } } }
                if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) } }
                if let report {
                    Section("Done") {
                        Text("\(report.lists) playlists added. \(report.matched) songs were already here, and \(report.waiting) are waiting for a file.")
                        Text("Add the audio files later and the songs fill themselves in.").foregroundStyle(.secondary)
                    }
                }
                Section {
                    if hasClient {
                        Button("Sign in and transfer") { run { try await spotify.read(clientID: Secrets.spotify.value ?? "") { status = $0 } } }
                        Button("Remove client ID", role: .destructive) { Secrets.spotify.save(""); hasClient = false }
                    } else {
                        TextField("Spotify client ID", text: $clientID).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Save") { hasClient = Secrets.spotify.save(clientID) }.disabled(clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: { Text("Spotify") } footer: {
                    Text("Create a free app at developer.spotify.com/dashboard, add \(SpotifyLibrary.redirect) as its redirect address, and paste its client ID here. Spotify may ask for Premium. Without an app, export a file instead.")
                }
                Section {
                    TextField("Playlist link", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Transfer playlist") { run { try await youtube() } }.disabled(link.isEmpty || Secrets.youtube.value == nil)
                } header: { Text("YouTube and YouTube Music") } footer: { Text(Secrets.youtube.value == nil ? "Add a YouTube key in Settings first." : "The playlist must be public or unlisted.") }
                Section {
                    Button("Choose an export file", systemImage: "doc") { opensPackage = false; picking = true }
                } header: { Text("Apple Music and everything else") } footer: {
                    Text("On Windows, open iTunes and choose File, Library, Export Library, then open the XML file here. CSV files from Exportify, TuneMyMusic or Soundiiz, Spotify's account data, M3U playlists and plain text lists work too.")
                }
                Section { Button("Open a GMusic package", systemImage: "shippingbox") { opensPackage = true; picking = true } }
            }
            .disabled(status != nil)
            .navigationTitle("Transfer").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
            .fileImporter(isPresented: $picking, allowedContentTypes: opensPackage ? [.folder] : [.item]) { result in
                guard case .success(let url) = result else { return }
                if opensPackage { unpack(url) } else { run { try Self.read(url) } }
            }
        }
    }

    private func run(_ job: @escaping () async throws -> [TransferList]) {
        problem = nil; report = nil; status = "Working"
        Task {
            do {
                let new = library.bring(try await job())
                report = new
                let ids = new.newIDs
                Task { await library.tidy(Array(ids.prefix(300))) }
            } catch { problem = error.localizedDescription }
            status = nil
        }
    }
    private static func read(_ url: URL) throws -> [TransferList] {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try TransferReader.read(Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
    }
    private func youtube() async throws -> [TransferList] {
        guard let id = YouTubeData.playlistID(from: link), let key = Secrets.youtube.value else { throw YouTubeError.noPlaylist }
        let found = try await YouTubeData(key: key).playlist(id)
        return [TransferList(name: found.title, tracks: found.videos.map(\.identity))]
    }
    private func unpack(_ url: URL) {
        problem = nil; report = nil; status = "Opening package"
        Task {
            do {
                let contents = try await Task.detached { try MusicPackage.open(url) }.value
                library.merge(contents)
                report = .init(lists: contents.playlists.count, matched: contents.tracks.filter { !$0.isMissing }.count, waiting: contents.tracks.filter(\.isMissing).count)
            } catch { problem = "That folder is not a GMusic package. \(error.localizedDescription)" }
            status = nil
        }
    }
}
