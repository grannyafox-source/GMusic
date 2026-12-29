import CoreML
import XCTest
@testable import LyricsKit

final class SoundTests: XCTestCase {
    private let song = TrackIdentity(title: "Song", artist: "Singer", duration: 200)

    func testLrcmuxReply() throws {
        let json = #"{"track":{"title":"Song","artist":"Singer","duration":200},"meta":{"source":{"id":"kugou","name":"KuGou"},"level":"word"},"lines":[{"text":"Paper boats","start":1000,"end":3000,"words":[{"text":"Pa","start":1000,"end":1400},{"text":"per ","start":1400,"end":1900},{"text":"boats","start":1900,"end":3000}]},{"text":"","start":3000,"end":4000}]}"#
        let result = try XCTUnwrap(LrcmuxProvider.best.read(Data(json.utf8), for: song).first)
        XCTAssertEqual(result.document.lines.count, 1)
        XCTAssertEqual(result.document.lines[0].text, "Paper boats"); XCTAssertEqual(result.document.level, .syllable)
        XCTAssertEqual(result.document.lines[0].words[0].syllables[1].end, 1.9); XCTAssertEqual(result.providerName, "KuGou through lrcmux")
        let genius = #"{"track":{"title":"Song","artist":"Singer"},"meta":{"source":{"id":"genius","name":"Genius"},"level":"none"},"lines":[{"text":"One"},{"text":"Two words"}]}"#
        let plain = try XCTUnwrap(LrcmuxProvider.genius.read(Data(genius.utf8), for: song).first)
        XCTAssertEqual(plain.document.level, .unsynced); XCTAssertEqual(plain.document.lines.map(\.text), ["One", "Two words"])
    }
    func testLyricaReply() throws {
        let words = #"{"status":"success","data":{"source":"apple_music","artist":"Singer","title":"Song","timed_lyrics":[{"text":"Look up","start_time":500,"end_time":1500,"words":[{"word":"Look","start":500,"end":900},{"word":"up","start":900,"end":1500}]}]}}"#
        let timed = try XCTUnwrap(LyricaProvider.read(Data(words.utf8), for: song, tag: "timed"))
        XCTAssertEqual(timed.document.lines[0].text, "Look up"); XCTAssertEqual(timed.document.level, .word); XCTAssertEqual(timed.providerName, "Apple Music through Lyrica")
        XCTAssertNil(try LyricaProvider.read(Data(#"{"status":"error"}"#.utf8), for: song, tag: "timed"))
        XCTAssertEqual(LyricaProvider.url(" 192.168.1.20:9999/ ")?.absoluteString, "http://192.168.1.20:9999")
        XCTAssertNil(LyricaProvider.url("")); XCTAssertNil(LyricaProvider.url("ftp://x"))
    }
    func testDolbyDescription() {
        // 768 kbit/s, one independent stream of 5.1 sound; then the same with the Atmos extension and 16 placed sounds.
        XCTAssertEqual(SoundKind.fromDEC3(Data([0x18, 0x00, 0x20, 0x0F, 0x00])).kind, .dolby)
        let atmos = SoundKind.fromDEC3(Data([0x18, 0x00, 0x20, 0x0F, 0x00, 0x01, 0x10]))
        XCTAssertEqual(atmos.kind, .atmos); XCTAssertEqual(atmos.objects, 16)
        XCTAssertEqual(SoundKind.fromDEC3(Data()).kind, .dolby)
    }

    private func tone(_ hz: Double, _ level: Float, _ seconds: Double, rate: Double = 44100) -> [Float] { (0..<Int(seconds * rate)).map { level * Float(sin(Double($0) / rate * 2 * .pi * hz)) } }
    private func strength(_ x: ArraySlice<Float>, _ hz: Double, rate: Double = 44100) -> Double {
        var c = 0.0, s = 0.0
        for (n, v) in x.enumerated() { let a = Double(n) / rate * 2 * .pi * hz; c += Double(v) * cos(a); s += Double(v) * sin(a) }
        return 2 * (c * c + s * s).squareRoot() / Double(x.count)
    }

    func testEqualizerFilter() throws {
        let curve = EqualizerCurve(gains: [0, 0, 6, 0, 0, -12, 0, 0, 9, 0], boost: -3, keepsLevel: false)
        let filter = try XCTUnwrap(EqualizerFilter(channels: 2, rate: 48000, curve: nil))
        filter.set(curve)
        for (hz, wanted) in [(125.0, 3.0), (1000, -15), (8000, 6)] {
            var left = tone(hz, 0.1, 1, rate: 48000), right = tone(hz, 0.05, 1, rate: 48000)
            left.withUnsafeMutableBufferPointer { l in right.withUnsafeMutableBufferPointer { r in
                var at = 0
                while at < 48000 { filter.process([l.baseAddress! + at, r.baseAddress! + at], frames: min(1024, 48000 - at)); at += 1024 }
            } }
            for (x, base) in [(left, 0.1), (right, 0.05)] { XCTAssertEqual(20 * log10(strength(x[24000...], hz, rate: 48000) / base), wanted, accuracy: 0.6, "\(hz) Hz") }
        }
        // A big boost must stay under full scale.
        filter.set(EqualizerCurve(boost: 12))
        var loud = tone(440, 0.9, 1, rate: 48000), other = loud
        loud.withUnsafeMutableBufferPointer { l in other.withUnsafeMutableBufferPointer { r in filter.process([l.baseAddress!, r.baseAddress!], frames: 48000) } }
        XCTAssertLessThanOrEqual(loud.map(abs).max()!, 0.99)
    }

    func testRemaster() throws {
        var random = SystemRandomNumberGenerator()
        func noise(_ level: Float, _ low: Double) -> [Float] { var f = Biquad.lowPass(low, 44100); return (0..<44100 * 20).map { _ in f.run(Float.random(in: -1...1, using: &random)) * level } }
        func stereo(_ m: [Float], _ s: [Float]) -> StereoSound { StereoSound(left: zip(m, s).map(+), right: zip(m, s).map(-)) }
        let quiet = stereo(noise(0.15, 2000), noise(0.03, 2000)), guide = stereo(noise(0.35, 6000), noise(0.12, 6000))
        let profile = try Remaster.measure(guide, rate: 44100), before = try Remaster.measure(quiet, rate: 44100)
        let (out, report) = try Remaster.apply(profile, to: quiet, rate: 44100)
        let after = try Remaster.measure(out, rate: 44100)
        func db(_ a: Float, _ b: Float) -> Float { 20 * log10(a / b) }
        print("LIVE: remaster: level \(db(before.middleLevel, profile.middleLevel)) dB off before, \(db(after.middleLevel, profile.middleLevel)) after, peak \(report.peak)")
        XCTAssertEqual(db(after.middleLevel, profile.middleLevel), 0, accuracy: 1.2)
        XCTAssertLessThanOrEqual(report.peak, 0.8901)
        // Tone at 200 Hz against 4 kHz has to move toward the reference.
        let low = Remaster.points.firstIndex { $0 > 200 }!, high = Remaster.points.firstIndex { $0 > 4000 }!
        let tilt = { (p: Remaster.Profile) in db(p.middle[high], p.middle[low]) }
        print("LIVE: remaster tilt: reference \(tilt(profile)), before \(tilt(before)), after \(tilt(after))")
        XCTAssertLessThan(abs(tilt(after) - tilt(profile)), abs(tilt(before) - tilt(profile)) * 0.5)
        // Nothing may be shifted in time.
        var click = [Float](repeating: 0, count: 40000); click[20000] = 1
        let flat = Remaster.filter(click, Remaster.taps([Float](repeating: 0, count: 61), 44100))
        XCTAssertEqual(flat.indices.max { abs(flat[$0]) < abs(flat[$1]) }, 20000); XCTAssertEqual(flat[20000], 1, accuracy: 0.02)
        XCTAssertThrowsError(try Remaster.measure(StereoSound(left: [0], right: [0]), rate: 44100))
    }

    func testTransformsUndoEachOther() {
        let transform = DemucsTransform(), size = DemucsTransform.bins * DemucsTransform.frames * 2
        let x = tone(330, 0.4, 7.8).prefix(DemucsTransform.length) + [Float](repeating: 0, count: max(0, DemucsTransform.length - Int(7.8 * 44100)))
        let spectrum = UnsafeMutablePointer<Float>.allocate(capacity: size); defer { spectrum.deallocate() }
        transform.forward(Array(x), into: spectrum)
        var back = [Float](repeating: 0, count: x.count)
        transform.inverse(spectrum, addingTo: &back)
        // Demucs leaves the outermost samples to its other half and to the overlap.
        XCTAssertLessThan((4096..<x.count - 4096).map { abs(x[$0] - back[$0]) }.max()!, 0.001)
    }

    /// Runs the converted Demucs on a real song and compares it with what the original PyTorch version made of it.
    func testVocalsMatchDemucs() throws {
        guard let path = ProcessInfo.processInfo.environment["GMUSIC_MODEL"] else { throw XCTSkip("No model") }
        let folder = URL(filePath: path)
        func read(_ name: String) throws -> StereoSound {
            let data = try Data(contentsOf: folder.appending(path: name)), all = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            return StereoSound(left: Array(all[0..<all.count / 2]), right: Array(all[(all.count / 2)...]))
        }
        let song = try read("song.f32"), wanted = try read("vocals.f32")
        for name in ["VocalSplit", "VocalSplitFull"] where FileManager.default.fileExists(atPath: folder.appending(path: name + ".mlpackage").path) {
            let compiled = try MLModel.compileModel(at: folder.appending(path: name + ".mlpackage"))
            let began = Date.now
            let got = try VocalSplitter(compiled: compiled, units: .cpuOnly).vocals(of: song)
            var signal = 0.0, error = 0.0, whole = 0.0
            for n in wanted.left.indices { signal += Double(wanted.left[n] * wanted.left[n]); error += pow(Double(wanted.left[n] - got.left[n]), 2); whole += Double(song.left[n] * song.left[n]) }
            let match = 10 * log10(signal / error)
            print("LIVE: \(name): \(match) dB match with the original Demucs, error \(10 * log10(whole / error)) dB under the song, \(Double(song.count) / 44100) s of music in \(Date.now.timeIntervalSince(began)) s on this Mac's processor")
            XCTAssertGreaterThan(match, 20)
        }
    }

    func testLiveRelays() async throws {
        guard ProcessInfo.processInfo.environment["GMUSIC_LIVE"] != nil else { throw XCTSkip("Live check is off") }
        let track = TrackIdentity(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", duration: 200, isrc: "USUG11904206")
        for address in ["https://api.lrcmux.dev/sources", "https://api.lrcmux.dev/get?artist=The%20Weeknd&title=Blinding%20Lights&sources=genius", "https://api.lrcmux.dev/get?artist=The%20Weeknd&title=Blinding%20Lights&sources=!deezer,!lrclib&level=none"] {
            if let (data, reply) = try? await URLSession.shared.data(from: URL(string: address)!) {
                let root = try? JSONSerialization.jsonObject(with: data), code = (reply as? HTTPURLResponse)?.statusCode ?? 0
                // Lyric text is never written to the log.
                let ids = (root as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? ((root as? [String: Any])?["sources"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
                print("LIVE: lrcmux \(address.dropFirst(23)): \(code), sources \(ids), \(((root as? [String: Any])?["detail"] as? String) ?? "") \((root as? [String: Any])?["meta"] ?? "")")
            }
        }
        for provider in [LrcmuxProvider.best, .genius] {
            do {
                let found = try await provider.lyrics(for: track)
                print("LIVE: \(provider.name): " + (found.first.map { "\($0.providerName), \($0.document.level.label), \($0.document.lines.count) lines, match \($0.match)" } ?? "nothing"))
            } catch { print("LIVE: \(provider.name): error \(error)") }
        }
    }
}
