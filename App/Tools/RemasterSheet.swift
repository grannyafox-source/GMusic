import AVFoundation
import SwiftUI
import LyricsKit

/// Matches a song's loudness, tone and width to another song the user likes the sound of. The original is kept.
struct RemasterSheet: View {
    let track: Track
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var reference: Track?
    @State private var strength = 1.0
    @State private var part: Double?
    @State private var problem: String?
    @State private var report: String?
    @State private var job: Task<Void, Never>?
    @State private var choosing = false

    private var song: Track { library.track(track.id) ?? track }

    var body: some View {
        NavigationStack {
            Form {
                if song.otherAudio != nil {
                    Section {
                        Picker("Listen to", selection: Binding(get: { song.isRemastered == true }, set: { if $0 != (song.isRemastered == true) { change(library.swapVersions(song.id)) } })) {
                            Text("Original").tag(false); Text("Remaster").tag(true)
                        }.pickerStyle(.segmented)
                        Button("Delete the remaster", role: .destructive) { change(library.removeRemaster(song.id)); report = nil }
                    } header: { Text("Compare") } footer: { Text(report ?? "Switches at the same spot in the song.") }
                }
                Section {
                    Button { choosing = true } label: {
                        HStack { Text("Sound like").foregroundStyle(.primary); Spacer(); Text(reference.map { "\($0.title), \($0.artist)" } ?? "Choose a song").foregroundStyle(.secondary).lineLimit(1) }
                    }.disabled(part != nil)
                    LabeledContent("Tone match") { Slider(value: $strength, in: 0...1).accessibilityValue("\(Int(strength * 100)) percent") }.disabled(part != nil)
                } header: { Text("Reference") } footer: { Text("Pick a well-made song in the same style. GMusic copies its loudness, tone and stereo width, not its music. It can't bring back detail that a low-quality file has already lost.") }
                Section {
                    if let part { ProgressView(value: part) { Text("Remastering") }; Button("Stop", role: .destructive) { job?.cancel() } }
                    else { Button(song.otherAudio == nil ? "Remaster this song" : "Remaster again", systemImage: "wand.and.stars") { start() }.disabled(reference == nil) }
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
            }
            .navigationTitle("Remaster").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .navigationDestination(isPresented: $choosing) { ReferencePicker(songs: library.tracks.filter { $0.audioFile != nil && $0.id != track.id && !$0.isDolby }) { reference = $0; choosing = false } }
        }
        .onDisappear { job?.cancel() }
    }

    private func change(_ updated: Track?) { if let updated { player.refresh(updated) } }

    private func start() {
        // A second remaster starts from the original again, not from the first remaster.
        let source = song.isRemastered == true ? song.otherAudio : song.audioFile
        guard let input = MediaFolder.file(source), let guide = MediaFolder.file(reference?.audioFile) else { return }
        problem = nil; part = 0
        let amount = Float(strength), id = song.id
        job = Task {
            do {
                let (file, result) = try await RemasterWork.shared.run(input, like: guide, strength: amount) { done in Task { @MainActor in if part != nil { part = done } } }
                change(library.addRemaster(file, to: id))
                try? FileManager.default.removeItem(at: file)
                report = String(format: "Peaks stay at %.1f dB, so it won't distort. Switches at the same spot in the song.", 20 * log10(max(result.peak, 0.0001)))
            } catch is CancellationError {} catch { problem = error.localizedDescription }
            part = nil
        }
    }
}

private struct ReferencePicker: View {
    let songs: [Track]
    let choose: (Track) -> Void
    @State private var query = ""
    var body: some View {
        List(songs.filter { query.isEmpty || "\($0.title) \($0.artist)".localizedStandardContains(query) }) { song in Button { choose(song) } label: { TrackRow(track: song) }.buttonStyle(.plain) }
            .searchable(text: $query).navigationTitle("Reference song").navigationBarTitleDisplayMode(.inline)
            .overlay { if songs.isEmpty { ContentUnavailableView("No other songs", systemImage: "music.note", description: Text("Add a song you like the sound of to your library first.")) } }
    }
}

actor RemasterWork {
    static let shared = RemasterWork()
    func run(_ input: URL, like guide: URL, strength: Float, progress: @escaping @Sendable (Double) -> Void) throws -> (URL, Remaster.Report) {
        let rate = 44_100.0
        // Only the numbers are kept from the reference, so both songs are never in memory together.
        let profile = try Remaster.measure(SongSamples.stereo(guide, rate: rate), rate: rate)
        progress(0.15)
        let (sound, report) = try Remaster.apply(profile, to: SongSamples.stereo(input, rate: rate), rate: rate, strength: strength) { progress(0.2 + $0 * 0.75) }
        let out = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
        try SongSamples.write(sound, rate: rate, to: out, settings: [AVFormatIDKey: kAudioFormatAppleLossless, AVEncoderBitDepthHintKey: 24])
        return (out, report)
    }
}
