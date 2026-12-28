import Foundation

/// How loud the vocal range is over time, 50 times a second.
public struct VoiceEnvelope: Sendable {
    public static let rate = 50.0
    public var levels: [Float]
    public init(levels: [Float]) { self.levels = levels }

    /// `samples` is one channel. Bass and cymbals are filtered out, since they hide where a note stops.
    public init(samples: [Float], sampleRate: Double) {
        var low = Biquad.highPass(220, sampleRate), high = Biquad.lowPass(3800, sampleRate)
        let size = max(1, Int(sampleRate / Self.rate))
        var out: [Float] = [], sum: Float = 0, count = 0
        out.reserveCapacity(samples.count / size + 1)
        for sample in samples {
            let v = high.run(low.run(sample))
            sum += v * v; count += 1
            if count == size { out.append((sum / Float(size)).squareRoot()); sum = 0; count = 0 }
        }
        levels = out
    }
    func level(at time: Double) -> Float { let i = Int(time * Self.rate); return levels.indices.contains(i) ? levels[i] : 0 }
    func typical(_ start: Double, _ end: Double) -> Float {
        let a = max(0, Int(start * Self.rate)), b = min(levels.count, max(a + 1, Int(end * Self.rate)))
        guard a < b else { return 0 }
        return levels[a..<b].sorted()[(b - a) / 2]
    }
}

public struct Biquad: Sendable {
    private var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
    private init(_ b0: Double, _ b1: Double, _ b2: Double, _ a0: Double, _ a1: Double, _ a2: Double) {
        self.b0 = Float(b0 / a0); self.b1 = Float(b1 / a0); self.b2 = Float(b2 / a0); self.a1 = Float(a1 / a0); self.a2 = Float(a2 / a0)
    }
    public static func lowPass(_ hz: Double, _ rate: Double) -> Biquad {
        let w = 2 * Double.pi * min(hz, rate * 0.45) / rate, alpha = sin(w) / 1.41421356, c = cos(w)
        return Biquad((1 - c) / 2, 1 - c, (1 - c) / 2, 1 + alpha, -2 * c, 1 - alpha)
    }
    public static func highPass(_ hz: Double, _ rate: Double) -> Biquad {
        let w = 2 * Double.pi * min(hz, rate * 0.45) / rate, alpha = sin(w) / 1.41421356, c = cos(w)
        return Biquad((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + alpha, -2 * c, 1 - alpha)
    }
    @inline(__always) public mutating func run(_ x: Float) -> Float {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        return y
    }
}

extension AIAlignment {
    /// Speech models end a word when its consonant is heard, which cuts sung notes short. This holds each word
    /// for as long as the voice stays up, without running into the next word.
    public static func sustain(_ document: LyricsDocument, voice: VoiceEnvelope?, songLength: Double? = nil) -> LyricsDocument {
        var out = document
        var places: [(line: Int, word: Int)] = []
        for (l, line) in document.lines.enumerated() { for w in line.words.indices where line.words[w].syllables.first?.start != nil { places.append((l, w)) } }

        for (i, place) in places.enumerated() {
            let word = document.lines[place.line].words[place.word]
            guard let start = word.syllables.first?.start, let heardEnd = word.syllables.last?.end else { continue }
            let next = i + 1 < places.count ? places[i + 1] : nil
            let nextStart = next.flatMap { document.lines[$0.line].words[$0.word].syllables.first?.start } ?? songLength ?? heardEnd + 6
            let sameLine = next?.line == place.line
            let limit = max(heardEnd, min(nextStart, start + 8))
            var end = heardEnd

            if let voice {
                let level = voice.typical(start, max(start + 0.12, heardEnd))
                var quiet = 0.0, time = heardEnd
                while time < limit, quiet < 0.14 {
                    if voice.level(at: time) >= level * 0.5 { quiet = 0; end = time } else { quiet += 1 / VoiceEnvelope.rate }
                    time += 1 / VoiceEnvelope.rate
                }
                // Steady instruments can look like a held voice, so the end of a line is kept within reason.
                if !sameLine { end = min(end, heardEnd + 2.5) }
            } else if !sameLine { end = min(limit, heardEnd + 0.35) }
            // Words inside a line are sung joined up unless there is a real breath between them.
            if sameLine, nextStart - end < (voice == nil ? 0.8 : 0.35) { end = nextStart }
            end = min(max(end, start + 0.05), max(limit, start + 0.05))
            out.lines[place.line].words[place.word] = timedWord(word.text, start, end)
        }
        for l in out.lines.indices { if let end = out.lines[l].words.last?.syllables.last?.end { out.lines[l].end = max(end, out.lines[l].words.compactMap { $0.syllables.last?.end }.max() ?? end) } }
        return out
    }

    /// Splits a word's time between its syllables. On a long note the singer holds the last one.
    static func syllableEnds(_ parts: [String], _ start: Double, _ end: Double) -> [Double] {
        let count = Double(parts.count), length = end - start, short = 0.3
        if parts.count > 1, length > short * count * 1.4 {
            return parts.indices.map { $0 == parts.count - 1 ? end : start + short * Double($0 + 1) }
        }
        let total = Double(max(1, parts.reduce(0) { $0 + $1.count }))
        var cursor = start
        return parts.indices.map { i in cursor = i == parts.count - 1 ? end : cursor + length * Double(parts[i].count) / total; return cursor }
    }
}
