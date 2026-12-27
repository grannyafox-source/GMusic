import SwiftUI
import LyricsKit

@main
struct GMusicApp: App {
    @State private var library = LibraryStore()
    @State private var player = PlaybackEngine()
    @State private var lyrics = LyricsController()
    @State private var ai = LyricsAI()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library).environment(player).environment(lyrics).environment(ai)
                .tint(.orange)
        }
    }
}

struct RootView: View {
    @Environment(PlaybackEngine.self) private var player
    @Environment(LyricsController.self) private var lyrics
    @State private var showPlayer = false

    var body: some View {
        TabView {
            LibraryView(openPlayer: { showPlayer = true }).miniPlayer(open: $showPlayer)
                .tabItem { Label("Library", systemImage: "music.note.house") }
            SearchView(openPlayer: { showPlayer = true }).miniPlayer(open: $showPlayer)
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
    }
}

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
