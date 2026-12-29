import SwiftUI
import LyricsKit

struct SettingsView: View {
    @Environment(LyricsController.self) private var lyrics

    var body: some View {
        @Bindable var lyrics = lyrics
        NavigationStack {
            List {
                Section {
                    ForEach(lyrics.order, id: \.self) { id in
                        Toggle(LyricsController.available.first { $0.id == id }?.name ?? id, isOn: Binding(
                            get: { !lyrics.disabled.contains(id) },
                            set: { if $0 { lyrics.disabled.remove(id) } else { lyrics.disabled.insert(id) } }))
                    }.onMove { lyrics.order.move(fromOffsets: $0, toOffset: $1) }
                    Toggle("Always follow my order", isOn: $lyrics.strictOrder)
                } header: { Text("Lyrics sources") } footer: {
                    Text("Files you import always come first. After that the best timing wins, unless you turn on your own order. The song's title, artist, album, length and ISRC are sent to the sources that are on.")
                }
                Section {
                    SecretField(title: "Genius access token", secret: .genius)
                    SecretField(title: "YouTube Data API", secret: .youtube)
                    SecretField(title: "fal.ai (AI artwork, paid)", secret: .fal)
                    SecretField(title: "Musixmatch", secret: .musixmatch)
                    SecretField(title: "Better Lyrics (optional)", secret: .betterLyrics)
                    SecretField(title: "Paxsenix (optional)", secret: .paxsenix)
                } header: { Text("API keys") } footer: {
                    Text("Keys are kept in this iPhone's Keychain. Get them from genius.com/api-clients, console.cloud.google.com, fal.ai/dashboard/keys and developer.musixmatch.com.")
                }
                LyricaSection()
                WidgetsSection()
                AIModelSection()
                Section("Not available yet") {
                    ForEach(UnavailableSource.all) { source in
                        VStack(alignment: .leading, spacing: 2) { Text(source.name); Text(source.reason).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Section("Music services") {
                    LabeledContent("Local files", value: "Full support")
                    LabeledContent("Apple Music", value: "Needs a subscription")
                    LabeledContent("Spotify", value: "Library transfer only")
                    LabeledContent("YouTube", value: "Video player, needs a key")
                }
            }
            .navigationTitle("Settings").toolbar { EditButton() }
        }
    }
}
