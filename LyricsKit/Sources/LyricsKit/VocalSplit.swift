import Accelerate
import CoreML
import Foundation

public struct StereoSound: Sendable {
    public var left: [Float], right: [Float]
    public init(left: [Float], right: [Float]) { self.left = left; self.right = right }
    public var count: Int { left.count }
}

/// Fourier transforms laid out the way Demucs expects: 4096 samples per frame, 1024 apart.
final class DemucsTransform {
    static let size = 4096, hop = 1024, bins = 2048, length = 343_980, frames = 336, lead = 1536
    private let setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2))!
    private let window = (0..<4096).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / 4096)) }
    deinit { vDSP_destroy_fftsetup(setup) }

    /// `out` holds bins x frames for the real part, then the same for the imaginary part.
    func forward(_ x: [Float], into out: UnsafeMutablePointer<Float>) {
        let n = x.count, half = Self.bins, scale: Float = 1 / 128
        var frame = [Float](repeating: 0, count: Self.size), re = [Float](repeating: 0, count: half), im = re
        for k in 0..<Self.frames {
            let start = k * Self.hop - Self.lead
            for i in 0..<Self.size {
                var at = start + i
                if at < 0 { at = -at } else if at >= n { at = 2 * (n - 1) - at }
                frame[i] = x[at] * window[i]
            }
            re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
                frame.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half)) }
                vDSP_fft_zrip(setup, &split, 1, 12, FFTDirection(kFFTDirection_Forward))
            } }
            im[0] = 0 // This slot holds the highest frequency, which the model does not use.
            for b in 0..<half { out[b * Self.frames + k] = re[b] * scale; out[(half + b) * Self.frames + k] = im[b] * scale }
        }
    }
    func inverse(_ spectrum: UnsafePointer<Float>, addingTo out: inout [Float]) {
        let half = Self.bins, scale: Float = 1 / 64 / 1.5
        var frame = [Float](repeating: 0, count: Self.size), re = [Float](repeating: 0, count: half), im = re
        for k in 0..<Self.frames {
            for b in 0..<half { re[b] = spectrum[b * Self.frames + k]; im[b] = spectrum[(half + b) * Self.frames + k] }
            im[0] = 0
            re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, 12, FFTDirection(kFFTDirection_Inverse))
                frame.withUnsafeMutableBytes { vDSP_ztoc(&split, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(half)) }
            } }
            let start = k * Self.hop - Self.lead
            for i in max(0, -start)..<min(Self.size, out.count - start) { out[start + i] += frame[i] * window[i] * scale }
        }
    }
}

/// Takes the voice out of a song with Demucs v4, on the device.
public final class VocalSplitter {
    public enum Problem: LocalizedError {
        case badModel
        public var errorDescription: String? { "The vocal separation model could not be used on this device." }
    }
    private let model: MLModel
    private let transform = DemucsTransform()
    public static let rate = 44_100.0

    /// `compiled` is a .mlmodelc folder.
    public init(compiled: URL, units: MLComputeUnits) throws {
        let setup = MLModelConfiguration()
        setup.computeUnits = units
        model = try MLModel(contentsOf: compiled, configuration: setup)
    }

    /// Works through overlapping pieces of 7.8 seconds and blends them. `song` must be at 44.1 kHz.
    public func vocals(of song: StereoSound, progress: (Double) -> Void = { _ in }) throws -> StereoSound {
        let size = DemucsTransform.length, total = song.count, stride = size * 3 / 4, middle = size / 2
        var out = StereoSound(left: [Float](repeating: 0, count: total), right: [Float](repeating: 0, count: total))
        var weights = [Float](repeating: 0, count: total)
        var offset = 0
        while offset < total {
            try Task.checkCancellation()
            let length = min(size, total - offset), before = (size - length) / 2
            try autoreleasepool {
                func cut(_ x: [Float]) -> [Float] { (0..<size).map { let at = offset - before + $0; return at >= 0 && at < total ? x[at] : 0 } }
                let piece = try run(StereoSound(left: cut(song.left), right: cut(song.right)))
                for n in 0..<length {
                    let weight = Float(n < middle ? n + 1 : size - n) / Float(middle)
                    out.left[offset + n] += piece.left[before + n] * weight
                    out.right[offset + n] += piece.right[before + n] * weight
                    weights[offset + n] += weight
                }
            }
            offset += stride
            progress(min(1, Double(offset) / Double(total)))
        }
        for n in 0..<total { out.left[n] /= weights[n]; out.right[n] /= weights[n] }
        return out
    }

    private func run(_ piece: StereoSound) throws -> StereoSound {
        typealias T = DemucsTransform
        let plane = T.bins * T.frames
        let spectrum = try MLMultiArray(shape: [1, 4, T.bins as NSNumber, T.frames as NSNumber], dataType: .float32)
        let wave = try MLMultiArray(shape: [1, 2, T.length as NSNumber], dataType: .float32)
        spectrum.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in
            transform.forward(piece.left, into: p.baseAddress!); transform.forward(piece.right, into: p.baseAddress! + 2 * plane)
        }
        wave.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in
            for n in 0..<T.length { p[n] = piece.left[n]; p[T.length + n] = piece.right[n] }
        }
        let answer = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["spectrum": spectrum, "mix": wave]))
        guard let a = answer.featureValue(for: "vocal_spectrum")?.multiArrayValue, let b = answer.featureValue(for: "vocal_wave")?.multiArrayValue,
              a.count == 4 * plane, b.count == 2 * T.length else { throw Problem.badModel }
        let sound = MLShapedArray<Float>(converting: b).scalars
        var left = Array(sound[0..<T.length]), right = Array(sound[T.length..<2 * T.length])
        MLShapedArray<Float>(converting: a).scalars.withUnsafeBufferPointer { p in
            transform.inverse(p.baseAddress!, addingTo: &left); transform.inverse(p.baseAddress! + 2 * plane, addingTo: &right)
        }
        guard left[T.length / 2].isFinite else { throw Problem.badModel }
        return StereoSound(left: left, right: right)
    }
}
