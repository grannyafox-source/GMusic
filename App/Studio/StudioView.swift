import SwiftUI
import LyricsKit

/// First working version of Lyrics Studio: write, tap to time, preview in the real renderer, export.
struct StudioView: View {
    @Environment(PlaybackEngine.self) private var player
    @Environment(LyricsController.self) private var lyrics
    @State private var text = ""
    @State private var session: SyncSession?
    @State private var previewing = false
    @State private var confirmReset = false
    @State private var showsAI = false

    var body: some View {
        NavigationStack {
            Group { if session != nil { sync } else { write } }
                .navigationTitle("Lyrics Studio").navigationBarTitleDisplayMode(.inline)
        }
        .sheet(isPresented: $showsAI) { AILyricsSheet { session = SyncSession(document: $0) } }
        .task { restore() }
        .onChange(of: session?.document) { save() }
        .onChange(of: text) { save() }
    }

    private var write: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("One line per row. Use | to split syllables (lan|terns) and start a row with > for the second singer.")
                .font(.subheadline).foregroundStyle(.secondary)
            TextEditor(text: $text).font(.title3).scrollContentBackground(.hidden).padding(10)
                .background(.quaternary, in: .rect(cornerRadius: 14)).accessibilityLabel("Lyrics text")
            HStack {
                if let current = lyrics.current {
                    Button("Edit current lyrics") { session = SyncSession(document: current.document) }
                }
                if player.track?.origin == .localFile { Button("AI draft", systemImage: "sparkles") { showsAI = true } }
                Spacer()
                Button("Start timing") { session = SyncSession(text: text) }.buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding()
    }

    @ViewBuilder private var sync: some View {
        if let session {
            VStack(spacing: 0) {
                if player.track == nil {
                    Label("Play a song from your library to time against it.", systemImage: "music.note").font(.subheadline).padding()
                }
                if previewing {
                    LyricsView(document: session.document, footer: "Preview", offset: 0, fontSize: 30, time: { player.currentTime },
                               isPlaying: player.isPlaying) { player.seek(to: $0) }
                        .foregroundStyle(.white).background(Color(red: 0.08, green: 0.2, blue: 0.26))
                } else { timeline(session) }
                pad(session)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Text", systemImage: "chevron.left") { confirmReset = true } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Toggle("Preview", systemImage: "eye", isOn: $previewing)
                    Menu("Export", systemImage: "square.and.arrow.up") {
                        ShareLink("TTML", item: LyricsFile(text: TTMLWriter.write(session.document), name: "lyrics.ttml"), preview: SharePreview("Lyrics as TTML"))
                        ShareLink("Enhanced LRC", item: LyricsFile(text: LRC.write(session.document), name: "lyrics.lrc"), preview: SharePreview("Lyrics as LRC"))
                        Button("Use for this song", systemImage: "checkmark") { lyrics.use(session.document, name: "Made in Studio") }.disabled(player.track == nil)
                    }
                }
            }
            .confirmationDialog("Go back to the text? The timing you have made is discarded.", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Discard timing", role: .destructive) { self.session = nil; previewing = false; save() }
            }
        }
    }

    private func timeline(_ session: SyncSession) -> some View {
        let issues = Dictionary(grouping: LyricsValidator.check(session.document, duration: player.duration > 0 ? player.duration : nil), by: \.line)
        return ScrollViewReader { proxy in
            List(session.document.lines) { line in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(attributed(line, session)).font(.title3.weight(.semibold))
                        Spacer()
                        Text(line.start.map { String(format: "%d:%05.2f", Int($0) / 60, $0.truncatingRemainder(dividingBy: 60)) } ?? "Not timed")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if line.end != nil { ForEach(issues[line.id] ?? [], id: \.self) { Label($0.message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) } }
                }
                .id(line.id)
                .swipeActions(edge: .leading) {
                    Button("Later 0.05 s") { self.session?.nudge(line: line.id, by: 0.05) }
                    Button("Earlier 0.05 s") { self.session?.nudge(line: line.id, by: -0.05) }.tint(.blue)
                }
                .swipeActions(edge: .trailing) {
                    Button("Retime from here") {
                        self.session?.moveCursor(toLine: line.id)
                        if let start = line.start { player.seek(to: start - 2) }
                    }.tint(.orange)
                }
            }
            .listStyle(.plain)
            .onChange(of: session.currentLine) { _, line in if let line { withAnimation { proxy.scrollTo(line, anchor: .center) } } }
        }
    }

    private func attributed(_ line: LyricLine, _ session: SyncSession) -> AttributedString {
        var out = AttributedString()
        for (w, word) in line.words.enumerated() {
            for (s, syllable) in word.syllables.enumerated() {
                var piece = AttributedString(syllable.text)
                if session.isCurrent(line: line.id, word: w, syllable: s) { piece.backgroundColor = Color.orange; piece.foregroundColor = Color.black }
                else if syllable.start == nil { piece.foregroundColor = Color.secondary }
                out += piece
            }
            out += AttributedString(" ")
        }
        return out
    }

    private func pad(_ session: SyncSession) -> some View {
        VStack(spacing: 10) {
            HStack {
                Button("Undo", systemImage: "arrow.uturn.backward") { self.session?.undo() }.disabled(!session.canUndo)
                Spacer()
                Button("Back 3 s", systemImage: "gobackward") { player.seek(to: player.currentTime - 3) }
                Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.togglePlay() }.font(.title2)
                Spacer()
                Menu("Shift all", systemImage: "arrow.left.and.right") {
                    ForEach([-0.5, -0.1, 0.1, 0.5], id: \.self) { step in Button(String(format: "%+.1f s", step)) { self.session?.nudgeAll(by: step) } }
                }
            }.labelStyle(.iconOnly).frame(minHeight: 44)
            HStack {
                Button { self.session?.release(at: player.currentTime) } label: { Text("End word").frame(maxWidth: 90, minHeight: 64) }
                    .buttonStyle(.bordered).disabled(session.cursor == 0)
                Button { self.session?.tap(at: player.currentTime) } label: {
                    Text(session.isFinished ? "All timed" : "Tap on each syllable").font(.headline).frame(maxWidth: .infinity, minHeight: 64)
                }
                .buttonStyle(.borderedProminent).disabled(session.isFinished || !player.isPlaying)
                .keyboardShortcut(.return, modifiers: [])
                .sensoryFeedback(.impact(weight: .light), trigger: session.cursor)
            }
            Text("\(session.cursor) of \(session.total) syllables").font(.caption).foregroundStyle(.secondary)
        }.padding().background(.bar)
    }

    // MARK: Draft survives closing the app

    private struct Draft: Codable { var text: String; var session: SyncSession? }
    private var draftURL: URL { URL.documentsDirectory.appending(path: "studio-draft.json") }
    private func save() { try? JSONEncoder().encode(Draft(text: text, session: session)).write(to: draftURL, options: .atomic) }
    private func restore() {
        guard text.isEmpty, session == nil, let data = try? Data(contentsOf: draftURL), let draft = try? JSONDecoder().decode(Draft.self, from: data) else { return }
        text = draft.text; session = draft.session
    }
}
