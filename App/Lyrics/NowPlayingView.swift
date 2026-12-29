import AVKit
import SwiftUI
import UniformTypeIdentifiers
import LyricsKit

/// Music video behind everything, animated art in the header (portrait) or at the side (landscape).
struct NowPlayingView: View {
    @Environment(PlaybackEngine.self) private var player
    @Environment(LyricsController.self) private var lyrics
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("player.video") private var showsVideo = true
    @AppStorage("player.dim") private var dim = 0.5
    @AppStorage("player.tallArt") private var tallArt = false
    @State private var showsLyrics = true
    @State private var showsControls = true
    @State private var hide: Task<Void, Never>?
    @State private var sheet: Sheet?
    @State private var picking = Pick.lyrics
    @State private var importing = false
    @State private var held: LyricLine?

    enum Sheet: Identifiable { case sources, ai, sound, song, artwork, upscale, remaster; var id: Self { self } }
    enum Pick { case lyrics, video, loop }

    var body: some View {
        GeometryReader { box in
            let wide = box.size.width > box.size.height
            Group { if wide { landscape(box.size) } else { portrait } }
                .frame(width: box.size.width, height: box.size.height)
        }
        .background { backdrop.ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .statusBarHidden(!showsControls)
        .simultaneousGesture(TapGesture().onEnded { wakeControls() })
        .onAppear { wakeControls() }
        .sheet(item: $sheet) { which in
            switch which {
            case .sources: LyricsSourcesSheet()
            case .ai: AILyricsSheet()
            case .sound: SoundView()
            case .song: if let track = player.track { NavigationStack { SongDetailView(track: track).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { sheet = nil } } } } }
            case .artwork: if let track = player.track { ArtworkSheet(track: track) }
            case .remaster: if let track = player.track { RemasterSheet(track: track) }
            case .upscale: if let track = player.track { UpscaleSheet(track: track) }
            }
        }
        .sheet(item: $held) { line in LineSheet(line: line, notes: lyrics.notes[line.id] ?? []) }
        .fileImporter(isPresented: $importing, allowedContentTypes: picking == .lyrics ? [.item] : [.movie]) { result in
            if case .success(let url) = result { take(url, as: picking) }
        }
        .alert("Something went wrong", isPresented: Binding(get: { message != nil }, set: { if !$0 { clearErrors() } })) {} message: { Text(message ?? "") }
    }

    private var message: String? { player.errorMessage ?? lyrics.errorMessage ?? library.errorMessage }
    private func clearErrors() { player.errorMessage = nil; lyrics.errorMessage = nil; library.errorMessage = nil }

    private func choose(_ kind: Pick) { picking = kind; importing = true }
    private func take(_ url: URL, as kind: Pick) {
        guard let track = player.track else { return }
        switch kind {
        case .lyrics: lyrics.importFile(url)
        case .video: if let updated = library.attach(url, as: .video, to: track.id) { showsVideo = true; player.refresh(updated) }
        case .loop: if let updated = library.attach(url, as: .loop, to: track.id) { player.refresh(updated) }
        }
    }

    // MARK: Layouts

    private var portrait: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                art.frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 9)).shadow(radius: 12, y: 6)
                titles
                menu
            }.padding(.horizontal, 24).padding(.top, 18)
            words(size: 34, anchor: 0.17)
            if showsControls { controls.padding(.horizontal, 24).transition(.opacity) }
        }
        .overlay(alignment: .top) {
            Button { dismiss() } label: { Capsule().fill(.white.opacity(0.5)).frame(width: 38, height: 5).padding(6).frame(width: 90, height: 24) }
                .accessibilityLabel("Close player")
        }
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { if $0.startLocation.y < 110, $0.translation.height > 90 { dismiss() } })
    }

    private func landscape(_ size: CGSize) -> some View {
        HStack(spacing: size.width * 0.05) {
            words(size: min(54, max(28, size.width * 0.043)), anchor: 0.3).frame(maxWidth: .infinity)
            VStack(spacing: 10) {
                let height = size.height * (tallArt && hasLoop ? 0.52 : 0.44)
                art.frame(width: tallArt && hasLoop ? height * 9 / 16 : height, height: height).clipShape(.rect(cornerRadius: 14)).shadow(radius: 18, y: 8)
                HStack { titles; menu }
                controls
            }.frame(width: size.width * 0.36)
        }
        .padding(.vertical, 12)
        .overlay(alignment: .topTrailing) {
            Button("Close player", systemImage: "chevron.down") { dismiss() }.labelStyle(.iconOnly).frame(width: 44, height: 44)
        }
    }

    // MARK: Pieces

    @ViewBuilder private var backdrop: some View {
        ZStack {
            Color.black
            if showsVideo, player.backdrop == .synced {
                VideoLayerView(player: player.videoPlayer).transition(.opacity)
            } else if let track = player.track {
                CoverArt(track: track).scaleEffect(1.4).blur(radius: 60).saturation(1.5)
            }
            LinearGradient(colors: [.black.opacity(dim), .black.opacity(dim * 0.6), .black.opacity(dim * 0.65), .black.opacity(min(1, dim * 1.4))],
                           startPoint: .top, endPoint: .bottom)
        }.clipped()
    }

    private var hasLoop: Bool { player.track?.loopFile != nil }
    @ViewBuilder private var art: some View {
        if let track = player.track {
            if let url = MediaFolder.file(track.loopFile) { LoopingArt(url: url) } else { CoverArt(track: track) }
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(player.track?.title ?? "Nothing playing").fontWeight(.semibold)
            HStack(spacing: 6) {
                Text(player.track?.artist ?? "").foregroundStyle(.white.opacity(0.75))
                if let track = player.track { SoundBadge(track: track) }
            }
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func words(size: CGFloat, anchor: CGFloat) -> some View {
        if !showsLyrics {
            Spacer()
        } else if let result = lyrics.current {
            LyricsView(document: result.document, credits: lyrics.credits, offset: lyrics.offset, fontSize: size, anchor: anchor, noted: Set(lyrics.notes.keys),
                       time: { player.currentTime }, isPlaying: player.isPlaying, hold: { held = $0 }) { time in
                player.seek(to: time)
                if !player.isPlaying { player.resume() }
            }.id(result.id)
        } else if lyrics.phase == .missing {
            VStack(spacing: 14) {
                Text("No lyrics found").font(.title2.bold())
                Text("Import a TTML or LRC file, or time them yourself in Lyrics Studio.").multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.75))
                HStack {
                    Button("Import lyrics") { choose(.lyrics) }.buttonStyle(.bordered)
                    if player.track?.origin == .localFile { Button("Make with AI", systemImage: "sparkles") { sheet = .ai }.buttonStyle(.bordered) }
                }
            }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView("Finding lyrics").tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var menu: some View {
        Menu {
            Button("About this song", systemImage: "info.circle") { sheet = .song }
            Button("Sound and transitions", systemImage: "slider.vertical.3") { sheet = .sound }
            Button("Lyrics sources, look and timing", systemImage: "quote.bubble") { sheet = .sources }
            Button("Import lyrics file", systemImage: "doc.badge.plus") { choose(.lyrics) }
            Button("AI lyrics", systemImage: "sparkles") { sheet = .ai }
            if player.track?.origin == .localFile, player.track?.isDolby == false { Button("Remaster", systemImage: "wand.and.stars") { sheet = .remaster } }
            if player.track?.origin == .localFile {
                Menu("Video and artwork", systemImage: "film") {
                    Button("Choose music video") { choose(.video) }
                    if player.track?.videoFile != nil { Button("Upscale music video") { sheet = .upscale } }
                    Button("Choose animated art") { choose(.loop) }
                    Button("Create animated art") { sheet = .artwork }
                }
            }
            if player.backdrop == .synced {
                Toggle("Video's own sound", systemImage: "speaker.wave.2", isOn: Binding(get: { player.usesVideoSound }, set: { player.setVideoSound($0) }))
            }
            if case .blocked(let why)? = player.backdrop { Section(why) {} }
        } label: {
            Image(systemName: "ellipsis").fontWeight(.bold).frame(width: 44, height: 44).glass(in: .circle)
        }.accessibilityLabel("More")
    }

    private var controls: some View {
        VStack(spacing: 6) {
            Scrubber()
            if player.loop != nil { status("Looping a section. Tap the loop button to stop.") }
            else if player.loopStart != nil { status("Loop start set. Tap the loop button again at the end.") }
            HStack {
                Spacer()
                transport("backward.fill", "Previous", size: 30) { player.skip(-1) }
                Spacer()
                transport(player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play", size: 42) { player.togglePlay() }
                Spacer()
                transport("forward.fill", "Next", size: 30) { player.skip(1) }
                Spacer()
            }
            HStack {
                Spacer()
                toggle("quote.bubble.fill", "Show lyrics", $showsLyrics)
                Spacer()
                icon("shuffle", "Shuffle", player.isShuffled) { player.toggleShuffle() }
                Spacer()
                icon(player.repeats == .one ? "repeat.1" : "repeat", player.repeats == .off ? "Repeat off" : player.repeats == .all ? "Repeat all" : "Repeat one song", player.repeats != .off) { player.cycleRepeat() }
                Spacer()
                icon("point.forward.to.point.capsulepath", player.loop != nil ? "Stop looping" : player.loopStart != nil ? "Set loop end" : "Set loop start", player.loop != nil || player.loopStart != nil) { player.markLoop() }
                Spacer()
                RoutePicker().frame(width: 44, height: 44)
                Spacer()
                toggle("film.fill", "Music video background", $showsVideo).disabled(player.backdrop != .synced)
                Spacer()
            }
        }.padding(.bottom, 8)
    }

    private func transport(_ symbol: String, _ label: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: size)).contentTransition(.symbolEffect(.replace)).frame(width: 70, height: 62) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
    private func status(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.white.opacity(0.8)) }
    private func icon(_ symbol: String, _ label: String, _ isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 42, height: 42).opacity(isOn ? 1 : 0.65)
                .background(isOn ? AnyShapeStyle(.white.opacity(0.25)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
    private func toggle(_ symbol: String, _ label: String, _ value: Binding<Bool>) -> some View {
        Button { withAnimation { value.wrappedValue.toggle() } } label: {
            Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 42, height: 42)
                .background(value.wrappedValue ? AnyShapeStyle(.white.opacity(0.25)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(value.wrappedValue ? .isSelected : [])
    }

    /// The controls fade while a song plays, as in the reference, and come back on any tap.
    private func wakeControls() {
        withAnimation(.easeOut(duration: 0.25)) { showsControls = true }
        hide?.cancel()
        guard !UIAccessibility.isVoiceOverRunning else { return }
        hide = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, player.isPlaying, showsLyrics, lyrics.current != nil else { return }
            withAnimation(.easeInOut(duration: 0.5)) { showsControls = false }
        }
    }
}

private struct Scrubber: View {
    @Environment(PlaybackEngine.self) private var player
    @State private var dragging: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let now = dragging ?? player.currentTime
            let length = max(player.duration, 1)
            VStack(spacing: 4) {
                Slider(value: Binding(get: { min(now, length) }, set: { dragging = $0 }), in: 0...length) { editing in
                    if editing { dragging = player.currentTime } else if let target = dragging { player.seek(to: target); dragging = nil }
                }.tint(.white).accessibilityLabel("Song position").accessibilityValue(clock(now))
                HStack { Text(clock(now)); Spacer(); Text("-" + clock(max(0, length - now))) }
                    .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            }
        }
    }
    private func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .systemOrange
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

struct LyricsSourcesSheet: View {
    @Environment(PlaybackEngine.self) private var player
    @Environment(LyricsController.self) private var lyrics
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lyrics.translation") private var translation = false
    @AppStorage("lyrics.blur") private var blur = true
    @AppStorage("lyrics.look") private var look = LyricStyle.Look.solid
    @AppStorage("lyrics.thickness") private var thickness = LyricStyle.Thickness.bold
    @AppStorage("lyrics.scale") private var scale = 1.0
    @AppStorage("lyrics.wave") private var wave = 1.0
    @AppStorage("lyrics.glowAmount") private var glow = 1.0
    @AppStorage("lyrics.lift") private var lift = 1.0
    @State private var maker = ""
    @AppStorage("player.dim") private var dim = 0.5
    @AppStorage("player.tallArt") private var tallArt = false

    var body: some View {
        @Bindable var lyrics = lyrics
        NavigationStack {
            Form {
                Section("Versions for this song") {
                    if lyrics.results.isEmpty { Text(lyrics.phase == .searching ? "Searching" : "Nothing matched this recording.").foregroundStyle(.secondary) }
                    ForEach(lyrics.results) { result in
                        Button { lyrics.choose(result) } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(result.providerName)
                                    Text(result.document.level.label + (result.providerID == "imported" ? "" : result.isVerified ? ", verified" : ", community, unverified"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if result.id == lyrics.current?.id { Image(systemName: "checkmark").accessibilityLabel("Selected") }
                            }.contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                    if let track = player.track { Button("Search again", systemImage: "arrow.clockwise") { Task { await lyrics.searchAgain(track) } }.disabled(lyrics.phase == .searching) }
                    if lyrics.results.contains(where: { $0.providerID == "imported" }) { Button("Remove imported lyrics", role: .destructive) { lyrics.removeImported() } }
                    ForEach(lyrics.failures.sorted(by: { $0.key < $1.key }), id: \.key) { id, why in
                        Label("\(id): \(why)", systemImage: "exclamationmark.triangle").font(.caption)
                    }
                }
                if lyrics.current?.providerID == "imported" {
                    Section {
                        TextField("Name of the person who timed these", text: $maker).onSubmit { lyrics.setMaker(maker) }
                    } header: { Text("Credit") } footer: { Text("Spicy Lyrics files don't carry their maker's name. Add it here and it is shown under the lyrics and kept in exports.") }
                    .onAppear { maker = lyrics.current?.document.maker ?? "" }
                }
                if let result = lyrics.current {
                    Section("Export") {
                        ShareLink("TTML", item: LyricsFile(text: TTMLWriter.write(result.document), name: "lyrics.ttml"), preview: SharePreview("Lyrics as TTML"))
                        if result.document.level != .unsynced { ShareLink("LRC", item: LyricsFile(text: LRC.write(result.document), name: "lyrics.lrc"), preview: SharePreview("Lyrics as LRC")) }
                    }
                }
                Section("Timing for this song") {
                    Stepper(String(format: "%+.2f s", lyrics.offset), value: $lyrics.offset, in: -10...10, step: 0.05)
                }
                Section("Display") {
                    Toggle("Translation", isOn: $translation)
                    Toggle("Blur distant lines", isOn: $blur)
                    Picker("Look", selection: $look) { ForEach(LyricStyle.Look.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Font", selection: $thickness) { ForEach(LyricStyle.Thickness.allCases) { Text($0.rawValue).tag($0) } }
                    LabeledContent("Text size") { Slider(value: $scale, in: 0.7...1.4) }
                    LabeledContent("Letter wave") { Slider(value: $wave, in: 0...2) }
                    LabeledContent("Glow") { Slider(value: $glow, in: 0...2) }
                    LabeledContent("Lift") { Slider(value: $lift, in: 0...3) }
                    Toggle("Tall animated art in landscape", isOn: $tallArt)
                    LabeledContent("Video dimming") { Slider(value: $dim, in: 0...0.8) }
                }
            }
            .navigationTitle("Lyrics").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }.presentationDetents([.medium, .large])
    }
}
