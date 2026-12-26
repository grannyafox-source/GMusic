import Foundation

public enum AudioOrigin: String, Codable, Sendable { case localFile, appleMusic, spotify, youtube }
public enum VideoOrigin: String, Codable, Sendable { case localFile, youtube }

public enum BackdropDecision: Equatable, Sendable {
    /// Full-screen behind the lyrics, muted, kept in step with the song.
    case synced
    /// Not allowed behind the lyrics. The text is shown to the user.
    case blocked(String)
}

/// Which video may sit behind which audio. The rules come from each service's developer terms,
/// so they live in one tested place and not in the views.
public enum BackdropRules {
    public static func decide(audio: AudioOrigin, video: VideoOrigin) -> BackdropDecision {
        switch (audio, video) {
        case (.localFile, .localFile):
            return .synced
        case (_, .youtube):
            return .blocked("YouTube videos must keep their own sound and stay uncovered, so they open in the YouTube player.")
        case (.spotify, _):
            return .blocked("Spotify does not allow its music to be synchronized with video.")
        case (.appleMusic, _):
            return .blocked("Apple does not allow Apple Music songs to be synchronized with other content.")
        case (.youtube, .localFile):
            return .blocked("YouTube sound cannot play apart from its own video.")
        }
    }
}
