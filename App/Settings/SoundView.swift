import SwiftUI

struct SoundView: View {
    @Environment(PlaybackEngine.self) private var player
    @Environment(\.dismiss) private var dismiss
    static let presets: [(String, [Float])] = [
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), ("Rock", [4, 3, 1, 0, -1, 0, 1, 3, 4, 4]), ("Metal", [4, 4, 2, -1, -2, 0, 2, 4, 4, 3]),
        ("Death Metal", [5, 5, 2, -2, -3, 0, 3, 4, 3, 2]), ("Nu Metal", [6, 5, 3, 0, -2, 0, 2, 3, 3, 2]), ("Alternative", [3, 2, 1, 0, 0, 1, 2, 2, 3, 3]),
        ("Shoegaze", [2, 2, 2, 1, 0, 0, 1, 1, 3, 4]), ("Electronic", [5, 4, 1, 0, -1, 1, 0, 1, 3, 4]), ("Hip-hop", [6, 5, 2, 1, -1, 0, 1, 0, 2, 2]),
        ("Pop", [-1, 1, 2, 3, 3, 2, 1, 0, 0, 1]), ("Classical", [3, 2, 1, 0, 0, 0, 0, 1, 2, 3]), ("Jazz", [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
        ("Acoustic", [3, 3, 2, 1, 1, 1, 2, 2, 2, 1]), ("Vocal", [-3, -2, 0, 2, 4, 4, 3, 2, 0, -1]), ("Podcast", [-6, -3, 0, 2, 4, 4, 3, 1, -1, -3]),
    ]

    var body: some View {
        @Bindable var player = player
        NavigationStack {
            Form {
                Section {
                    Picker("Between songs", selection: $player.blend) { ForEach(PlaybackEngine.Blend.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    if player.blend == .crossfade { LabeledContent("\(Int(player.fadeSeconds)) seconds") { Slider(value: $player.fadeSeconds, in: 1...12, step: 1) } }
                    if let note = player.mixNote { Label(note, systemImage: "waveform.path").font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("Transitions") } footer: {
                    Text("AutoMix finds the beat in both songs, overlaps them in time, swaps the bass and eases back to the new song's speed. Songs whose tempos are too far apart get a smooth fade. It works between songs stored on this iPhone.")
                }
                Section {
                    Toggle("Virtual surround", isOn: $player.surround)
                } footer: {
                    Text("Places nine virtual speakers around and above you, best on headphones. Files with real 5.1 or 7.1 channels keep them. This is an effect, not Dolby Atmos. Transitions are off while it is on.")
                }
                Section("Equalizer") {
                    Toggle("Equalizer", isOn: $player.equalizerOn)
                    Menu("Presets") { ForEach(Self.presets, id: \.0) { preset in Button(preset.0) { player.gains = preset.1; player.equalizerOn = true } } }
                    HStack(spacing: 4) {
                        ForEach(SongGraph.bands.indices, id: \.self) { i in
                            VStack(spacing: 6) {
                                Text(String(format: "%+.0f", player.gains[i])).font(.caption2.monospacedDigit())
                                Slider(value: Binding(get: { player.gains[i] }, set: { player.gains[i] = $0 }), in: -12...12)
                                    .frame(width: 150).rotationEffect(.degrees(-90)).frame(width: 26, height: 150)
                                    .accessibilityLabel(Self.name(SongGraph.bands[i])).accessibilityValue(String(format: "%+.0f decibels", player.gains[i]))
                                Text(Self.name(SongGraph.bands[i])).font(.caption2).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity)
                        }
                    }.opacity(player.equalizerOn ? 1 : 0.4).disabled(!player.equalizerOn)
                }
            }
            .navigationTitle("Sound").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() } }
        }
    }
    private static func name(_ hz: Float) -> String { hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))" }
}
