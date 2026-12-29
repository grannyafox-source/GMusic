import AVFoundation
import MediaPlayer
import MusicKit
import Observation
import UIKit
import LyricsKit

/// One player for every source. The song is always the clock; the video follows it and is silent
/// unless the listener asks for the video's own sound.
@MainActor @Observable
final class PlaybackEngine {
    enum Repeat: String { case off, all, one }
    enum Blend: String, CaseIterable, Identifiable { case off = "Off", crossfade = "Crossfade", automix = "AutoMix"; var id: Self { self } }

    private(set) var track: Track?
    private(set) var queue: [Track] = []
    private(set) var isPlaying = false
    private(set) var duration = 0.0
    private(set) var backdrop: BackdropDecision?
    private(set) var usesVideoSound = false
    private(set) var mixNote: String?
    var errorMessage: String?

    var repeats = Repeat(rawValue: UserDefaults.standard.string(forKey: "play.repeat") ?? "") ?? .off { didSet { UserDefaults.standard.set(repeats.rawValue, forKey: "play.repeat"); planNext() } }
    private(set) var isShuffled = false
    /// A section that plays over and over.
    var loop: ClosedRange<Double>?
    /// Set while the listener has marked a loop's start but not its end.
    var loopStart: Double?

    var blend = Blend(rawValue: UserDefaults.standard.string(forKey: "sound.blend") ?? "") ?? .off { didSet { UserDefaults.standard.set(blend.rawValue, forKey: "sound.blend"); planNext() } }
    var fadeSeconds = UserDefaults.standard.object(forKey: "sound.fade") as? Double ?? 6 { didSet { UserDefaults.standard.set(fadeSeconds, forKey: "sound.fade"); planNext() } }
    var surround = UserDefaults.standard.bool(forKey: "sound.surround") { didSet { UserDefaults.standard.set(surround, forKey: "sound.surround"); if surround != oldValue { reload(at: currentTime) } } }
    /// Off sends Dolby files through the audio engine instead, where the equalizer works but the Atmos layer is lost.
    var dolby = UserDefaults.standard.object(forKey: "sound.dolby") as? Bool ?? true { didSet { UserDefaults.standard.set(dolby, forKey: "sound.dolby"); if dolby != oldValue { let now = time(of: oldValue); reload(at: now) } } }

    @ObservationIgnored let videoPlayer = AVPlayer()
    @ObservationIgnored private let graph = SongGraph()
    @ObservationIgnored private let atmos = AtmosDeck()
    @ObservationIgnored private let videoSound = VideoSound()
    @ObservationIgnored private let apple = ApplicationMusicPlayer.shared
    @ObservationIgnored private var original: [Track] = []
    @ObservationIgnored private var videoLength = 0.0
    @ObservationIgnored private var plan: (next: Track, mix: MixPlan)?
    @ObservationIgnored private var planning: Task<Void, Never>?
    @ObservationIgnored private var beats = 0
    @ObservationIgnored private var wasInterrupted = false

    init() {
        videoPlayer.isMuted = true
        videoPlayer.preventsDisplaySleepDuringVideoPlayback = false
        // Leaves the silent video out of AirPlay, so only the song is sent to speakers.
        videoPlayer.allowsExternalPlayback = false
        graph.onEnd = { [weak self] in self?.songEnded() }
        graph.onHandover = { [weak self] in self?.handOver() }
        atmos.onEnd = { [weak self] in self?.songEnded() }
        EqualizerEngine.shared.follow { [graph, videoSound] curve in graph.setEqualizer(curve); videoSound.set(curve) }
        // Tells iOS that this app has more than stereo to offer, so headphones and speakers can switch over.
        try? AVAudioSession.sharedInstance().setSupportsMultichannelContent(true)
        setUpRemoteCommands()
        watchSystem()
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(30))
                guard let self else { return }
                self.tick()
            }
        }
    }

    var isAppleMusic: Bool { track?.origin == .appleMusic }
    /// True while iOS itself renders the song's Dolby sound.
    var usesDolby: Bool { dolby && track?.isDolby == true }
    private func time(of dolby: Bool) -> Double { dolby && track?.isDolby == true ? atmos.time : graph.time }

    /// Read this inside a TimelineView; it is exact at the moment it is called.
    var currentTime: Double { isAppleMusic ? apple.playbackTime : usesDolby ? atmos.time : graph.time }

    // MARK: Transport

    func play(_ track: Track, queue: [Track]) {
        original = queue.filter { !$0.isMissing }
        isShuffled = false
        self.queue = original
        load(track)
        resume()
    }
    func shuffle(_ tracks: [Track]) {
        let songs = tracks.filter { !$0.isMissing }
        guard let first = songs.randomElement() else { return }
        original = songs; isShuffled = true
        queue = [first] + songs.filter { $0.id != first.id }.shuffled()
        load(first); resume()
    }
    func toggleShuffle() {
        guard let track else { return }
        isShuffled.toggle()
        queue = isShuffled ? [track] + original.filter { $0.id != track.id }.shuffled() : original
        planNext()
    }
    func cycleRepeat() { repeats = repeats == .off ? .all : repeats == .all ? .one : .off }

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
            graph.outputDelay = AVAudioSession.sharedInstance().outputLatency
            if usesDolby { atmos.play() } else { try graph.play() }
            isPlaying = true
        } catch { isPlaying = false; errorMessage = "Audio could not start. \(error.localizedDescription)" }
        followVideo(jump: true)
        updateNowPlaying()
    }

    func pause() {
        if isAppleMusic { apple.pause() } else if usesDolby { atmos.pause() } else { graph.pause() }
        videoPlayer.pause()
        isPlaying = false
        updateNowPlaying()
        remember()
    }

    func seek(to seconds: Double) {
        let target = max(0, duration > 0 ? min(seconds, duration - 0.05) : seconds)
        if isAppleMusic { apple.playbackTime = target; return }
        reload(at: target)
    }

    func skip(_ step: Int) {
        if step < 0, currentTime > 3 { seek(to: 0); return }
        guard let next = neighbor(step) else { if step < 0 { seek(to: 0) } else { pause(); reload(at: 0) }; return }
        load(next); resume()
    }
    private func neighbor(_ step: Int) -> Track? {
        guard let track, let index = queue.firstIndex(where: { $0.id == track.id }) else { return nil }
        if queue.indices.contains(index + step) { return queue[index + step] }
        return repeats == .all && !queue.isEmpty ? queue[(index + step + queue.count) % queue.count] : nil
    }
    private func songEnded() {
        if let loop { seek(to: loop.lowerBound) }
        else if repeats == .one { seek(to: 0) }
        else { skip(1) }
    }

    /// Called after something is attached to the song that is playing.
    func refresh(_ updated: Track) {
        for i in queue.indices where queue[i].id == updated.id { queue[i] = updated }
        guard updated.id == track?.id else { return }
        let sameVideo = updated.videoFile == track?.videoFile, sameSong = updated.audioFile == track?.audioFile && updated.isDolby == track?.isDolby, now = currentTime
        track = updated
        if !sameSong { reload(at: now) }
        if !sameVideo { loadVideo(for: updated); if isPlaying { followVideo(jump: true) } }
    }

    func setVideoSound(_ on: Bool) {
        guard backdrop == .synced else { return }
        usesVideoSound = on
        videoPlayer.isMuted = !on
        graph.isMuted = on; atmos.isMuted = on
    }

    // MARK: Loops

    /// First tap marks the start, the second marks the end, the third clears it.
    func markLoop() {
        if loop != nil { loop = nil; loopStart = nil }
        else if let start = loopStart {
            loopStart = nil
            if currentTime > start + 0.5 { loop = start...currentTime; seek(to: start) }
        } else { loopStart = currentTime }
        planNext()
    }
    func loopSection(_ start: Double, _ end: Double) { loopStart = nil; loop = start...max(end, start + 0.5); seek(to: start); if !isPlaying { resume() }; planNext() }
    func clearLoop() { loop = nil; loopStart = nil; planNext() }

    // MARK: Loading

    private func load(_ new: Track) {
        apple.pause()
        show(new)
        if new.origin == .appleMusic { graph.stop(); atmos.stop(); return }
        reload(at: 0)
    }
    private func show(_ new: Track) {
        track = new
        duration = new.duration ?? 0
        loop = nil; loopStart = nil
        usesVideoSound = false
        videoPlayer.isMuted = true
        graph.isMuted = false; atmos.isMuted = false
        loadVideo(for: new)
        planNext()
    }
    private func reload(at seconds: Double) {
        guard let track, !isAppleMusic, let url = MediaFolder.file(track.audioFile) else { return }
        do {
            if usesDolby {
                graph.stop()
                atmos.load(url, at: seconds)
                if isPlaying { atmos.play() }
            } else {
                atmos.stop()
                duration = try graph.load(url, at: seconds, surround: surround)
                if isPlaying { try graph.play() }
            }
        } catch { isPlaying = false; errorMessage = "\(track.title) could not be opened. \(error.localizedDescription)" }
        followVideo(jump: true)
        updateNowPlaying()
        if plan == nil { planNext() }
    }

    private func loadVideo(for track: Track) {
        guard let url = MediaFolder.file(track.videoFile) else {
            backdrop = nil; videoPlayer.replaceCurrentItem(with: nil); return
        }
        let decision = BackdropRules.decide(audio: track.origin, video: .localFile)
        backdrop = decision
        guard decision == .synced else { videoPlayer.replaceCurrentItem(with: nil); return }
        let asset = AVURLAsset(url: url), item = AVPlayerItem(asset: asset)
        videoLength = 0
        videoPlayer.replaceCurrentItem(with: item)
        Task {
            item.audioMix = await videoSound.mix(for: asset)
            let length = (try? await asset.load(.duration).seconds) ?? 0
            guard self.track?.videoFile == track.videoFile else { return }
            videoLength = length
            followVideo(jump: true)
        }
    }

    // MARK: Mixing into the next song

    private func planNext() {
        planning?.cancel(); plan = nil; mixNote = nil
        guard blend != .off, !surround, repeats != .one, loop == nil, let track, track.origin == .localFile, let next = neighbor(1), next.id != track.id, next.audioFile != nil, !(dolby && (track.isDolby || next.isDolby)) else { return }
        let style = blend, seconds = fadeSeconds
        planning = Task {
            let length = track.duration ?? duration, nextLength = next.duration ?? 180
            var mix = MixPlan.make(from: nil, duration: length, to: nil, newDuration: nextLength)
            mix.length = min(seconds, length / 3, nextLength / 3); mix.outAt = max(0, length - mix.length)
            if style == .automix {
                let old = await BeatLibrary.shared.map(for: track), new = await BeatLibrary.shared.map(for: next)
                mix = MixPlan.make(from: old, duration: length, to: new, newDuration: nextLength)
            }
            guard !Task.isCancelled, self.track?.id == track.id else { return }
            plan = (next, mix)
            mixNote = style == .automix ? (mix.isBeatMatched ? "AutoMix: beats matched into \(next.title)" : "AutoMix: smooth fade into \(next.title)") : nil
        }
    }
    private func handOver() {
        guard let next = plan?.next else { return }
        show(next)
        duration = next.duration ?? duration
        followVideo(jump: true)
        updateNowPlaying()
    }

    // MARK: Clock

    private func tick() {
        beats += 1
        if isAppleMusic {
            if beats % 16 == 0 { isPlaying = apple.state.playbackStatus == .playing }
            return
        }
        guard isPlaying else { return }
        graph.step()
        let now = currentTime
        if let loop, now >= loop.upperBound { seek(to: loop.lowerBound); return }
        if let plan, !graph.isMixing, now >= plan.mix.outAt - 0.6, now < plan.mix.outAt - 0.1, let url = MediaFolder.file(plan.next.audioFile) { try? graph.beginMix(to: url, plan: plan.mix) }
        if beats % 16 == 0 { followVideo() }
        if beats % 200 == 0 { remember() }
    }

    /// Keeps the silent video in step.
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

    // MARK: Picking up where the listener left off

    private struct Place: Codable { var song: UUID; var queue: [UUID]; var time: Double }
    private func remember() {
        guard let track, track.origin == .localFile else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(Place(song: track.id, queue: queue.map(\.id), time: currentTime)), forKey: "play.place")
    }
    /// Brings back the last song, paused. Also lets a widget start music when the app was closed.
    func restore(from tracks: [Track]) {
        guard track == nil, let data = UserDefaults.standard.data(forKey: "play.place"), let place = try? JSONDecoder().decode(Place.self, from: data) else { return }
        let known = Dictionary(tracks.map { ($0.id, $0) }) { a, _ in a }
        guard let song = known[place.song], !song.isMissing else { return }
        original = place.queue.compactMap { known[$0] }.filter { !$0.isMissing }
        queue = original
        load(song)
        seek(to: place.time)
    }

    // MARK: Calls, headphones, route changes

    private func watchSystem() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let kind = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let resumes = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            MainActor.assumeIsolated {
                guard let self, !self.isAppleMusic else { return }
                if kind == .began { self.wasInterrupted = self.isPlaying; if self.isPlaying { self.pause() } }
                else if self.wasInterrupted, resumes { self.wasInterrupted = false; self.resume() }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated {
                guard let self else { return }
                self.graph.outputDelay = AVAudioSession.sharedInstance().outputLatency
                if reason == .oldDeviceUnavailable, self.isPlaying { self.pause() }
            }
        }
        // Switching outputs stops the audio engine, so the song is set up again where it was.
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: graph.configurationObject, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, !self.isAppleMusic, !self.usesDolby, self.track != nil { self.reload(at: self.currentTime) } }
        }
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
