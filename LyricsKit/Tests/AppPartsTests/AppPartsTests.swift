import AVFoundation
import SwiftUI
import XCTest
@testable import LyricsKit

/// Checks app code that needs Apple frameworks but not an iPhone. The sources are links to the files in App.
@MainActor
final class AppPartsTests: XCTestCase {
    private func song(_ hz: Double, seconds: Double, channels: AVAudioChannelCount) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".caf")
        let layout = channels == 6 ? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A)! : AVAudioChannelLayout(layoutTag: channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo)!
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, interleaved: false, channelLayout: layout)
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(44100 * seconds))!
        buffer.frameLength = buffer.frameCapacity
        for c in 0..<Int(channels) { for n in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][n] = Float(sin(Double(n) / 44100 * 2 * .pi * hz * (c == 1 ? 1.5 : 1))) * 0.3 } }
        try file.write(from: buffer)
        return url
    }

    func testEverySongLayoutPlays() throws {
        for channels: AVAudioChannelCount in [1, 2, 6] {
            for surround in [false, true] {
                let graph = SongGraph(offline: true)
                let length = try graph.load(song(440, seconds: 6, channels: channels), at: 1, surround: surround)
                XCTAssertEqual(length, 6, accuracy: 0.01)
                try graph.play()
                let level = try graph.render(seconds: 1.5)
                print("LIVE: \(channels) channels, surround \(surround): level \(level), time \(graph.time)")
                XCTAssertGreaterThan(level, 0.005)
                XCTAssertEqual(graph.time, 2.5, accuracy: 0.05)
                // Seeking while playing must not disturb the engine.
                _ = try graph.load(song(330, seconds: 6, channels: 2), at: 3, surround: !surround)
                try graph.play()
                XCTAssertGreaterThan(try graph.render(seconds: 1), 0.005)
                graph.stop()
            }
        }
    }
    /// Silence, then a tone from the given second on.
    private func lateTone(from start: Double, seconds: Double, rate: Double = 44100, hz: Double = 1000, level: Float = 0.5) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * seconds))!
        buffer.frameLength = buffer.frameCapacity
        for c in 0..<2 { for n in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][n] = Double(n) < start * rate ? 0 : Float(sin(Double(n) / 44100 * 2 * .pi * hz)) * level } }
        try file.write(from: buffer)
        return url
    }

    /// The next song must come in exactly where the plan says, or beats will not line up.
    func testNextSongComesInOnTime() throws {
        for (lead, oldRate, newRate) in [(1.0, 44100.0, 44100.0), (2.5, 44100, 44100), (2, 44100, 48000), (2, 48000, 44100)] {
            let graph = SongGraph(offline: true)
            _ = try graph.load(lateTone(from: 99, seconds: 12, rate: oldRate), at: 0, surround: false)
            try graph.play()
            _ = try graph.render(seconds: 4 - lead)
            try graph.beginMix(to: lateTone(from: 6, seconds: 12, rate: newRate), plan: MixPlan(outAt: 4, inAt: 1, length: 4, rate: 1, isBeatMatched: true))
            var rendered = 4 - lead
            while rendered < 11, try graph.render(seconds: 0.01) < 0.05 { rendered += 0.01; graph.step() }
            print("LIVE: clock overlap, lead \(lead), \(oldRate) to \(newRate): tone due after 9.0 s, out after \(rendered) s, clock \(graph.time) (6.0 expected)")
            XCTAssertEqual(rendered, 9, accuracy: 0.03)
            XCTAssertEqual(graph.time, 6, accuracy: 0.03)
            graph.stop()
        }
    }

    /// A tone starts 2 seconds into the file. The clock must read 2 seconds when it comes out.
    func testClockMatchesTheEar() throws {
        let url = try lateTone(from: 2, seconds: 5)
        for surround in [false, true] {
            for start in [0.0, 1.0] {
                let graph = SongGraph(offline: true)
                _ = try graph.load(url, at: start, surround: surround)
                try graph.play()
                var rendered = 0.0
                while rendered < 3, try graph.render(seconds: 0.01) < 0.05 { rendered += 0.01 }
                print("LIVE: clock from \(start), surround \(surround): tone out after \(rendered) s, clock \(graph.time)")
                XCTAssertEqual(graph.time, 2, accuracy: 0.04)
                graph.stop()
            }
        }
    }

    func testOverlapHandsOver() throws {
        let graph = SongGraph(offline: true)
        graph.setEqualizer(EqualizerCurve(gains: [6, 5, 3, 0, -2, 0, 2, 3, 3, 2]))
        var handed = 0, ended = 0
        graph.onHandover = { handed += 1 }; graph.onEnd = { ended += 1 }
        _ = try graph.load(song(440, seconds: 10, channels: 2), at: 0, surround: false)
        try graph.play()
        _ = try graph.render(seconds: 3.6)
        let plan = MixPlan(outAt: 4, inAt: 1, length: 4, rate: 1.04, isBeatMatched: true)
        try graph.beginMix(to: song(330, seconds: 20, channels: 2), plan: plan)
        XCTAssertTrue(graph.isMixing)
        var quietest: Float = 1
        for _ in 0..<460 { quietest = min(quietest, try graph.render(seconds: 1.0 / 30)); graph.step() }
        XCTAssertEqual(handed, 1)
        XCTAssertFalse(graph.isMixing)
        XCTAssertGreaterThan(quietest, 0.005, "there must be no gap")
        // 15.3 seconds after the start of the first render, the new song began at 1.0 about 4.4 seconds in.
        print("LIVE: overlap ended at \(graph.time), quietest \(quietest), ends \(ended)")
        // The new song plays 4% fast for 4 seconds, then eases back over 6.48.
        XCTAssertEqual(graph.time, 1 + (3.6 + 460.0 / 30 - 4) + 0.16 + 0.13, accuracy: 0.06)
    }

    /// The song player's equalizer and the video equalizer must sound the same.
    func testBothEqualizersAgree() throws {
        let curve = EqualizerCurve(gains: [0, 0, 0, 0, 0, 8, 0, 0, 0, 0], boost: 0, keepsLevel: true)
        for hz in [1000.0, 1400, 250] {
            let url = try lateTone(from: 0, seconds: 4, hz: hz, level: 0.1)
            func level(_ curve: EqualizerCurve?) throws -> Float { let g = SongGraph(offline: true); g.setEqualizer(curve); _ = try g.load(url, at: 0, surround: false); try g.play(); _ = try g.render(seconds: 1); defer { g.stop() }; return try g.render(seconds: 1) }
            let song = 20 * log10(try level(curve) / level(nil))
            let filter = try XCTUnwrap(EqualizerFilter(channels: 1, rate: 44100, curve: curve))
            var x = (0..<88200).map { Float(sin(Double($0) / 44100 * 2 * .pi * hz)) * 0.1 }
            x.withUnsafeMutableBufferPointer { filter.process([$0.baseAddress!], frames: 88200) }
            let video = 20 * log10((x[44100...].map { $0 * $0 }.reduce(0, +) / 44100).squareRoot() / (0.1 / Float(2).squareRoot()))
            print("LIVE: equalizer at \(hz) Hz: song \(song) dB, video \(video) dB")
            XCTAssertEqual(song, video, accuracy: 1.2)
        }
    }

    func testLyricLetters() throws {
        // Drawing needs a graphics chip, which the build machine may lack, so this runs only when asked.
        guard ProcessInfo.processInfo.environment["GMUSIC_DRAW"] != nil else { throw XCTSkip("Drawing check is off") }
        let words = [Word([Syllable("Slow", start: 1, end: 1.4), Syllable("ly", start: 1.4, end: 3.4)]), Word([Syllable("now", start: 3.6, end: 4)]), Word([Syllable("home", start: 4, end: 6)])]
        func line(_ time: Double?, _ look: LyricStyle.Look, _ weight: LyricStyle.Thickness) -> some View {
            LyricText(words: words, time: time, base: 0.42, size: 44, style: LyricStyle(look: look, thickness: weight), trailing: false).frame(width: 380, alignment: .leading)
        }
        let sheet = VStack(alignment: .leading, spacing: 14) {
            line(nil, .solid, .normal); line(1.3, .solid, .bold); line(2.2, .solid, .bold); line(2.9, .solid, .bold); line(5, .solid, .heavy)        }.padding(24).background(LinearGradient(colors: [.teal, .brown], startPoint: .top, endPoint: .bottom))
        let renderer = ImageRenderer(content: sheet)
        var drawn: CGImage?
        renderer.render(rasterizationScale: 2) { size, draw in
            guard let page = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            page.scaleBy(x: 2, y: 2); draw(page); drawn = page.makeImage()
        }
        let image = try XCTUnwrap(drawn)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]))
        let text = data.base64EncodedString()
        var at = text.startIndex
        while at < text.endIndex { let end = text.index(at, offsetBy: 3000, limitedBy: text.endIndex) ?? text.endIndex; print("SHOT:letters:" + text[at..<end]); at = end }
    }
}
