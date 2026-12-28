import SwiftUI
import WebKit
import LyricsKit

struct YouTubeQueue: Identifiable {
    let id = UUID()
    var videos: [YouTubeVideo]
    var start: YouTubeVideo
}

/// YouTube's own player, visible and uncovered, with the synced lyrics under it (beside it in landscape).
struct YouTubePlayerScreen: View {
    let queue: YouTubeQueue
    @Environment(PlaybackEngine.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var remote = YouTubeRemote()
    @State private var lyrics = LyricsController()
    @State private var index = 0
    @State private var showsSources = false
    @State private var importing = false
    @State private var held: LyricLine?

    private var video: YouTubeVideo { queue.videos.indices.contains(index) ? queue.videos[index] : queue.start }

    var body: some View {
        GeometryReader { box in
            let wide = box.size.width > box.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 12))
            layout {
                VStack(spacing: 10) {
                    YouTubeWebView(remote: remote).aspectRatio(16 / 9, contentMode: .fit).frame(minWidth: 200, minHeight: 200)
                    bar.padding(.horizontal, wide ? 0 : 20)
                    if let problem = remote.problem { Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange).padding(.horizontal) }
                }.frame(maxWidth: wide ? box.size.width * 0.5 : .infinity)
                words(size: wide ? 28 : 32).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background { LinearGradient(colors: [Color(red: 0.05, green: 0.15, blue: 0.2), .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea() }
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .onAppear {
            player.pause()
            index = queue.videos.firstIndex(of: queue.start) ?? 0
            remote.onEnd = { step(1) }
        }
        .task(id: video.id) {
            remote.load(video.id)
            let song = video.identity
            await lyrics.load(for: Track(title: song.title, artist: song.artist, duration: song.duration, origin: .youtube, youtubeID: video.id))
        }
        .onDisappear { remote.pause() }
        .sheet(isPresented: $showsSources) { LyricsSourcesSheet().environment(lyrics) }
        .sheet(item: $held) { line in LineSheet(line: line, notes: lyrics.notes[line.id] ?? [], canLoop: false) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { if case .success(let url) = $0 { lyrics.importFile(url) } }
        .alert("Lyrics", isPresented: Binding(get: { lyrics.errorMessage != nil }, set: { if !$0 { lyrics.errorMessage = nil } })) {} message: { Text(lyrics.errorMessage ?? "") }
    }

    private func step(_ by: Int) { if queue.videos.indices.contains(index + by) { index += by } }

    private var bar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(video.identity.title).font(.headline).lineLimit(2)
            Text(video.identity.artist).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            HStack {
                Button("Previous", systemImage: "backward.fill") { step(-1) }.disabled(index == 0)
                Spacer()
                Button(remote.isPlaying ? "Pause" : "Play", systemImage: remote.isPlaying ? "pause.fill" : "play.fill") { remote.toggle() }.font(.title2)
                Spacer()
                Button("Next", systemImage: "forward.fill") { step(1) }.disabled(index >= queue.videos.count - 1)
                Spacer()
                Menu("Lyrics options", systemImage: "ellipsis") {
                    Button("Lyrics sources and timing", systemImage: "quote.bubble") { showsSources = true }
                    Button("Import lyrics file", systemImage: "doc.badge.plus") { importing = true }
                }
                Spacer()
                Button("Close", systemImage: "chevron.down") { dismiss() }
            }.labelStyle(.iconOnly).buttonStyle(.plain).frame(minHeight: 44)
        }
    }

    @ViewBuilder private func words(size: CGFloat) -> some View {
        if let result = lyrics.current {
            LyricsView(document: result.document, credits: lyrics.credits, offset: lyrics.offset, fontSize: size, noted: Set(lyrics.notes.keys), time: { remote.currentTime }, isPlaying: remote.isPlaying, hold: { held = $0 }) { remote.seek(to: $0) }.id(result.id)
        } else if lyrics.phase == .missing {
            VStack(spacing: 12) { Text("No lyrics found").font(.title3.bold()); Button("Import lyrics") { importing = true }.buttonStyle(.bordered) }
        } else { ProgressView("Finding lyrics").tint(.white) }
    }
}

/// Talks to the page that holds YouTube's IFrame player.
@MainActor @Observable
final class YouTubeRemote: NSObject, WKScriptMessageHandler {
    private(set) var isPlaying = false
    private(set) var problem: String?
    @ObservationIgnored weak var web: WKWebView?
    @ObservationIgnored var onEnd: () -> Void = {}
    @ObservationIgnored private var time = 0.0
    @ObservationIgnored private var stamp = Date.now
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var wanted: String?

    /// The page reports a few times a second; the moments between are filled in.
    var currentTime: Double { isPlaying ? time + min(1, Date.now.timeIntervalSince(stamp)) : time }

    func load(_ id: String) {
        guard id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }) else { return }
        wanted = id; problem = nil; time = 0
        if isReady { run("player.loadVideoById('\(id)')") }
    }
    func toggle() { run(isPlaying ? "player.pauseVideo()" : "player.playVideo()") }
    func pause() { run("player.pauseVideo()") }
    func seek(to seconds: Double) { time = max(0, seconds); stamp = .now; run("player.seekTo(\(max(0, seconds)), true); player.playVideo()") }
    private func run(_ script: String) { web?.evaluateJavaScript("if (window.player && player.playVideo) { \(script) }; null") }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["kind"] as? String else { return }
        switch kind {
        case "ready":
            isReady = true
            if let wanted { load(wanted) }
        case "time":
            time = body["value"] as? Double ?? time; stamp = .now
        case "state":
            let state = body["value"] as? Int ?? -1
            isPlaying = state == 1
            if state == 0 { onEnd() }
        case "error":
            let code = body["value"] as? Int ?? 0
            problem = [101, 150].contains(code) ? "The owner of this video doesn't allow it to play in other apps." : code == 100 ? "This video was removed or is private." : "YouTube could not play this video (error \(code))."
        default: break
        }
    }

    static let page = """
    <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="strict-origin-when-cross-origin">
    <style>html,body,#player{margin:0;width:100%;height:100%;background:#000;border:0}</style></head><body><div id="player"></div>
    <script>
    const tell = (kind, value) => webkit.messageHandlers.gmusic.postMessage({kind, value});
    var player;
    function onYouTubeIframeAPIReady() {
      player = new YT.Player('player', {width:'100%', height:'100%', playerVars:{playsinline:1, rel:0, origin:location.origin}, events:{
        onReady:() => tell('ready', 0), onStateChange:e => { tell('time', player.getCurrentTime()); tell('state', e.data) }, onError:e => tell('error', e.data)}});
      setInterval(() => { if (player.getCurrentTime) tell('time', player.getCurrentTime() || 0) }, 250);
    }
    </script><script src="https://www.youtube.com/iframe_api"></script></body></html>
    """
}

struct YouTubeWebView: UIViewRepresentable {
    let remote: YouTubeRemote

    func makeUIView(context: Context) -> WKWebView {
        let setup = WKWebViewConfiguration()
        setup.allowsInlineMediaPlayback = true
        setup.mediaTypesRequiringUserActionForPlayback = []
        setup.userContentController.add(remote, name: "gmusic")
        let web = WKWebView(frame: .zero, configuration: setup)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        remote.web = web
        // YouTube asks apps to identify themselves with an https address made from their bundle identifier.
        let name = (Bundle.main.bundleIdentifier ?? "com.example.gmusic").lowercased()
        web.loadHTMLString(YouTubeRemote.page, baseURL: URL(string: "https://\(name)"))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
    static func dismantleUIView(_ web: WKWebView, coordinator: ()) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "gmusic")
        web.stopLoading()
    }
}
