import SwiftUI
import LyricsKit

struct SoundView: View {
    @Environment(PlaybackEngine.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var name = ""
    @Bindable private var equalizer = EqualizerEngine.shared
    private static let presets: [EqualizerEngine.Preset] = [
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), ("Rock", [4, 3, 1, 0, -1, 0, 1, 3, 4, 4]), ("Metal", [4, 4, 2, -1, -2, 0, 2, 4, 4, 3]),
        ("Death Metal", [5, 5, 2, -2, -3, 0, 3, 4, 3, 2]), ("Nu Metal", [6, 5, 3, 0, -2, 0, 2, 3, 3, 2]), ("Alternative", [3, 2, 1, 0, 0, 1, 2, 2, 3, 3]),
        ("Shoegaze", [2, 2, 2, 1, 0, 0, 1, 1, 3, 4]), ("Electronic", [5, 4, 1, 0, -1, 1, 0, 1, 3, 4]), ("Hip-hop", [6, 5, 2, 1, -1, 0, 1, 0, 2, 2]),
        ("Pop", [-1, 1, 2, 3, 3, 2, 1, 0, 0, 1]), ("Classical", [3, 2, 1, 0, 0, 0, 0, 1, 2, 3]), ("Jazz", [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
        ("Acoustic", [3, 3, 2, 1, 1, 1, 2, 2, 2, 1]), ("Vocal", [-3, -2, 0, 2, 4, 4, 3, 2, 0, -1]), ("Podcast", [-6, -3, 0, 2, 4, 4, 3, 1, -1, -3]),
    ].map { EqualizerEngine.Preset(name: $0.0, gains: $0.1) }

    var body: some View {
        @Bindable var player = player
        NavigationStack {
            Form {
                Section {
                    Toggle("Equalizer", isOn: $equalizer.isOn)
                    Menu("Presets") {
                        ForEach(equalizer.saved) { preset in Button(preset.name) { equalizer.use(preset) } }
                        if !equalizer.saved.isEmpty { Divider() }
                        ForEach(Self.presets) { preset in Button(preset.name) { equalizer.use(preset) } }
                    }
                    HStack(spacing: 4) {
                        ForEach(EqualizerCurve.bands.indices, id: \.self) { i in
                            VStack(spacing: 6) {
                                Text(String(format: "%+.0f", equalizer.curve.gains[i])).font(.caption2.monospacedDigit())
                                Slider(value: $equalizer.curve.gains[i], in: EqualizerCurve.range)
                                    .frame(width: 150).rotationEffect(.degrees(-90)).frame(width: 26, height: 150)
                                    .accessibilityLabel(Self.name(EqualizerCurve.bands[i])).accessibilityValue(String(format: "%+.0f decibels", equalizer.curve.gains[i]))
                                Text(Self.name(EqualizerCurve.bands[i])).font(.caption2).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity)
                        }
                    }.opacity(equalizer.isOn ? 1 : 0.4).disabled(!equalizer.isOn)
                    LabeledContent(String(format: "Boost %+.0f dB", equalizer.curve.boost)) { Slider(value: $equalizer.curve.boost, in: EqualizerCurve.range).accessibilityLabel("Boost") }.disabled(!equalizer.isOn)
                    Toggle("Keep the volume steady", isOn: $equalizer.curve.keepsLevel).disabled(!equalizer.isOn)
                    Button("Save as a preset") { naming = true }
                    if !equalizer.saved.isEmpty { Menu("Delete a preset") { ForEach(equalizer.saved) { preset in Button(preset.name, role: .destructive) { equalizer.remove(preset) } } } }
                } header: { Text("Equalizer") } footer: { Text(reach) }
                Section {
                    Toggle("Dolby Atmos", isOn: $player.dolby)
                    Toggle("Virtual surround for other songs", isOn: $player.surround)
                } header: { Text("Surround") } footer: {
                    Text("Files that contain Dolby Atmos or Dolby Digital Plus are played by Apple's own Dolby system, with Spatial Audio and head tracking where your headphones have them. An ordinary stereo song has no Atmos in it, and only Dolby's paid tools can add it. Virtual surround places nine speakers around you instead. Apple Music songs marked Dolby Atmos follow Settings, Apps, Music, Dolby Atmos.")
                }
                Section {
                    Picker("Between songs", selection: $player.blend) { ForEach(PlaybackEngine.Blend.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    if player.blend == .crossfade { LabeledContent("\(Int(player.fadeSeconds)) seconds") { Slider(value: $player.fadeSeconds, in: 1...12, step: 1) } }
                    if let note = player.mixNote { Label(note, systemImage: "waveform.path").font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("Transitions") } footer: {
                    Text("AutoMix finds the beat in both songs, overlaps them in time, swaps the bass and eases back to the new song's speed. Songs whose tempos are too far apart get a smooth fade. It works between songs stored on this iPhone, and not with surround or Dolby Atmos.")
                }
            }
            .navigationTitle("Sound").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() } }
            .alert("Save preset", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Save") { equalizer.save(as: name); name = "" }
                Button("Cancel", role: .cancel) { name = "" }
            }
        }
    }
    /// Says plainly when the equalizer has no effect on what is playing.
    private var reach: String {
        if player.usesDolby { return "This song is playing in Dolby, which iOS renders itself, so the equalizer has no effect on it. Turn off Dolby Atmos below to use the equalizer instead." }
        if player.isAppleMusic { return "Apple Music plays outside this app, so the equalizer can't reach it. Apple has its own under Settings, Apps, Music, EQ." }
        return "Works on your songs and on the sound of your music videos. YouTube's rules don't let apps change a video's sound, so YouTube is left as it is."
    }
    private static func name(_ hz: Float) -> String { hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))" }
}
