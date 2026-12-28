import SafariServices
import SwiftUI
import LyricsKit

struct SongDetailView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(LyricsController.self) private var lyrics
    let track: Track
    @State private var meaning: SongMeaning?
    @State private var result: LyricsResult?
    @State private var isLoading = true
    @State private var picking = false
    @State private var geniusPage: Page?
    private struct Page: Identifiable { var url: URL; var id: URL { url } }
    private var song: Track { library.track(track.id) ?? track }

    var body: some View {
        List {
            VStack(spacing: 8) {
                CoverArt(track: song).frame(width: 200, height: 200).clipShape(.rect(cornerRadius: 16)).shadow(radius: 12, y: 6)
                HStack { Text(song.title).font(.title2.bold()).multilineTextAlignment(.center); if song.isExplicit == true { ExplicitTag() } }
                Text(song.artist).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).listRowSeparator(.hidden)

            if song.isMissing {
                Section {
                    Button("Choose the audio file", systemImage: "folder") { picking = true }
                } footer: { Text("This song came from a transfer. Transfers carry names, not audio, so it needs a file before it can play here. You can also find it in Search on YouTube or Apple Music.") }
            }
            Section("Details") {
                row("Album", song.album); row("Track", song.trackNumber.map(String.init)); row("Released", meaning?.releaseDate ?? song.year); row("Genre", song.genre)
                row("Length", song.duration.map { String(format: "%d:%02d", Int($0) / 60, Int($0) % 60) }); row("ISRC", song.isrc)
            }
            let writers = meaning?.writers.isEmpty == false ? meaning!.writers : result?.document.songwriters ?? []
            if !writers.isEmpty || meaning?.producers.isEmpty == false || result?.submitter != nil {
                Section("Credits") {
                    row("Written by", writers.isEmpty ? nil : writers.joined(separator: ", "))
                    row("Produced by", meaning.flatMap { $0.producers.isEmpty ? nil : $0.producers.joined(separator: ", ") })
                    row("Lyrics synced by", result?.submitter?.name ?? result?.document.maker)
                }
            }
            Section("Meaning") {
                if let about = meaning?.about { Text(about) }
                else if isLoading { ProgressView() }
                else { Text(Secrets.genius.value == nil ? "Add a free Genius access token in Settings to see what songs mean, who wrote them and who produced them." : "Genius has no description for this song.").foregroundStyle(.secondary) }
                if let page = meaning?.page { Button("Open lyrics and notes on Genius", systemImage: "safari") { geniusPage = Page(url: page) } }
            }
            if let result {
                let placed = NoteMatcher.place(meaning?.notes ?? [], on: result.document)
                Section {
                    ForEach(result.document.lines) { line in
                        if let notes = placed[line.id] {
                            DisclosureGroup { ForEach(notes) { note in Text(note.text).font(.subheadline); Text("Genius, \(note.votes) votes").font(.caption).foregroundStyle(.secondary) } } label: { Text(line.text).fontWeight(.medium) }
                        } else { Text(line.text) }
                    }
                } header: { Text("Lyrics") } footer: { Text([result.attribution ?? "From \(result.providerName)", result.document.level.label].joined(separator: ". ")) }
            }
        }
        .listStyle(.plain).navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio]) { if case .success(let url) = $0, let updated = library.attach(url, as: .audio, to: track.id) { player.refresh(updated) } }
        .sheet(item: $geniusPage) { SafariPage(url: $0.url).ignoresSafeArea() }
        .task {
            async let story = MeaningStore.shared.meaning(for: song)
            if let saved = LyricsController.saved(for: song.lyricsKey) { result = saved } else { result = await lyrics.lookUp(song).results.first }
            meaning = await story
            isLoading = false
        }
    }
    @ViewBuilder private func row(_ label: String, _ value: String?) -> some View { if let value { LabeledContent(label, value: value) } }
}

struct SafariPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
