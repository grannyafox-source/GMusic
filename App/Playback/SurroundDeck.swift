import AVFoundation
import LyricsKit

/// Plays a song through nine virtual speakers around the listener, using Apple's headphone spatializer.
/// Stereo songs are spread out by an upmix. Songs that already have 5.1 or 7.1 channels keep them.
/// This is not Dolby Atmos: a stereo file holds no Atmos objects to place.
final class SurroundDeck: @unchecked Sendable {
    private struct Speaker { var angle: Float; var height: Float }
    // L, R, C, side L/R, back L/R, top L/R
    private static let speakers = [Speaker(angle: -30, height: 0), .init(angle: 30, height: 0), .init(angle: 0, height: 0), .init(angle: -100, height: 0), .init(angle: 100, height: 0),
                                   .init(angle: -145, height: 0), .init(angle: 145, height: 0), .init(angle: -45, height: 45), .init(angle: 45, height: 45)]
    let environment = AVAudioEnvironmentNode()
    let sub = AVAudioPlayerNode()
    let nodes = SurroundDeck.speakers.map { _ in AVAudioPlayerNode() }
    private let queue = DispatchQueue(label: "gmusic.surround", qos: .userInitiated)
    private var file: AVAudioFile?
    private var format: AVAudioFormat?
    private var mixer: Upmix?
    private var generation = 0
    private var pending = 0
    private var startFrame: AVAudioFramePosition = 0
    private var onEnd: (@Sendable (Int) -> Void)?

    func attach(to engine: AVAudioEngine, output: AVAudioNode) {
        engine.attach(environment); engine.attach(sub)
        nodes.forEach(engine.attach)
        engine.connect(environment, to: output, format: nil)
        environment.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
        environment.distanceAttenuationParameters.referenceDistance = 3
        environment.reverbParameters.enable = true
        environment.reverbParameters.loadFactoryReverbPreset(.mediumRoom)
        environment.reverbParameters.level = -12
        environment.outputType = .auto
        for (node, speaker) in zip(nodes, Self.speakers) {
            let a = speaker.angle * .pi / 180, h = speaker.height * .pi / 180, r: Float = 2
            node.position = AVAudio3DPoint(x: r * sin(a) * cos(h), y: r * sin(h), z: -r * cos(a) * cos(h))
            node.renderingAlgorithm = .HRTFHQ
            node.sourceMode = .spatializeIfMono
            node.reverbBlend = speaker.height > 0 ? 0.12 : 0.05
        }
    }

    /// Returns a number that `onEnd` hands back, so a late callback from an old song can be ignored.
    func load(_ file: AVAudioFile, at frame: AVAudioFramePosition, engine: AVAudioEngine, output: AVAudioNode, onEnd: @escaping @Sendable (Int) -> Void) -> Int {
        stop()
        let rate = file.processingFormat.sampleRate
        let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        for node in nodes { engine.connect(node, to: environment, format: mono) }
        engine.connect(sub, to: output, format: mono)
        queue.sync {
            self.file = file; self.format = mono; self.mixer = Upmix(file.processingFormat); self.onEnd = onEnd
            startFrame = frame; file.framePosition = frame; pending = 0
            for _ in 0..<6 { feed(generation) }
        }
        return generation
    }
    func play(offline: Bool = false) {
        if offline { (nodes + [sub]).forEach { $0.play() }; return }
        // One shared start time keeps the speakers sample-accurate with each other.
        let start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.06))
        (nodes + [sub]).forEach { $0.play(at: start) }
    }
    func stop() {
        queue.sync { generation += 1; file = nil }
        (nodes + [sub]).forEach { $0.stop() }
    }
    var time: Double? {
        guard let format, let now = nodes[0].lastRenderTime, now.isSampleTimeValid, let mine = nodes[0].playerTime(forNodeTime: now) else { return nil }
        return Double(startFrame + max(0, mine.sampleTime)) / format.sampleRate
    }

    /// Reads half a second, spreads it over the speakers and queues it. Runs on `queue`.
    private func feed(_ wanted: Int) {
        guard wanted == generation, let file, let format else { return }
        let count = AVAudioFrameCount(format.sampleRate / 2)
        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return }
        if file.framePosition < file.length { try? file.read(into: input, frameCount: count) }
        guard input.frameLength > 0 else {
            if pending == 0 { let end = onEnd; let id = generation; onEnd = nil; end?(id) }
            return
        }
        let outputs = (0..<10).compactMap { _ -> AVAudioPCMBuffer? in
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: input.frameLength); buffer?.frameLength = input.frameLength; return buffer
        }
        guard outputs.count == 10 else { return }
        mixer?.process(input, into: outputs)
        pending += 1
        for i in 1..<9 { nodes[i].scheduleBuffer(outputs[i], completionHandler: nil) }
        sub.scheduleBuffer(outputs[9], completionHandler: nil)
        nodes[0].scheduleBuffer(outputs[0], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.queue.async { guard let self, wanted == self.generation else { return }; self.pending -= 1; self.feed(wanted) }
        }
    }
}

/// Stereo to nine speakers and a subwoofer. What both channels share goes to the middle, what differs goes around and above.
struct Upmix {
    private let channels: Int
    private let centerFirst: Bool
    private var sub: Biquad, top: [Biquad], dull: [Biquad]
    private var line: [Float], at = 0
    private var same: Float = 0, power: Float = 0.0001

    init(_ format: AVAudioFormat) {
        let rate = format.sampleRate
        channels = Int(format.channelCount)
        // AAC stores 5.1 as C L R Ls Rs LFE; other formats as L R C LFE Ls Rs.
        centerFirst = [kAudioChannelLayoutTag_MPEG_5_1_D, kAudioChannelLayoutTag_AAC_5_1, kAudioChannelLayoutTag_MPEG_7_1_B].contains(format.channelLayout?.layoutTag ?? 0)
        sub = .lowPass(110, rate)
        top = [.highPass(3500, rate), .highPass(3500, rate)]
        dull = [.lowPass(7000, rate), .lowPass(7000, rate)]
        line = [Float](repeating: 0, count: max(1, Int(rate * 0.014)))
    }

    mutating func process(_ input: AVAudioPCMBuffer, into out: [AVAudioPCMBuffer]) {
        guard let x = input.floatChannelData else { return }
        let y = out.map { $0.floatChannelData![0] }
        for n in 0..<Int(input.frameLength) {
            if channels >= 6 {
                let base = centerFirst ? [1, 2, 0, 5, 3, 4] : [0, 1, 2, 3, 4, 5]
                let l = x[base[0]][n], r = x[base[1]][n], c = x[base[2]][n], lfe = x[base[3]][n], ls = x[base[4]][n], rs = x[base[5]][n]
                y[0][n] = l; y[1][n] = r; y[2][n] = c; y[3][n] = ls * 0.8; y[4][n] = rs * 0.8
                y[5][n] = channels >= 8 ? x[6][n] : ls * 0.45; y[6][n] = channels >= 8 ? x[7][n] : rs * 0.45
                y[7][n] = 0; y[8][n] = 0; y[9][n] = lfe
                continue
            }
            let l = x[0][n], r = channels > 1 ? x[1][n] : x[0][n]
            same += (l * r - same) * 0.0004; power += ((l * l + r * r) * 0.5 - power) * 0.0004
            let shared = max(0, min(1, same / max(power, 0.00001)))
            let mid = (l + r) * 0.5, side = (l - r) * 0.5
            let center = mid * 0.55 * shared
            let late = line[at]; line[at] = side; at = (at + 1) % line.count
            let aroundL = dull[0].run(late), aroundR = dull[1].run(-late)
            y[0][n] = (l - center * 0.6) * 0.85; y[1][n] = (r - center * 0.6) * 0.85; y[2][n] = center
            y[3][n] = aroundL * 0.75 + l * 0.12; y[4][n] = aroundR * 0.75 + r * 0.12
            y[5][n] = aroundL * 0.5; y[6][n] = aroundR * 0.5
            y[7][n] = top[0].run(l) * 0.3; y[8][n] = top[1].run(r) * 0.3
            y[9][n] = sub.run(mid) * 0.5
        }
    }
}
