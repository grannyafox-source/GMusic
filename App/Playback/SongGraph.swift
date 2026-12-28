import AVFoundation
import LyricsKit

/// The audio path for songs on this iPhone: two decks for mixing, a surround deck, then EQ and a limiter.
@MainActor
final class SongGraph {
    private final class Deck {
        let player = AVAudioPlayerNode(), speed = AVAudioUnitTimePitch(), tone = AVAudioUnitEQ(numberOfBands: 1)
        var file: AVAudioFile?
        var startFrame: AVAudioFramePosition = 0
        var token = 0
        var time: Double? {
            guard let file, let now = player.lastRenderTime, now.isSampleTimeValid, let mine = player.playerTime(forNodeTime: now) else { return nil }
            return Double(startFrame) / file.processingFormat.sampleRate + max(0, Double(mine.sampleTime - SongGraph.readAhead)) / mine.sampleRate
        }
    }
    /// The speed unit reads this many frames before it plays them, and does not report it. Measured by testClockMatchesTheEar.
    private static let readAhead: AVAudioFramePosition = 4000
    private struct Mix { var plan: MixPlan; var began: Double; var shown = false }

    static let bands: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    private let engine = AVAudioEngine()
    private let decks = [Deck(), Deck()]
    private let surround = SurroundDeck()
    private let premix = AVAudioMixerNode()
    private let equalizer = AVAudioUnitEQ(numberOfBands: 10)
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
                                                                                                componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private var front = 0
    private var usesSurround = false
    private var surroundID = 0
    private var held = 0.0
    private var begin = 0.0
    private var mix: Mix?
    private var isRunning = false
    var onEnd: () -> Void = {}
    /// Called halfway through an overlap, when the new song takes over the screen.
    var onHandover: () -> Void = {}

    private let offline: Bool

    /// `offline` renders to memory instead of a speaker, for tests.
    init(offline: Bool = false) {
        self.offline = offline
        if offline { try? engine.enableManualRenderingMode(.offline, format: AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!, maximumFrameCount: 4096) }
        for deck in decks { [deck.player, deck.speed, deck.tone].forEach(engine.attach) }
        for deck in decks {
            let band = deck.tone.bands[0]
            band.filterType = .lowShelf; band.frequency = 160; band.gain = 0; band.bypass = false
        }
        [premix, equalizer, limiter].forEach(engine.attach)
        engine.connect(premix, to: equalizer, format: nil)
        engine.connect(equalizer, to: limiter, format: nil)
        engine.connect(limiter, to: engine.mainMixerNode, format: nil)
        for (band, hz) in zip(equalizer.bands, Self.bands) { band.filterType = .parametric; band.frequency = hz; band.bandwidth = 1; band.gain = 0; band.bypass = false }
        surround.attach(to: engine, output: premix)
    }

    var configurationObject: AnyObject { engine }
    var isMixing: Bool { mix != nil }
    var isMuted = false { didSet { engine.mainMixerNode.outputVolume = isMuted ? 0 : 1 } }

    func setEqualizer(_ gains: [Float], on: Bool) {
        for (band, gain) in zip(equalizer.bands, gains) { band.gain = max(-12, min(12, gain)) }
        // Boosts are taken off the overall level first, so they cannot clip.
        equalizer.globalGain = on ? -max(0, gains.max() ?? 0) : 0
        equalizer.bypass = !on
    }

    /// How long the headphones or speakers take to play what they are sent. Bluetooth can take a fifth of a second.
    var outputDelay = 0.0
    /// The position of the song as it is heard, so that lyrics line up with the ear.
    var time: Double {
        if isRunning, let now = usesSurround ? surround.time : decks[front].time { held = max(begin, now - outputDelay) }
        return held
    }

    // MARK: Transport

    func load(_ url: URL, at seconds: Double, surround wanted: Bool) throws -> Double {
        endMix()
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate, frame = min(max(0, AVAudioFramePosition(seconds * rate)), max(0, file.length - 1))
        decks.forEach(clear); surround.stop()
        held = Double(frame) / rate; begin = held
        usesSurround = wanted || file.processingFormat.channelCount > 2
        if usesSurround {
            surroundID = surround.load(file, at: frame, engine: engine, output: premix) { [weak self] id in
                Task { @MainActor in if let self, self.usesSurround, id == self.surroundID { self.onEnd() } }
            }
        } else { schedule(file, frame, on: decks[front], rate: 1) }
        return Double(file.length) / rate
    }

    func play() throws {
        if !engine.isRunning { engine.prepare(); try engine.start() }
        let fresh = usesSurround ? !surround.nodes[0].isPlaying : !decks[front].player.isPlaying
        if fresh { if usesSurround { surround.play(offline: offline) } else { decks[front].player.play() } }
        isRunning = true
    }
    /// Pausing the whole engine keeps every deck exactly where it was.
    func pause() { _ = time; isRunning = false; engine.pause() }
    func stop() { isRunning = false; endMix(); decks.forEach(clear); surround.stop(); engine.stop(); held = 0 }

    private func clear(_ deck: Deck) { deck.token += 1; deck.player.stop(); deck.file = nil; deck.player.volume = 1; deck.tone.bands[0].gain = 0; deck.speed.rate = 1 }

    private func schedule(_ file: AVAudioFile, _ frame: AVAudioFramePosition, on deck: Deck, rate: Double, clock: Double? = nil) {
        deck.token += 1
        let token = deck.token
        deck.player.stop()
        // Both decks of an overlap run at one sample rate, so their clocks agree. The player converts the file.
        let hertz = clock ?? engine.mainMixerNode.outputFormat(forBus: 0).sampleRate
        let format = AVAudioFormat(standardFormatWithSampleRate: hertz > 0 ? hertz : 44100, channels: file.processingFormat.channelCount) ?? file.processingFormat
        engine.connect(deck.player, to: deck.speed, format: format)
        engine.connect(deck.speed, to: deck.tone, format: format)
        engine.connect(deck.tone, to: premix, format: format)
        deck.file = file; deck.startFrame = frame; deck.speed.rate = Float(rate)
        deck.player.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(max(1, file.length - frame)), at: nil, completionCallbackType: .dataPlayedBack) { [weak self, weak deck] _ in
            Task { @MainActor in
                guard let self, let deck, deck.token == token, deck === self.decks[self.front], self.mix == nil || self.mix?.shown == true else { return }
                self.onEnd()
            }
        }
    }

    // MARK: Overlaps

    /// Lines the next song up. It starts by the audio clock, not by when this code happens to run.
    func beginMix(to url: URL, plan: MixPlan) throws {
        guard !usesSurround, mix == nil, let clock = decks[front].player.lastRenderTime, clock.isSampleTimeValid else { return }
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.channelCount <= 2 else { return }
        let back = decks[1 - front]
        schedule(file, AVAudioFramePosition(plan.inAt * file.processingFormat.sampleRate), on: back, rate: plan.rate, clock: clock.sampleRate)
        back.player.volume = 0
        let wait = max(0.15, plan.outAt - (decks[front].time ?? time))
        back.player.play(at: AVAudioTime(sampleTime: clock.sampleTime - Self.readAhead + AVAudioFramePosition(wait * clock.sampleRate), atRate: clock.sampleRate))
        mix = Mix(plan: plan, began: plan.outAt)
    }

    /// Moves volumes, bass and speed along. Call about 30 times a second.
    func step() {
        guard var now = mix, isRunning else { return }
        let old = decks[now.shown ? 1 - front : front], new = decks[now.shown ? front : 1 - front]
        // The old deck keeps the time until it runs out; after that the new one does.
        let elapsed = old.time.map { $0 - now.began } ?? .infinity
        let since = elapsed.isFinite && elapsed < now.plan.length + 1 ? elapsed : now.plan.length + max(0, ((new.time ?? 0) - now.plan.inAt) - now.plan.length * now.plan.rate)
        guard since >= 0 else { return }
        let levels = now.plan.levels(at: since)
        old.player.volume = Float(levels.oldVolume); new.player.volume = Float(levels.newVolume)
        old.tone.bands[0].gain = Float(levels.oldBass); new.tone.bands[0].gain = Float(levels.newBass)
        new.speed.rate = Float(levels.newRate)
        if !now.shown, since >= now.plan.length / 2 {
            now.shown = true; mix = now; front = 1 - front; begin = 0
            onHandover()
            return
        }
        mix = now
        if since >= now.plan.length { old.token += 1; old.player.stop() }
        if since >= now.plan.length + MixPlan.tempoRelease { mix = nil; clear(old); new.speed.rate = 1; new.tone.bands[0].gain = 0; new.player.volume = 1 }
    }

    /// Offline only: renders and returns the loudness.
    func render(seconds: Double) throws -> Float {
        guard offline, let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else { return 0 }
        var left = Int(seconds * 44100), sum: Float = 0, count: Float = 1
        while left > 0 {
            _ = try engine.renderOffline(AVAudioFrameCount(min(left, 1024)), to: buffer)
            if buffer.frameLength == 0 { break }
            for n in 0..<Int(buffer.frameLength) { let v = buffer.floatChannelData![0][n]; sum += v * v; count += 1 }
            left -= Int(buffer.frameLength)
            // Lets the surround deck refill its queue.
            Thread.sleep(forTimeInterval: 0.002)
        }
        return (sum / count).squareRoot()
    }

    /// Seeking or skipping during an overlap ends it at once.
    private func endMix() { mix = nil }
}
