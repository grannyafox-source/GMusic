import Accelerate
import Foundation

/// Reference mastering: gives a song the loudness, tone and stereo width of another song.
/// The idea is the one Matchering (https://github.com/sergree/matchering) made popular. This is separate code written
/// for GMusic, because Matchering's own code is under the GPL.
public enum Remaster {
    /// What a finished song sounds like, measured over its loud parts.
    public struct Profile: Codable, Hashable, Sendable {
        public var middle: [Float], side: [Float]
        /// Loudness of the middle and side signals, as plain amplitude.
        public var middleLevel: Float, sideLevel: Float
    }
    public struct Report: Sendable { public var loudness: Double; public var peak: Double }
    public enum Problem: LocalizedError {
        case tooShort, silent
        public var errorDescription: String? { self == .tooShort ? "Both songs need to be at least 10 seconds long." : "One of the songs has no sound in it." }
    }
    static let size = 4096
    /// Six points to an octave from 20 Hz to 20 kHz, close to how finely ears hear tone.
    static let points: [Double] = (0...60).map { 20 * pow(2, Double($0) / 6) }

    public static func measure(_ song: StereoSound, rate: Double) throws -> Profile {
        let window = Int(rate * 5)
        guard song.count >= window * 2 else { throw Problem.tooShort }
        let middle = vDSP.multiply(0.5, vDSP.add(song.left, song.right)), side = vDSP.multiply(0.5, vDSP.subtract(song.left, song.right))
        var parts: [(start: Int, level: Float)] = stride(from: 0, to: song.count - window + 1, by: window).map { ($0, vDSP.rootMeanSquare(middle[$0..<$0 + window])) }
        // Verses and fades would drag the numbers down, so only the loudest 40% of the song counts.
        parts.sort { $0.level > $1.level }
        parts = Array(parts.prefix(max(1, parts.count * 2 / 5)))
        guard parts[0].level > 0.0001 else { throw Problem.silent }
        try Task.checkCancellation()
        func level(_ x: [Float]) -> Float { (parts.map { let r = vDSP.rootMeanSquare(x[$0.start..<$0.start + window]); return r * r }.reduce(0, +) / Float(parts.count)).squareRoot() }
        return Profile(middle: tone(middle, parts.map(\.start), window, rate), side: tone(side, parts.map(\.start), window, rate), middleLevel: level(middle), sideLevel: level(side))
    }

    /// `strength` 0 leaves the tone alone, 1 matches it fully. Loudness always follows the reference.
    public static func apply(_ reference: Profile, to song: StereoSound, rate: Double, strength: Float = 1, ceiling: Float = 0.89, progress: (Double) -> Void = { _ in }) throws -> (StereoSound, Report) {
        let own = try measure(song, rate: rate)
        progress(0.2)
        func gains(_ wanted: [Float], _ level: Float, _ have: [Float], _ haveLevel: Float) -> [Float] {
            // Compares shapes, not loudness, and never bends the tone by more than 9 dB.
            zip(wanted, have).map { w, h in min(9, max(-9, 20 * log10(max(w / max(level, 1e-6), 1e-6) / max(h / max(haveLevel, 1e-6), 1e-6)))) * strength }
        }
        let ratio = { (a: Float, b: Float) in min(8, max(0.125, a / max(b, 1e-6))) }
        // Width: how much side there is for each unit of middle.
        let ownWidth = own.sideLevel / own.middleLevel, wantedWidth = reference.sideLevel / reference.middleLevel
        let width = ownWidth < 0.01 ? 1 : pow(min(2, max(0.5, wantedWidth / ownWidth)), strength)
        let lift = ratio(reference.middleLevel, own.middleLevel)
        var middle = vDSP.multiply(0.5, vDSP.add(song.left, song.right)), side = vDSP.multiply(0.5, vDSP.subtract(song.left, song.right))
        try Task.checkCancellation()
        middle = filter(middle, taps(gains(reference.middle, reference.middleLevel, own.middle, own.middleLevel), rate)); progress(0.45)
        try Task.checkCancellation()
        side = vDSP.multiply(width, filter(side, taps(reference.sideLevel < 0.0005 || ownWidth < 0.01 ? [Float](repeating: 0, count: points.count) : gains(reference.side, reference.sideLevel, own.side, own.sideLevel), rate))); progress(0.7)

        let shaped = StereoSound(left: vDSP.add(middle, side), right: vDSP.subtract(middle, side))
        var gain = lift * own.middleLevel / max(1e-6, try measure(shaped, rate: rate).middleLevel)
        var out = limit(shaped, gain: gain, ceiling: ceiling, rate: rate)
        // Limiting takes a little loudness away, which is put back in small steps.
        for round in 0..<3 {
            try Task.checkCancellation()
            let missing = reference.middleLevel / max(1e-6, try measure(out, rate: rate).middleLevel)
            guard missing > 1.03, lift < 8 else { break }
            gain *= min(1.4, missing)
            out = limit(shaped, gain: gain, ceiling: ceiling, rate: rate)
            progress(0.75 + 0.07 * Double(round))
        }
        progress(1)
        return (out, Report(loudness: 20 * log10(Double(try measure(out, rate: rate).middleLevel)), peak: Double(max(vDSP.maximumMagnitude(out.left), vDSP.maximumMagnitude(out.right)))))
    }

    /// Average strength around each point.
    private static func tone(_ x: [Float], _ starts: [Int], _ window: Int, _ rate: Double) -> [Float] {
        let half = size / 2, fft = RealFFT(12)
        let shape = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        var sum = [Float](repeating: 0, count: half)
        for start in starts { var at = start; while at + size <= start + window { vDSP.add(sum, fft.power(vDSP.multiply(x[at..<at + size], shape)), result: &sum); at += half } }
        return points.map { hz in
            let low = Int(hz * pow(2, -1.0 / 6) * Double(size) / rate), high = max(low + 1, Int(hz * pow(2, 1.0 / 6) * Double(size) / rate))
            guard low < half else { return 0 }
            let part = sum[max(1, low)...min(half - 1, max(1, high))]
            return (part.reduce(0, +) / Float(part.count)).squareRoot()
        }
    }

    /// A filter with no delay between frequencies that follows the wanted curve.
    static func taps(_ decibels: [Float], _ rate: Double) -> [Float] {
        let half = size / 2
        // Neighboring points are averaged, so one odd note in the reference can't leave a spike.
        let soft = decibels.indices.map { i -> Float in let part = decibels[max(0, i - 2)...min(decibels.count - 1, i + 2)]; return part.reduce(0, +) / Float(part.count) }
        var curve = [Float](repeating: 0, count: half)
        for bin in 0..<half {
            let hz = max(20, min(20480, Double(bin) * rate / Double(size))), place = log2(hz / 20) * 6, i = min(soft.count - 2, Int(place)), f = Float(place - Double(i))
            curve[bin] = pow(10, (soft[i] * (1 - f) + soft[i + 1] * f) / 20)
        }
        let impulse = RealFFT(12).inverse(real: curve)
        let shape = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        return (0..<size).map { impulse[($0 + half) % size] * shape[$0] }
    }

    /// Long filters are fast when done in blocks through the Fourier transform. The filter's own delay is taken out.
    static func filter(_ x: [Float], _ taps: [Float]) -> [Float] {
        let block = 16384, step = block - taps.count + 1, delay = taps.count / 2, fft = RealFFT(14)
        let shape = fft.forward(taps + [Float](repeating: 0, count: block - taps.count))
        var out = [Float](repeating: 0, count: x.count), at = 0
        while at < x.count {
            let n = min(step, x.count - at)
            let done = fft.inverse(fft.multiply(fft.forward(Array(x[at..<at + n]) + [Float](repeating: 0, count: block - n)), shape))
            for i in 0..<min(block, n + taps.count - 1) { let to = at + i - delay; if to >= 0, to < out.count { out[to] += done[i] } }
            at += step
        }
        return out
    }

    /// Looks 5 ms ahead, so the level is already down when a peak arrives and never passes the ceiling.
    static func limit(_ song: StereoSound, gain: Float, ceiling: Float, rate: Double) -> StereoSound {
        let total = song.count, ahead = max(8, Int(rate * 0.005)), back = Float(1 - exp(-1 / (rate * 0.12)))
        var need = [Float](repeating: 1, count: total)
        for n in 0..<total { let peak = max(abs(song.left[n]), abs(song.right[n])) * gain; if peak > ceiling { need[n] = ceiling / peak } }
        // The smallest value in the next 5 ms, kept in a queue whose front is always the smallest.
        var line = [Int](repeating: 0, count: total), head = 0, tail = 0, next = 0
        var held = [Float](repeating: 1, count: total), level: Float = 1
        for n in 0..<total {
            while next < min(total, n + ahead) { while tail > head, need[line[tail - 1]] >= need[next] { tail -= 1 }; line[tail] = next; tail += 1; next += 1 }
            while line[head] < n { head += 1 }
            level = min(need[line[head]], level + (1 - level) * back); held[n] = level
        }
        var out = StereoSound(left: [Float](repeating: 0, count: total), right: [Float](repeating: 0, count: total)), sum = Double(ahead)
        for n in 0..<total {
            sum += Double(held[n]) - (n >= ahead ? Double(held[n - ahead]) : 1)
            let g = min(Float(sum / Double(ahead)), need[n]) * gain
            out.left[n] = song.left[n] * g; out.right[n] = song.right[n] * g
        }
        return out
    }
}

/// A small wrapper around Apple's real-number Fourier transform.
final class RealFFT {
    struct Spectrum { var re: [Float], im: [Float] }
    private let bits: vDSP_Length, setup: FFTSetup, half: Int
    init(_ bits: Int) { self.bits = vDSP_Length(bits); half = 1 << (bits - 1); setup = vDSP_create_fftsetup(vDSP_Length(bits), FFTRadix(kFFTRadix2))! }
    deinit { vDSP_destroy_fftsetup(setup) }

    func forward(_ x: [Float]) -> Spectrum {
        var out = Spectrum(re: [Float](repeating: 0, count: half), im: [Float](repeating: 0, count: half))
        out.re.withUnsafeMutableBufferPointer { r in out.im.withUnsafeMutableBufferPointer { m in
            var split = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
            x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half)) }
            vDSP_fft_zrip(setup, &split, 1, bits, FFTDirection(kFFTDirection_Forward))
        } }
        // Apple's result is twice the usual one.
        out.re = vDSP.multiply(0.5, out.re); out.im = vDSP.multiply(0.5, out.im)
        return out
    }
    func inverse(_ spectrum: Spectrum) -> [Float] {
        var copy = spectrum, out = [Float](repeating: 0, count: half * 2)
        copy.re.withUnsafeMutableBufferPointer { r in copy.im.withUnsafeMutableBufferPointer { m in
            var split = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
            vDSP_fft_zrip(setup, &split, 1, bits, FFTDirection(kFFTDirection_Inverse))
            out.withUnsafeMutableBytes { vDSP_ztoc(&split, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(half)) }
        } }
        return vDSP.multiply(1 / Float(half * 2), out)
    }
    func inverse(real: [Float]) -> [Float] { var im = [Float](repeating: 0, count: half); im[0] = real[half - 1]; return inverse(Spectrum(re: real, im: im)) }
    func multiply(_ a: Spectrum, _ b: Spectrum) -> Spectrum {
        var out = a
        for i in 1..<half { out.re[i] = a.re[i] * b.re[i] - a.im[i] * b.im[i]; out.im[i] = a.re[i] * b.im[i] + a.im[i] * b.re[i] }
        out.re[0] = a.re[0] * b.re[0]; out.im[0] = a.im[0] * b.im[0]
        return out
    }
    func power(_ x: [Float]) -> [Float] { let s = forward(x); var p = vDSP.add(vDSP.square(s.re), vDSP.square(s.im)); p[0] = 0; return p }
}
