import Foundation

/// Tempo, beat positions and where the music really starts and ends.
public struct BeatMap: Codable, Hashable, Sendable {
    public var bpm: Double
    /// Time of a beat that starts a bar.
    public var downbeat: Double
    /// 0 to 1. Free-tempo music scores low and is only crossfaded.
    public var confidence: Double
    public var musicStart: Double
    public var musicEnd: Double
    public init(bpm: Double, downbeat: Double, confidence: Double, musicStart: Double, musicEnd: Double) {
        self.bpm = bpm; self.downbeat = downbeat; self.confidence = confidence; self.musicStart = musicStart; self.musicEnd = musicEnd
    }
    public var bar: Double { 240 / bpm }

    /// `samples` is one channel; about 11 kHz is enough.
    public static func analyze(_ samples: [Float], sampleRate: Double) -> BeatMap? {
        let hop = 128, fps = sampleRate / Double(hop)
        guard Double(samples.count) > sampleRate * 8 else { return nil }
        var filter = Biquad.lowPass(180, sampleRate)
        var full: [Float] = [], bass: [Float] = []
        var a: Float = 0, b: Float = 0, count = 0
        for sample in samples {
            let low = filter.run(sample)
            a += sample * sample; b += low * low; count += 1
            if count == hop { full.append((a / Float(hop)).squareRoot()); bass.append((b / Float(hop)).squareRoot()); a = 0; b = 0; count = 0 }
        }
        // How sharply each moment gets louder, in the whole sound and in the bass.
        func rises(_ x: [Float]) -> [Float] {
            var out = [Float](repeating: 0, count: x.count)
            for i in 1..<x.count { out[i] = max(0, log(1 + 100 * x[i]) - log(1 + 100 * x[i - 1])) }
            return out
        }
        let low = rises(bass), onset = zip(rises(full), low).map { $0 + $1 }
        let mean = onset.reduce(0, +) / Float(onset.count), flat = onset.map { $0 - mean }

        func echo(_ lag: Int) -> Double {
            var sum: Float = 0
            for i in 0..<(flat.count - lag) { sum += flat[i] * flat[i + lag] }
            return Double(sum) / Double(flat.count - lag)
        }
        let zero = echo(0)
        guard zero > 0 else { return nil }
        var bestLag = 0, bestScore = -Double.infinity
        for lag in Int(fps * 60 / 185)...Int(fps * 60 / 65) {
            let tempo = 60 * fps / Double(lag), taste = exp(-0.5 * pow(log2(tempo / 118) / 0.7, 2))
            let score = (echo(lag) + 0.5 * echo(lag * 2)) * taste
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        // Refine the period and position with a comb laid over the whole song.
        func comb(_ period: Double, _ phase: Double) -> Double {
            var sum = 0.0, t = phase, n = 0.0
            while Int(t) + 1 < onset.count { let i = Int(t), f = Float(t - Double(i)); sum += Double(onset[i] * (1 - f) + onset[i + 1] * f); n += 1; t += period }
            return n > 0 ? sum / n : 0
        }
        var period = Double(bestLag), phase = 0.0, top = -1.0
        for step in stride(from: -0.75, through: 0.75, by: 0.025) {
            let p = Double(bestLag) + step
            for start in 0..<Int(p) { let score = comb(p, Double(start)); if score > top { top = score; period = p; phase = Double(start) } }
        }
        // The bar starts on the beat with the most bass.
        var bar = 0, barTop = -1.0
        for k in 0..<4 {
            var sum = 0.0, t = phase + Double(k) * period
            while Int(t) < low.count { let i = Int(t); sum += Double(max(low[i], i + 1 < low.count ? low[i + 1] : 0)); t += period * 4 }
            if sum > barTop { barTop = sum; bar = k }
        }
        let second = max(1, Int(fps))
        let loudness = stride(from: 0, to: full.count, by: second).map { i -> Float in let part = full[i..<min(i + second, full.count)]; return part.reduce(0, +) / Float(part.count) }
        let middle = loudness.sorted()[loudness.count / 2]
        let first = loudness.firstIndex { $0 > middle * 0.3 } ?? 0, last = loudness.lastIndex { $0 > middle * 0.45 } ?? loudness.count - 1
        return BeatMap(bpm: 60 * fps / period, downbeat: (phase + Double(bar) * period) / fps, confidence: max(0, min(1, echo(bestLag) / zero)),
                       musicStart: Double(first), musicEnd: min(Double(last + 1), Double(samples.count) / sampleRate))
    }
}

/// How one song hands over to the next. The approach (beat-matched overlap, bass swap, then easing back to the
/// new song's own tempo) follows VertexSelection's AutoMix Engine, rewritten to run on a phone without separated stems.
public struct MixPlan: Codable, Hashable, Sendable {
    /// Where in the old song the overlap begins, and where in the new song playback starts.
    public var outAt: Double
    public var inAt: Double
    public var length: Double
    /// Speed of the new song during the overlap.
    public var rate: Double
    public var isBeatMatched: Bool
    public static let tempoRelease = 6.48

    public static func make(from old: BeatMap?, duration: Double, to new: BeatMap?, newDuration: Double) -> MixPlan {
        let end = min(old?.musicEnd ?? duration, duration), start = new?.musicStart ?? 0
        let room = min(duration, newDuration) / 3
        if let old, let new, old.confidence > 0.12, new.confidence > 0.12 {
            // 70 and 140 beats a minute fit together, so tempos are compared after halving or doubling.
            let rate = [0.5, 1, 2].map { old.bpm * $0 / new.bpm }.min { abs(log($0)) < abs(log($1)) }!
            if abs(rate - 1) <= 0.08 {
                var length = old.bar * 8
                while length > min(20, room), length > old.bar * 2 { length /= 2 }
                let bars = ((end - length - old.downbeat) / old.bar).rounded(.down)
                let entry = new.downbeat + max(0, ((start - new.downbeat) / new.bar).rounded(.up)) * new.bar
                let outAt = old.downbeat + bars * old.bar
                if outAt > duration * 0.4 { return MixPlan(outAt: outAt, inAt: entry, length: length, rate: rate, isBeatMatched: true) }
            }
        }
        let length = min(8, room)
        return MixPlan(outAt: max(0, end - length), inAt: start, length: length, rate: 1, isBeatMatched: false)
    }

    public struct Levels: Hashable, Sendable { public var oldVolume: Double, newVolume: Double, oldBass: Double, newBass: Double, newRate: Double }
    /// `t` is seconds since the overlap began. Bass is in decibels.
    public func levels(at t: Double) -> Levels {
        let x = min(1, max(0, t / length))
        let after = max(0, t - length)
        let speed = after >= Self.tempoRelease ? 1 : rate + (1 - rate) * (after / Self.tempoRelease)
        guard isBeatMatched else { return Levels(oldVolume: cos(x * .pi / 2), newVolume: sin(x * .pi / 2), oldBass: 0, newBass: 0, newRate: 1) }
        // The new song rises over the first half, the bass changes hands in the middle, the old song leaves in the second half.
        let swap = min(1, max(0, (x - 0.45) / 0.1))
        return Levels(oldVolume: x < 0.5 ? 1 : cos((x - 0.5) * .pi), newVolume: x < 0.5 ? sin(x * .pi) : 1, oldBass: -24 * swap, newBass: -24 * (1 - swap), newRate: speed)
    }
}
