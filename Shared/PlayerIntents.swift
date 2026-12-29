import AppIntents

/// The app fills this in when it starts. The buttons run inside the app, even when they are tapped on a widget.
enum PlayerCommands {
    enum Command { case toggle, next, previous }
    @MainActor static var run: ((Command) -> Void)?
}

struct TogglePlayIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause GMusic"
    @MainActor func perform() async throws -> some IntentResult { PlayerCommands.run?(.toggle); return .result() }
}
struct NextSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Song in GMusic"
    @MainActor func perform() async throws -> some IntentResult { PlayerCommands.run?(.next); return .result() }
}
struct PreviousSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous Song in GMusic"
    @MainActor func perform() async throws -> some IntentResult { PlayerCommands.run?(.previous); return .result() }
}
