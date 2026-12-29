import AVFoundation
import LyricsKit

/// Plays Dolby files through AVPlayer, which is the only route iOS gives apps to its own Dolby Atmos renderer.
/// The audio engine would only decode the plain channels underneath and lose the placed sounds.
@MainActor
final class AtmosDeck {
    private let player = AVPlayer()
    private var target: Double?
    var onEnd: () -> Void = {}
    private var watcher: NSObjectProtocol?

    init() { player.automaticallyWaitsToMinimizeStalling = false }

    var time: Double { let now = target ?? player.currentTime().seconds; return now.isFinite ? now : 0 }
    var isMuted: Bool { get { player.isMuted } set { player.isMuted = newValue } }
    private var url: URL?

    func load(_ url: URL, at seconds: Double) {
        if self.url != url || player.currentItem == nil {
            self.url = url
            let item = AVPlayerItem(url: url)
            item.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
            if let watcher { NotificationCenter.default.removeObserver(watcher) }
            watcher = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.onEnd() } }
            player.replaceCurrentItem(with: item)
        }
        target = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 48000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
            Task { @MainActor in if done { self?.target = nil } }
        }
    }
    func play() { player.play() }
    func pause() { player.pause() }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil); url = nil; target = nil }

    /// What the file holds, read from its own description of the sound.
    nonisolated static func kind(of url: URL) async -> SoundKind {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first, let formats = try? await track.load(.formatDescriptions) else { return .standard }
        for format in formats {
            let type = CMFormatDescriptionGetMediaSubType(format)
            guard type == kAudioFormatEnhancedAC3 || type == kAudioFormatAC3 else { continue }
            let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
            if let data = atoms?["dec3"] as? Data ?? (atoms?["dec3"] as? [Data])?.first { return SoundKind.fromDEC3(data).kind }
            return .dolby
        }
        return .standard
    }
}
