import SwiftUI
import LyricsKit

@main
struct GMusicApp: App {
    @State private var library = LibraryStore()
    @State private var player = PlaybackEngine()
    @State private var lyrics = LyricsController()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library).environment(player).environment(lyrics)
                .tint(.orange)
        }
    }
}

struct RootView: View {
    @Environment(PlaybackEngine.self) private var player
    @Environment(LyricsController.self) private var lyrics
    @Environment(LibraryStore.self) private var library
    @State private var showPlayer = false

    var body: some View {
        TabView {
            LibraryView(openPlayer: { showPlayer = true }).miniPlayer(open: $showPlayer)
                .tabItem { Label("Library", systemImage: "music.note.house") }
            AppleMusicView(openPlayer: { showPlayer = true }).miniPlayer(open: $showPlayer)
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            StudioView()
                .tabItem { Label("Lyrics Studio", systemImage: "waveform.badge.mic") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .fullScreenCover(isPresented: $showPlayer) { NowPlayingView() }
        .task(id: player.track?.id) {
            guard let track = player.track else { return }
            await lyrics.load(for: track)
        }
        #if DEBUG
        .task { await runDemo() }
        #endif
    }
}

#if DEBUG
extension RootView {
    /// Used by the automatic build to open the player with a sample song. Not part of the app you install.
    private func runDemo() async {
        guard let path = ProcessInfo.processInfo.environment["GMUSIC_DEMO"] else { return }
        let folder = URL(filePath: path)
        await library.importAudio([folder.appending(path: "song.m4a")])
        guard let id = library.tracks.last?.id else { return }
        library.attach(folder.appending(path: "video.mp4"), as: .video, to: id)
        guard let track = library.attach(folder.appending(path: "loop.mp4"), as: .loop, to: id) else { return }
        player.play(track, queue: [track])
        showPlayer = true
        while lyrics.phase == .idle || lyrics.phase == .searching { try? await Task.sleep(for: .milliseconds(200)) }
        lyrics.importFile(folder.appending(path: "lyrics.ttml"))
        player.seek(to: 11)
        print("GMUSIC demo ready")
        try? await Task.sleep(for: .seconds(14))
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        player.seek(to: 21)
    }
}
#endif

private struct MiniPlayer: ViewModifier {
    @Environment(PlaybackEngine.self) private var player
    @Binding var open: Bool

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom) {
            if let track = player.track {
                HStack(spacing: 12) {
                    Button { open = true } label: {
                        HStack(spacing: 12) {
                            CoverArt(track: track).frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 8))
                            VStack(alignment: .leading) {
                                Text(track.title).font(.subheadline.weight(.semibold))
                                Text(track.artist).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1)
                            Spacer(minLength: 0)
                        }.contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityLabel("Open player, \(track.title) by \(track.artist)")
                    Button { player.togglePlay() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 44, height: 44)
                    }.accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                }
                .padding(8).glass(in: .rect(cornerRadius: 18)).padding(.horizontal, 12).padding(.bottom, 6)
            }
        }
    }
}

extension View {
    func miniPlayer(open: Binding<Bool>) -> some View { modifier(MiniPlayer(open: open)) }

    /// Real Liquid Glass on iOS 26, a system material before that.
    @ViewBuilder func glass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) { glassEffect(.regular.interactive(), in: shape) }
        else { background(.ultraThinMaterial, in: shape) }
    }
}
