import ActivityKit
import SwiftUI
import UIKit
import WidgetKit
import LyricsKit

/// Tells the widgets and the Live Activity what is playing.
@MainActor @Observable
final class LiveUpdates {
    var showsActivity = UserDefaults.standard.object(forKey: "live.on") as? Bool ?? true { didSet { UserDefaults.standard.set(showsActivity, forKey: "live.on"); last = nil } }
    var showsLyrics = UserDefaults.standard.object(forKey: "live.lyrics") as? Bool ?? true { didSet { UserDefaults.standard.set(showsLyrics, forKey: "live.lyrics"); last = nil } }
    private(set) var problem: String?

    @ObservationIgnored private let player: PlaybackEngine
    @ObservationIgnored private let lyrics: LyricsController
    @ObservationIgnored private var activity: Activity<PlayerActivity>?
    @ObservationIgnored private var last: PlayerState?
    @ObservationIgnored private var written: PlayerState?
    @ObservationIgnored private var writtenLyrics: String?
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var artFor: String?

    init(player: PlaybackEngine, lyrics: LyricsController) {
        self.player = player; self.lyrics = lyrics
        Task {
            // Left over from a time the app was closed while it was playing.
            for old in Activity<PlayerActivity>.activities { await old.end(nil, dismissalPolicy: .immediate) }
            while !Task.isCancelled { await update(); try? await Task.sleep(for: .milliseconds(200)) }
        }
    }

    private func update() async {
        guard let track = player.track else { return }
        let now = player.currentTime, document = lyrics.current?.document, time = now - lyrics.offset
        let index = document.flatMap { $0.level > .unsynced ? $0.activeLine(at: time, lead: 0.25) : nil }
        let line = index.flatMap { i in document.map { $0.lines[i].text } }, next = document.flatMap { d in d.level > .unsynced ? (index.map { $0 + 1 } ?? 0) : nil }.flatMap { i in document.flatMap { $0.lines.indices.contains(i) ? $0.lines[i].text : nil } }
        // Long lines are cut, because a Live Activity may only carry 4 KB.
        var state = PlayerState(songID: track.id.uuidString, title: String(track.title.prefix(120)), artist: String(track.artist.prefix(120)), isPlaying: player.isPlaying,
                                started: Date.now.addingTimeInterval(-now), position: now, duration: max(1, player.duration), line: line.map { String($0.prefix(200)) }, nextLine: next.map { String($0.prefix(200)) })
        if let last, state.isPlaying == last.isPlaying, abs(state.started.timeIntervalSince(last.started)) < 0.8 || !state.isPlaying && abs(state.position - last.position) < 0.8 {
            state.started = last.started; state.position = last.position // Small wobbles are not news.
        }
        await saveArt(track)
        saveForWidgets(state, document)
        guard state != last else { if state.isPlaying == false { await endIfForgotten() }; return }
        last = state
        pausedAt = state.isPlaying ? nil : pausedAt ?? .now
        await show(state)
    }

    // MARK: Widgets

    /// Widgets get the whole list of lines once, so they can follow the song without being woken for each one.
    private func saveForWidgets(_ state: PlayerState, _ document: LyricsDocument?) {
        var plain = state
        plain.line = nil; plain.nextLine = nil
        guard plain != written || writtenLyrics != lyrics.current?.id else { return }
        written = plain; writtenLyrics = lyrics.current?.id
        let lines = (document?.lines ?? []).compactMap { line in line.start.map { SharedStore.TimedLine(time: max(0, $0 + lyrics.offset), text: line.text) } }
        SharedStore.write(.init(state: state, lines: lines))
        WidgetCenter.shared.reloadAllTimelines()
    }
    private func saveArt(_ track: Track) async {
        guard artFor != track.id.uuidString, let file = SharedStore.artFile(track.id.uuidString), let folder = SharedStore.folder else { return }
        artFor = track.id.uuidString
        guard let cover = try? await ArtworkMaker.cover(of: track), let small = await cover.byPreparingThumbnail(ofSize: CGSize(width: 300, height: 300)) else { return }
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent.hasPrefix("art-") && old != file { try? FileManager.default.removeItem(at: old) }
        try? small.jpegData(compressionQuality: 0.8)?.write(to: file, options: .atomic)
        written = nil
    }

    // MARK: Live Activity

    private func show(_ state: PlayerState) async {
        guard showsActivity else { await end(); return }
        var shown = state
        if !showsLyrics { shown.line = nil }
        shown.nextLine = nil
        let content = ActivityContent(state: shown, staleDate: state.isPlaying ? state.span.upperBound.addingTimeInterval(30) : nil)
        if let activity, activity.activityState == .active || activity.activityState == .stale { await activity.update(content); return }
        activity = nil
        // iOS only lets an app start one while it is on screen.
        guard state.isPlaying, UIApplication.shared.applicationState == .active else { last = nil; return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { problem = "Live Activities are off for GMusic. Turn them on in the Settings app."; return }
        do { activity = try Activity.request(attributes: PlayerActivity(), content: content); problem = nil }
        catch { problem = "The Live Activity could not start. \(error.localizedDescription)" }
    }
    private func endIfForgotten() async { if let pausedAt, Date.now.timeIntervalSince(pausedAt) > 600 { await end() } }
    private func end() async { if let activity { self.activity = nil; await activity.end(nil, dismissalPolicy: .immediate) } }
}

struct WidgetsSection: View {
    @Environment(LiveUpdates.self) private var live
    var body: some View {
        @Bindable var live = live
        Section {
            Toggle("Live Activity while playing", isOn: $live.showsActivity)
            Toggle("Show lyrics in it", isOn: $live.showsLyrics).disabled(!live.showsActivity)
            LabeledContent("Widgets", value: SharedStore.folder == nil ? "Not connected" : "Connected")
            if let problem = live.problem { Label(problem, systemImage: "exclamationmark.triangle").font(.footnote) }
        } header: { Text("Widgets and Live Activities") } footer: {
            Text(SharedStore.folder == nil
                 ? "The widgets can't read the current song, because the signing tool left out the App Group this app needs. The Live Activity still works, but without the cover."
                 : "Hold an empty spot on your Home Screen or Lock Screen to add a widget.")
        }
        Section {
            DisclosureGroup("GMusic in CarPlay") {
                Text("A full GMusic app in CarPlay is not possible with a free Apple certificate. Apple has to approve each app for it, and that needs a paid developer account.")
                Text("What does work, with iOS 26 or later: open Settings, General, CarPlay, choose your car, then Widgets, and add a GMusic widget. The Live Activity also appears in CarPlay by itself.")
                Text("Your car's own Now Playing screen also shows the song and its buttons.")
            }
        }
    }
}

/// Where the user's own Lyrica server is.
struct LyricaSection: View {
    @AppStorage("lyrica.address") private var address = ""
    @State private var result: String?
    @State private var isTesting = false
    var body: some View {
        Section {
            TextField("192.168.1.20:9999", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of: address) { result = nil }
            Button("Test the connection") {
                isTesting = true
                Task {
                    do {
                        let found = try await LyricaProvider(address: address).lyrics(for: TrackIdentity(title: "Bohemian Rhapsody", artist: "Queen", duration: 354))
                        result = found.isEmpty ? "The server answered, but found no lyrics for the test song." : "It works. \(found.map(\.providerName).joined(separator: ", "))."
                    } catch { result = "No answer. Check that Lyrica is running and that the iPhone is on the same Wi-Fi. \(error.localizedDescription)" }
                    isTesting = false
                }
            }.disabled(isTesting || LyricaProvider.url(address) == nil)
            if let result { Text(result).font(.footnote) }
        } header: { Text("Lyrica server (optional)") } footer: {
            Text("Lyrica is a free program for your PC that can add Genius words and more sources. Start it there, then enter the PC's address with :9999 after it. Your iPhone and PC must be on the same Wi-Fi.")
        }
    }
}
