import SwiftUI
import LyricsKit

struct AILyricsSheet: View {
    @Environment(LyricsAI.self) private var ai
    @Environment(PlaybackEngine.self) private var player
    @Environment(LyricsController.self) private var lyrics
    @Environment(\.dismiss) private var dismiss
    /// Set by the Studio, which edits the draft instead of attaching it to the song.
    var openInStudio: ((LyricsDocument) -> Void)?
    @State private var task = LyricsAI.Job.write
    @State private var language = ""
    @AppStorage("ai.words") private var mine = ""
    @State private var confirmReplace = false

    init(openInStudio: ((LyricsDocument) -> Void)? = nil) { self.openInStudio = openInStudio }

    private static let languages = ["", "en", "es", "fr", "de", "it", "pt", "ja", "ko", "zh", "ru", "ar", "hi"]

    var body: some View {
        @Bindable var ai = ai
        NavigationStack {
            Form {
                if player.track?.origin != .localFile {
                    ContentUnavailableView("Needs your own audio file", systemImage: "waveform.slash",
                                           description: Text("Streaming services don't let apps listen to their audio. Add the song to your library from Files."))
                } else if ai.phase == .done, let draft = ai.draft, ai.songID == player.track?.id {
                    result(draft)
                } else {
                    Section {
                        Picker("What to do", selection: $task) {
                            Text("Write the lyrics").tag(LyricsAI.Job.write)
                            Text("Time the current lyrics").tag(LyricsAI.Job.time)
                            Text("Use lyrics I type or paste").tag(LyricsAI.Job.mine)
                        }.pickerStyle(.inline).labelsHidden()
                    } footer: {
                        Text(task != .time && task != .write ? "Type the words, one line per row. The AI finds when each one is sung. Start a row with > for the second singer."
                             : task == .write ? "Listens to the song and writes down what it hears. Expect mistakes in fast, layered or screamed vocals."
                             : "Keeps the words you have and adds timing to each word and syllable. More accurate when the words are already right.")
                    }
                    if task == .mine {
                        Section("Your lyrics") {
                            TextEditor(text: $mine).frame(minHeight: 180).accessibilityLabel("Your lyrics")
                            if mine.isEmpty, let genius = lyrics.results.first(where: { $0.providerID == "geniuswords" || $0.id.hasPrefix("lyrica-genius") }) {
                                Button("Start from the Genius words") { mine = genius.document.lines.map(\.text).filter { !($0.hasPrefix("[") && $0.hasSuffix("]")) }.joined(separator: "\n") }
                            }
                            if mine.isEmpty, let current = lyrics.current { Button("Start from the current lyrics") { mine = current.document.lines.map { ($0.isSecondVoice ? "> " : "") + $0.text }.joined(separator: "\n") } }
                        }
                    }
                    if VocalSeparation.isAvailable {
                        Section {
                            Toggle("Separate the vocals first", isOn: $ai.separates)
                        } footer: { Text("Demucs removes the instruments on this iPhone, so the AI only hears the voice. It adds a few minutes the first time for each song.") }
                    }
                    Section {
                        Picker("Quality", selection: $ai.model) {
                            ForEach(LyricsAI.Model.allCases) { model in if model == .fast || LyricsAI.canUseBest { Text(model.label).tag(model) } }
                        }
                        Picker("Language", selection: $language) {
                            ForEach(Self.languages, id: \.self) { code in Text(code.isEmpty ? "Detect" : Locale.current.localizedString(forLanguageCode: code) ?? code).tag(code) }
                        }
                    } footer: { Text("The model is downloaded once. The song is processed on this iPhone and is not uploaded.") }
                    Section { action }
                }
            }
            .navigationTitle("AI lyrics").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .onAppear {
            if ai.songID != player.track?.id { ai.reset() }
            if lyrics.current != nil, lyrics.current?.document.level ?? .unsynced < .word { task = .time }
        }
    }

    @ViewBuilder private var action: some View {
        switch ai.phase {
        case .separating(let part): working("Separating the vocals. Keep the app open.", part)
        case .downloading(let part): working("Downloading the speech model", part)
        case .loading: working("Getting the model ready. The first time can take a few minutes.", nil)
        case .listening(let part): working("Listening. Keep the app open.", part)
        default:
            if case .failed(let why) = ai.phase { Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if task == .time, lyrics.current == nil { Text("This song has no lyrics to time yet. Import some, or choose Write the lyrics.").foregroundStyle(.secondary) }
            Button("Start", systemImage: "sparkles") {
                guard let track = player.track else { return }
                ai.start(task, track: track, words: task == .mine ? SyncSession(text: mine).document : lyrics.current?.document, language: language.isEmpty ? nil : language)
            }.disabled((task == .time && lyrics.current == nil) || (task == .mine && mine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
    }
    @ViewBuilder private func working(_ text: String, _ part: Double?) -> some View {
        if let part { ProgressView(value: part) { Text(text) } } else { HStack { ProgressView(); Text(text) } }
        Button("Stop", role: .destructive) { ai.cancel() }
    }

    @ViewBuilder private func result(_ draft: LyricsDocument) -> some View {
        Section {
            ForEach(draft.lines) { Text($0.text) }
        } header: { Text("Draft, not checked") } footer: { Text("Written by AI. Words and timing may be wrong.") }
        Section {
            if let openInStudio {
                Button("Edit in Studio", systemImage: "pencil") { openInStudio(draft); dismiss() }
            } else {
                Button("Use for this song", systemImage: "checkmark") { if lyrics.hasImported { confirmReplace = true } else { use(draft) } }
                    .confirmationDialog("This replaces the lyrics you saved for this song.", isPresented: $confirmReplace, titleVisibility: .visible) {
                        Button("Replace", role: .destructive) { use(draft) }
                    }
            }
            Button("Start again", systemImage: "arrow.counterclockwise") { ai.reset() }
        }
    }
    private func use(_ draft: LyricsDocument) { lyrics.use(draft, name: task == .mine ? "Your words, timed by AI" : "AI draft (unverified)"); mine = ""; ai.reset(); dismiss() }
}

struct AIModelSection: View {
    @Environment(LyricsAI.self) private var ai
    @State private var bytes: Int64 = 0
    var body: some View {
        Section("AI lyrics") {
            LabeledContent("Speech models", value: bytes == 0 ? "None downloaded" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
            if bytes > 0 { Button("Delete speech models", role: .destructive) { ai.deleteModels(); bytes = LyricsAI.storedBytes() }.disabled(ai.isWorking) }
        }.onAppear { bytes = LyricsAI.storedBytes() }
    }
}
