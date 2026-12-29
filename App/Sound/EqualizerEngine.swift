import Foundation
import Observation
import LyricsKit

/// Holds the sliders once, and hands every change to whatever is playing: songs through AVAudioUnitEQ, music videos
/// through an audio tap.
@MainActor @Observable
final class EqualizerEngine {
    static let shared = EqualizerEngine()
    struct Preset: Codable, Hashable, Identifiable { var name: String; var gains: [Float]; var id: String { name } }

    var isOn: Bool { didSet { changed() } }
    var curve: EqualizerCurve { didSet { changed() } }
    private(set) var saved: [Preset]
    @ObservationIgnored private var listeners: [(EqualizerCurve?) -> Void] = []

    private init() {
        let store = UserDefaults.standard
        isOn = store.bool(forKey: "sound.eq")
        // Sliders from earlier versions were kept as plain numbers.
        curve = store.data(forKey: "sound.curve").flatMap { try? JSONDecoder().decode(EqualizerCurve.self, from: $0) } ?? EqualizerCurve(gains: store.array(forKey: "sound.gains") as? [Float] ?? [])
        saved = store.data(forKey: "sound.presets").flatMap { try? JSONDecoder().decode([Preset].self, from: $0) } ?? []
    }
    /// Nil while the equalizer is off.
    var active: EqualizerCurve? { isOn ? curve : nil }
    func follow(_ listener: @escaping (EqualizerCurve?) -> Void) { listeners.append(listener); listener(active) }

    private func changed() {
        listeners.forEach { $0(active) }
        UserDefaults.standard.set(isOn, forKey: "sound.eq")
        UserDefaults.standard.set(try? JSONEncoder().encode(curve), forKey: "sound.curve")
    }
    func use(_ preset: Preset) { curve.gains = preset.gains; if !isOn { isOn = true } }
    func save(as name: String) {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        saved.removeAll { $0.name == clean }; saved.append(Preset(name: clean, gains: curve.gains)); keep()
    }
    func remove(_ preset: Preset) { saved.removeAll { $0.id == preset.id }; keep() }
    private func keep() { UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: "sound.presets") }
}
