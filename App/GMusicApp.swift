import SwiftUI
import LyricsKit

@main
struct GMusicApp: App {
    @UIApplicationDelegateAdaptor(Starter.self) private var starter
    private let model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model.library).environment(model.player).environment(model.lyrics).environment(model.ai).environment(model.live)
                .tint(.orange)
        }
    }
}

/// One set of everything, created when the app starts. A widget button can start the app without opening it.
@MainActor
final class AppModel {
    static let shared = AppModel()
    let library = LibraryStore(), player = PlaybackEngine(), lyrics = LyricsController(), ai = LyricsAI()
    let live: LiveUpdates

    private init() {
        live = LiveUpdates(player: player, lyrics: lyrics)
        player.restore(from: library.tracks)
        PlayerCommands.run = { [player] command in
            switch command {
            case .toggle: player.togglePlay()
            case .next: player.skip(1)
            case .previous: player.skip(-1)
            }
        }
        // Lyrics follow the song even when no screen is open, for the widgets and the Live Activity.
        Task { [player, lyrics] in
            var shown: UUID?
            while !Task.isCancelled {
                if let track = player.track, track.id != shown { shown = track.id; Task { await lyrics.load(for: track) } }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}
final class Starter: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool { _ = AppModel.shared; return true }
}

struct RootView: View {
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
