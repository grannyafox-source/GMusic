import SwiftUI
import LyricsKit

/// Opened by holding a lyric line: what it means, and a loop for it.
struct LineSheet: View {
    let line: LyricLine
    let notes: [SongMeaning.Note]
    var canLoop = true
    @Environment(PlaybackEngine.self) private var player
    @Environment(LyricsController.self) private var lyrics
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section { Text(line.text).font(.title3.bold()); if let text = line.translation { Text(text).foregroundStyle(.secondary) } }
                if canLoop, let start = line.start, let end = line.end {
                    Section { Button("Loop this line", systemImage: "repeat") { player.loopSection(max(0, start - lyrics.offset - 0.15), end - lyrics.offset + 0.1); dismiss() } }
                }
                if notes.isEmpty {
                    Section("Meaning") { Text(Secrets.genius.value == nil ? "Add a free Genius access token in Settings to see meanings." : "Nobody has explained this line on Genius.").foregroundStyle(.secondary) }
                }
                ForEach(notes) { NoteView(note: $0) }
            }
            .navigationTitle("Line").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }.presentationDetents([.medium, .large])
    }
}

struct NoteView: View {
    let note: SongMeaning.Note
    var body: some View {
        Section {
            Text(note.text)
            if let url = note.url { Link("Open on Genius", destination: url) }
        } header: { Text(note.isVerified ? "Meaning, from the artist" : "Meaning") } footer: {
            Text([note.authors.isEmpty ? nil : "Written by " + note.authors.prefix(4).joined(separator: ", "), "\(note.votes) votes on Genius"].compactMap { $0 }.joined(separator: ". "))
        }
    }
}
