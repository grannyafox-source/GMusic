import AVFoundation
import SwiftUI

/// Fills its space with the player's picture, without any controls.
struct VideoLayerView: UIViewRepresentable {
    let player: AVPlayer
    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        return view
    }
    func updateUIView(_ view: LayerView, context: Context) { view.playerLayer.player = player }
}

/// Animated cover or Canvas-style loop: silent, endless, separate from the song's clock.
struct LoopingArt: View {
    let url: URL
    @State private var player = AVQueuePlayer()
    @State private var looper: AVPlayerLooper?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VideoLayerView(player: player)
            .task(id: url) {
                player.removeAllItems()
                player.isMuted = true
                player.allowsExternalPlayback = false
                looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
                player.play()
            }
            .onChange(of: phase) { _, new in if new == .active { player.play() } else { player.pause() } }
            .onDisappear { player.pause() }
            .accessibilityHidden(true)
    }
}
