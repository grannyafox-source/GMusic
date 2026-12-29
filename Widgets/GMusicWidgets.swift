import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct GMusicWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        LyricsWidget()
        PlayerLiveActivity()
        PlayControl()
    }
}

// MARK: Home Screen, Lock Screen, StandBy and CarPlay

struct PlayerEntry: TimelineEntry { var date: Date; var state: PlayerState? }

struct PlayerTimeline: TimelineProvider {
    /// Lyrics need an entry for every line; the other widget only changes with the song.
    var followsLines = false
    private static let sample = PlayerState(songID: "", title: "Song title", artist: "Artist", isPlaying: false, started: .now, position: 40, duration: 200, line: "The line being sung", nextLine: "The line after it")

    func placeholder(in context: Context) -> PlayerEntry { PlayerEntry(date: .now, state: Self.sample) }
    func getSnapshot(in context: Context, completion: @escaping (PlayerEntry) -> Void) {
        completion(PlayerEntry(date: .now, state: SharedStore.read()?.state ?? (context.isPreview ? Self.sample : nil)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<PlayerEntry>) -> Void) {
        guard let saved = SharedStore.read() else { completion(Timeline(entries: [PlayerEntry(date: .now, state: nil)], policy: .never)); return }
        let state = saved.state, now = Date.now
        guard state.isPlaying else { completion(Timeline(entries: [PlayerEntry(date: now, state: state)], policy: .never)); return }
        var entries: [PlayerEntry] = []
        if followsLines {
            let position = now.timeIntervalSince(state.started), first = max(0, (saved.lines.lastIndex { $0.time <= position }) ?? 0)
            for i in saved.lines.indices.dropFirst(first).prefix(80) {
                var step = state
                step.line = saved.lines[i].time <= position || i > first ? saved.lines[i].text : nil
                step.nextLine = i + 1 < saved.lines.count ? saved.lines[i + 1].text : nil
                entries.append(PlayerEntry(date: max(now, state.started.addingTimeInterval(saved.lines[i].time)), state: step))
            }
        }
        if entries.isEmpty { entries = [PlayerEntry(date: now, state: state)] }
        // If the app is closed mid-song, the widget stops claiming that something is playing.
        var ended = state
        ended.isPlaying = false; ended.position = state.duration; ended.line = nil; ended.nextLine = nil
        entries.append(PlayerEntry(date: max(now.addingTimeInterval(1), state.span.upperBound.addingTimeInterval(20)), state: ended))
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NowPlaying", provider: PlayerTimeline()) { entry in NowPlayingWidgetView(state: entry.state).containerBackground(for: .widget) { Backdrop(state: entry.state) } }
            .configurationDisplayName("Now Playing").description("The current song with play and skip buttons.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}
struct LyricsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Lyrics", provider: PlayerTimeline(followsLines: true)) { entry in LyricsWidgetView(state: entry.state).containerBackground(for: .widget) { Backdrop(state: entry.state) } }
            .configurationDisplayName("Lyrics").description("The line being sung, and the next one.")
            .supportedFamilies([.systemMedium, .systemLarge, .accessoryRectangular])
    }
}

private struct Art: View {
    let state: PlayerState?
    var body: some View {
        if let state, let url = SharedStore.artFile(state.songID), let image = UIImage(contentsOfFile: url.path) { Image(uiImage: image).resizable().scaledToFill() }
        else { ZStack { Color.orange; Image(systemName: "music.note").foregroundStyle(.white) } }
    }
}
private struct Backdrop: View {
    let state: PlayerState?
    var body: some View { ZStack { Color.black; Art(state: state).blur(radius: 30).opacity(0.55) }.clipped() }
}
private struct PlayButton: View {
    let isPlaying: Bool
    var body: some View {
        Button(intent: TogglePlayIntent()) { Image(systemName: isPlaying ? "pause.fill" : "play.fill").frame(minWidth: 32, minHeight: 32) }
            .buttonStyle(.plain).accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}
private struct SkipButton: View {
    var isNext = true
    var body: some View {
        Group {
            if isNext { Button(intent: NextSongIntent()) { Image(systemName: "forward.fill").frame(minWidth: 32, minHeight: 32) }.accessibilityLabel("Next") }
            else { Button(intent: PreviousSongIntent()) { Image(systemName: "backward.fill").frame(minWidth: 32, minHeight: 32) }.accessibilityLabel("Previous") }
        }.buttonStyle(.plain)
    }
}
private struct Bar: View {
    let state: PlayerState
    var body: some View {
        if state.isPlaying { ProgressView(timerInterval: state.span, countsDown: false, label: {}, currentValueLabel: {}).tint(.white) }
        else { ProgressView(value: min(state.position, state.duration), total: max(1, state.duration)).tint(.white) }
    }
}

struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let state: PlayerState?

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack { AccessoryWidgetBackground(); PlayButton(isPlaying: state?.isPlaying == true).font(.title2) }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text(state?.title ?? "GMusic").font(.headline)
                Text(state?.artist ?? "Nothing playing")
                if let state { Bar(state: state) }
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(spacing: 14) {
                Art(state: state).frame(width: 108, height: 108).clipShape(.rect(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(state?.title ?? "Nothing playing").font(.headline)
                    Text(state?.artist ?? "Open GMusic to start").font(.subheadline).foregroundStyle(.white.opacity(0.75))
                    Spacer(minLength: 0)
                    if let state { Bar(state: state) }
                    HStack { SkipButton(isNext: false); Spacer(); PlayButton(isPlaying: state?.isPlaying == true).font(.title); Spacer(); SkipButton() }.font(.title3)
                }.lineLimit(1)
            }.foregroundStyle(.white)
        default:
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top) { Art(state: state).frame(width: 58, height: 58).clipShape(.rect(cornerRadius: 9)); Spacer(); PlayButton(isPlaying: state?.isPlaying == true).font(.title) }
                Spacer(minLength: 0)
                Text(state?.title ?? "Nothing playing").font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                Text(state?.artist ?? "Open GMusic").font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }.foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

struct LyricsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let state: PlayerState?
    var body: some View {
        if family == .accessoryRectangular {
            Text(state?.line ?? state?.title ?? "GMusic").font(.headline).lineLimit(3).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Art(state: state).frame(width: 30, height: 30).clipShape(.rect(cornerRadius: 6)); Text(state.map { "\($0.title), \($0.artist)" } ?? "Nothing playing").font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1); Spacer(); PlayButton(isPlaying: state?.isPlaying == true) }
                Spacer(minLength: 0)
                Text(state?.line ?? (state?.isPlaying == true ? "♪" : "Lyrics appear here while a song plays")).font(family == .systemLarge ? .largeTitle.bold() : .title3.bold()).minimumScaleFactor(0.6).contentTransition(.opacity)
                if let next = state?.nextLine { Text(next).font(family == .systemLarge ? .title2.bold() : .subheadline.bold()).foregroundStyle(.white.opacity(0.45)).lineLimit(2) }
                Spacer(minLength: 0)
            }.foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: Live Activity

struct PlayerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PlayerActivity.self) { context in
            LiveView(state: context.state).activityBackgroundTint(.black.opacity(0.55)).activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Art(state: state).frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 10)) }
                DynamicIslandExpandedRegion(.center) { VStack(alignment: .leading) { Text(state.title).font(.headline); Text(state.artist).font(.caption).foregroundStyle(.secondary) }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
                DynamicIslandExpandedRegion(.trailing) { PlayButton(isPlaying: state.isPlaying).font(.title2) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        if let line = state.line { Text(line).font(.headline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
                        HStack { SkipButton(isNext: false); Bar(state: state); SkipButton() }
                    }
                }
            } compactLeading: { Art(state: state).frame(width: 24, height: 24).clipShape(.rect(cornerRadius: 5)) }
            compactTrailing: { Image(systemName: state.isPlaying ? "waveform" : "pause.fill").foregroundStyle(.orange) }
            minimal: { Image(systemName: state.isPlaying ? "waveform" : "pause.fill").foregroundStyle(.orange) }
        }
        // The small size is what CarPlay and Apple Watch show.
        .supplementalActivityFamilies([.small])
    }
}

private struct LiveView: View {
    @Environment(\.activityFamily) private var family
    let state: PlayerState
    var body: some View {
        if family == .small {
            HStack(spacing: 8) {
                Art(state: state).frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 8))
                VStack(alignment: .leading) { Text(state.title).font(.headline); Text(state.line ?? state.artist).font(.caption).foregroundStyle(.secondary) }.lineLimit(1)
                Spacer(minLength: 0)
            }.padding(8)
        } else {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Art(state: state).frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 9))
                    VStack(alignment: .leading) { Text(state.title).font(.headline); Text(state.artist).font(.subheadline).foregroundStyle(.white.opacity(0.75)) }.lineLimit(1)
                    Spacer(minLength: 0)
                    SkipButton(isNext: false); PlayButton(isPlaying: state.isPlaying).font(.title2); SkipButton()
                }
                if let line = state.line { Text(line).font(.title3.bold()).lineLimit(2).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading).contentTransition(.opacity) }
                Bar(state: state)
            }.padding(16).foregroundStyle(.white)
        }
    }
}

// MARK: Control Center

struct PlayControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "PlayControl") { ControlWidgetButton(action: TogglePlayIntent()) { Label("GMusic", systemImage: "playpause.fill") } }
            .displayName("Play or Pause").description("Plays or pauses GMusic.")
    }
}
