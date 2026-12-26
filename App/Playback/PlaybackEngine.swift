import AVFoundation
import MediaPlayer
import MusicKit
import Observation
import LyricsKit

/// One player for every source. The song is always the clock; the video follows it and is silent
/// unless the listener asks for the video's own sound.
@MainActor @Observable
final class PlaybackEngine {
    private(set) var track: Track?
    private(set) var queue: [Track] = []
    private(set) var isPlaying = false
    private(set) var duration = 0.0
    private(set) var backdrop: BackdropDecision?
    private(set) var usesVideoSound = false
    var errorMessage: String?

    @ObservationIgnored let videoPlayer = AVPlayer()
    @ObservationIgnored private let songPlayer = AVPlayer()
    @ObservationIgnored private let apple = ApplicationMusicPlayer.shared
    @ObservationIgnored private var timer: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var videoLength = 0.0

    init() {
        videoPlayer.isMuted = true
        videoPlayer.preventsDisplaySleepDuringVideoPlayback = false
        // Leaves the silent video out of AirPlay, so only the song is sent to speakers.
        videoPlayer.allowsExternalPlayback = false
        timer = songPlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        setUpRemoteCommands()
        // Apple Music can be paused from Control Center, so its state is read back.
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                if self.isAppleMusic { self.isPlaying = self.apple.state.playbackStatus == .playing }
            }
        }
    }

    var isAppleMusic: Bool { track?.origin == .appleMusic }

    /// Read this inside a TimelineView; it is exact at the moment it is called.
    var currentTime: Double {
        if isAppleMusic { return apple.playbackTime }
        let time = songPlayer.currentTime().seconds
        return time.isFinite ? time : 0
    }

    // MARK: Transport

    func play(_ track: Track, queue: [Track]) {
        self.queue = queue
        load(track)
        resume()
    }

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        guard track != nil else { return }
        if isAppleMusic {
            Task {
                do { try await apple.play(); isPlaying = true }
                catch { isPlaying = false; errorMessage = "Apple Music could not play this song. \(error.localizedDescription)" }
            }
            return
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { errorMessage = "Audio could not start. \(error.localizedDescription)" }
        songPlayer.play()
        isPlaying = true
        followVideo(jump: true)
        updateNowPlaying()
    }

    func pause() {
        if isAppleMusic { apple.pause() } else { songPlayer.pause() }
        videoPlayer.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func seek(to seconds: Double) {
        let target = max(0, duration > 0 ? min(seconds, duration - 0.05) : seconds)
        if isAppleMusic { apple.playbackTime = target; return }
        songPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.followVideo(jump: true); self?.updateNowPlaying() }
        }
    }

    func skip(_ step: Int) {
        if step < 0, currentTime > 3 { seek(to: 0); return }
        guard let track, let index = queue.firstIndex(where: { $0.id == track.id }) else { return }
        guard queue.indices.contains(index + step) else { if step < 0 { seek(to: 0) } else { pause() }; return }
        play(queue[index + step], queue: queue)
    }

    /// Called after a video or an animated cover is attached to the song that is playing.
    func refresh(_ updated: Track) {
        guard updated.id == track?.id else { return }
        track = updated
        loadVideo(for: updated)
        if isPlaying { followVideo(jump: true) }
    }

    func setVideoSound(_ on: Bool) {
        guard backdrop == .synced else { return }
        usesVideoSound = on
        videoPlayer.isMuted = !on
        songPlayer.isMuted = on
    }

    // MARK: Loading

    private func load(_ new: Track) {
        songPlayer.pause(); apple.pause()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        track = new
        duration = new.duration ?? 0
        usesVideoSound = false
        videoPlayer.isMuted = true
        songPlayer.isMuted = false

        if new.origin == .appleMusic {
            songPlayer.replaceCurrentItem(with: nil)
        } else if let url = MediaFolder.file(new.audioFile) {
            let item = AVPlayerItem(url: url)
            songPlayer.replaceCurrentItem(with: item)
            endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.skip(1) }
            }
        }
        loadVideo(for: new)
    }

    private func loadVideo(for track: Track) {
        guard let url = MediaFolder.file(track.videoFile) else {
            backdrop = nil; videoPlayer.replaceCurrentItem(with: nil); return
        }
        let decision = BackdropRules.decide(audio: track.origin, video: .localFile)
        backdrop = decision
        guard decision == .synced else { videoPlayer.replaceCurrentItem(with: nil); return }
        let asset = AVURLAsset(url: url)
        videoLength = 0
        videoPlayer.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        Task {
            let length = (try? await asset.load(.duration).seconds) ?? 0
            guard self.track?.videoFile == track.videoFile else { return }
            videoLength = length
            followVideo(jump: true)
        }
    }

    // MARK: Keeping the silent video in step

    private func followVideo(jump: Bool = false) {
        guard backdrop == .synced, videoLength > 0, videoPlayer.currentItem != nil else { return }
        // A video shorter than the song loops.
        let target = currentTime.truncatingRemainder(dividingBy: videoLength)
        let drift = videoPlayer.currentTime().seconds - target
        if jump || !drift.isFinite || abs(drift) > 0.6 {
            videoPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            videoPlayer.rate = isPlaying ? 1 : 0
        } else if isPlaying {
            // Small errors are closed by a slight speed change, so the picture never jumps.
            videoPlayer.rate = abs(drift) > 0.05 && !usesVideoSound ? Float(min(1.1, max(0.9, 1 - drift * 0.4))) : 1
        }
    }

    private func tick() {
        if let seconds = songPlayer.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 { duration = seconds }
        let playing = songPlayer.timeControlStatus != .paused
        if !isAppleMusic, songPlayer.currentItem != nil, playing != isPlaying {
            // A phone call or unplugged headphones paused the song without going through our buttons.
            isPlaying = playing
            if !playing { videoPlayer.pause() }
        }
        followVideo()
    }

    // MARK: Lock Screen and Control Center (Apple Music does its own)

    private func updateNowPlaying() {
        guard let track, !isAppleMusic else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let url = MediaFolder.file(track.coverFile), let image = UIImage(contentsOfFile: url.path) {
            info[MPMediaItemPropertyArtwork] = Self.artwork(image)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// The system asks for the picture on a background thread, so this must not belong to the main actor.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlaybackEngine) -> Void) {
            command.addTarget { [weak self] _ in
                Task { @MainActor in if let self, !self.isAppleMusic { action(self) } }
                return .success
            }
        }
        on(center.playCommand) { $0.resume() }
        on(center.pauseCommand) { $0.pause() }
        on(center.togglePlayPauseCommand) { $0.togglePlay() }
        on(center.nextTrackCommand) { $0.skip(1) }
        on(center.previousTrackCommand) { $0.skip(-1) }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(to: position) }
            return .success
        }
    }
}
