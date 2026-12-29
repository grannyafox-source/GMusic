import Accelerate
import Foundation
import os

/// The one description of the equalizer that every player follows.
public struct EqualizerCurve: Codable, Hashable, Sendable {
    public static let bands: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let range: ClosedRange<Float> = -12...12
    /// Decibels for each band.
    public var gains: [Float]
    /// Decibels added to everything.
    public var boost: Float
    /// Lowers the whole song by the tallest band first, so bands shape the sound without making it louder.
    public var keepsLevel: Bool
    public init(gains: [Float] = [Float](repeating: 0, count: 10), boost: Float = 0, keepsLevel: Bool = true) {
        let fixed = (gains + [Float](repeating: 0, count: 10)).prefix(10)
        self.gains = fixed.map { min(12, max(-12, $0)) }; self.boost = min(12, max(-12, boost)); self.keepsLevel = keepsLevel
    }
    public var overall: Float { boost - (keepsLevel ? max(0, gains.max() ?? 0) : 0) }

    /// One peaking filter per band, one octave wide: b0, b1, b2, a1, a2.
    public func coefficients(rate: Double) -> [[Double]] {
        zip(Self.bands, gains).map { hz, gain in
            guard Double(hz) < rate * 0.49 else { return [1, 0, 0, 0, 0] }
            let a = pow(10, Double(gain) / 40), w = 2 * Double.pi * Double(hz) / rate
            let alpha = sin(w) * sinh(log(2) / 2 * w / sin(w)), a0 = 1 + alpha / a
            return [(1 + alpha * a) / a0, -2 * cos(w) / a0, (1 - alpha * a) / a0, -2 * cos(w) / a0, (1 - alpha / a) / a0]
        }
    }
}

/// Runs the curve over raw sound with Accelerate. Used for the sound of music videos.
/// `set` may be called from any thread while `process` runs on the audio thread.
public final class EqualizerFilter: @unchecked Sendable {
    private let channels: Int
    private let rate: Double
    private let setup: vDSP_biquadm_Setup
    private struct Wanted { var values: [Double]; var gain: Float }
    private let pending = OSAllocatedUnfairLock<Wanted?>(initialState: nil)
    private var gain: Float = 1, target: Float = 1, hold: Float = 1
    private var inputs: [UnsafePointer<Float>], outputs: [UnsafeMutablePointer<Float>]

    public init?(channels: Int, rate: Double, curve: EqualizerCurve?) {
        guard channels > 0, rate > 0 else { return nil }
        self.channels = channels; self.rate = rate
        let start = Self.spread(curve, rate, channels)
        guard let made = vDSP_biquadm_CreateSetup(start, vDSP_Length(EqualizerCurve.bands.count), vDSP_Length(channels)) else { return nil }
        setup = made
        gain = Self.level(curve); target = gain
        let empty = UnsafeMutablePointer<Float>.allocate(capacity: 1); empty.pointee = 0; spare = empty
        inputs = Array(repeating: UnsafePointer(empty), count: channels); outputs = Array(repeating: empty, count: channels)
    }
    private let spare: UnsafeMutablePointer<Float>
    deinit { vDSP_biquadm_DestroySetup(setup); spare.deallocate() }

    private static func level(_ curve: EqualizerCurve?) -> Float { curve.map { pow(10, $0.overall / 20) } ?? 1 }
    /// Every channel gets the same filters.
    private static func spread(_ curve: EqualizerCurve?, _ rate: Double, _ channels: Int) -> [Double] {
        (curve ?? EqualizerCurve()).coefficients(rate: rate).flatMap { band in (0..<channels).flatMap { _ in band } }
    }
    /// Nil switches the equalizer off.
    public func set(_ curve: EqualizerCurve?) {
        let new = Wanted(values: Self.spread(curve, rate, channels), gain: Self.level(curve))
        pending.withLock { $0 = new }
    }

    /// Changes the sound in place. One pointer per channel.
    public func process(_ data: [UnsafeMutablePointer<Float>], frames: Int) {
        guard data.count == channels, frames > 0 else { return }
        // Never waits: if the slider is being written this instant, the change is picked up next time.
        if let new = pending.withLockIfAvailable({ value -> Wanted? in defer { value = nil }; return value }) ?? nil {
            vDSP_biquadm_SetTargetsDouble(setup, new.values, 0.995, 0.00001, 0, 0, vDSP_Length(EqualizerCurve.bands.count), vDSP_Length(channels))
            target = new.gain
        }
        for c in 0..<channels { inputs[c] = UnsafePointer(data[c]); outputs[c] = data[c] }
        vDSP_biquadm(setup, &inputs, 1, &outputs, 1, vDSP_Length(frames))
        for n in 0..<frames {
            gain += (target - gain) * 0.002
            var peak: Float = 0
            for c in 0..<channels { peak = max(peak, abs(data[c][n]) * gain) }
            // A plain peak limiter, so a boost gets louder without crackling.
            hold = min(1, hold + (1 - hold) * 0.0002)
            if peak * hold > 0.98 { hold = 0.98 / peak }
            for c in 0..<channels { data[c][n] *= gain * hold }
        }
    }
}
