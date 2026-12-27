import XCTest
@testable import LyricsKit

final class LyricsKitTests: XCTestCase {
    private func sample() throws -> LyricsDocument {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample", withExtension: "ttml", subdirectory: "Fixtures"))
        return try TTMLParser.parse(String(contentsOf: url, encoding: .utf8))
    }

    func testTTMLSyllablesVoicesAndBackingVocals() throws {
        let doc = try sample()
        XCTAssertEqual(doc.lines.count, 9)
        XCTAssertEqual(doc.level, .syllable)
        XCTAssertEqual(doc.lines[0].text, "Paper lanterns on the water")
        XCTAssertEqual(doc.lines[0].words[0].syllables.map(\.text), ["Pa", "per"])
        XCTAssertEqual(doc.lines[0].start, 5)
        XCTAssertEqual(doc.lines.map(\.isSecondVoice), [false, false, true, true, false, false, true, false, false])
        XCTAssertEqual(doc.lines[3].background.map(\.text), ["with", "you"])
        XCTAssertEqual(doc.lines[0].translation, "Farolillos de papel sobre el agua")
    }
    func testTTMLRoundTrip() throws {
        let doc = try sample()
        let again = try TTMLParser.parse(TTMLWriter.write(doc))
        XCTAssertEqual(again.lines.map(\.text), doc.lines.map(\.text))
        XCTAssertEqual(again.lines.map(\.words), doc.lines.map(\.words))
        XCTAssertEqual(again.lines.map(\.background), doc.lines.map(\.background))
        XCTAssertEqual(again.lines.map(\.isSecondVoice), doc.lines.map(\.isSecondVoice))
    }
    func testTTMLErrors() {
        XCTAssertThrowsError(try TTMLParser.parse("<tt><p>"))
        XCTAssertThrowsError(try TTMLParser.parse("<html/>"))
    }
    func testLineOnlyTTML() throws {
        let doc = try TTMLParser.parse("<tt><body><div><p begin=\"1.5s\" end=\"3s\">Tom &amp; Ana sing</p></div></body></tt>")
        XCTAssertEqual(doc.level, .line)
        XCTAssertEqual(doc.lines[0].text, "Tom & Ana sing")
    }
    func testLRC() throws {
        let doc = try LRC.parse("[ar:x]\n[offset:500]\n[00:04.00][00:01.50]hello there\n[00:06.00]")
        XCTAssertEqual(doc.lines.map(\.start), [1, 3.5])
        XCTAssertEqual(doc.lines.map(\.end), [3.5, 5.5])
        XCTAssertEqual(doc.level, .line)
    }
    func testEnhancedLRC() throws {
        let doc = try LRC.parse("[00:01.00]<00:01.00>One <00:01.50>two <00:02.00>")
        XCTAssertEqual(doc.level, .word)
        XCTAssertEqual(doc.lines[0].words[1].syllables[0], Syllable("two", start: 1.5, end: 2))
        XCTAssertEqual(try LRC.parse(LRC.write(doc)).lines[0].words, doc.lines[0].words)
    }
    func testSRTAndPlainText() throws {
        XCTAssertEqual(try LyricsImporter.parse("1\n00:00:01,500 --> 00:00:03,000\n<i>Hi</i> you").lines[0].start, 1.5)
        XCTAssertEqual(try LyricsImporter.parse("one\n\ntwo").level, .unsynced)
    }
    func testActiveLineAndProgress() throws {
        let doc = try sample()
        XCTAssertNil(doc.activeLine(at: 1))
        XCTAssertEqual(doc.activeLine(at: 5.1), 0)
        XCTAssertEqual(Syllable("a", start: 1, end: 3).progress(at: 2), 0.5)
    }

    func testMatcherRejectsWrongSongs() {
        let song = TrackIdentity(title: "Hello", artist: "Adele", duration: 295, isrc: "GBBKS1500214")
        XCTAssertGreaterThanOrEqual(TrackMatcher.score(song, .init(title: "Hello", artist: "Adele", duration: 296)), TrackMatcher.threshold)
        XCTAssertEqual(TrackMatcher.score(song, .init(title: "Hello", artist: "Lionel Richie", duration: 295)), 0)
        XCTAssertEqual(TrackMatcher.score(song, .init(title: "Hello (Live)", artist: "Adele", duration: 295)), 0)
        XCTAssertEqual(TrackMatcher.score(song, .init(title: "Hello", artist: "Adele", duration: 360)), 0)
        XCTAssertEqual(TrackMatcher.score(song, .init(title: "x", artist: "y", isrc: "gbbks1500214")), 1)
    }
    func testMatcherAcceptsHarmlessDifferences() {
        let song = TrackIdentity(title: "Calm Down", artist: "Rema & Selena Gomez", duration: 239)
        XCTAssertGreaterThanOrEqual(TrackMatcher.score(song, .init(title: "Calm Down (feat. Selena Gomez)", artist: "Rema", duration: 239)), TrackMatcher.threshold)
        XCTAssertEqual(TrackMatcher.version("Live Forever"), [])
    }
    func testRankingPrefersTimingThenOrder() {
        func result(_ id: String, _ provider: String, timed: Bool, match: Double = 1) -> LyricsResult {
            let word = Word([Syllable("a", start: timed ? 1 : nil, end: timed ? 2 : nil)])
            return .init(id: id, providerID: provider, providerName: provider, document: .init(lines: [.init(id: 0, start: 1, words: [word])]), match: match)
        }
        let list = [result("line", "first", timed: false), result("word", "second", timed: true), result("wrong", "first", timed: true, match: 0.2)]
        XCTAssertEqual(ProviderManager.rank(list, order: ["first", "second"], strictOrder: false).map(\.id), ["word", "line"])
        XCTAssertEqual(ProviderManager.rank(list, order: ["first", "second"], strictOrder: true).map(\.id), ["line", "word"])
    }

    func testTapToSync() {
        var session = SyncSession(text: "Pa|per boat\n>home")
        XCTAssertEqual(session.total, 4)
        for time in [1.0, 1.5, 2.0, 9.0] { session.tap(at: time) }
        XCTAssertTrue(session.isFinished)
        XCTAssertEqual(session.document.lines[0].words[0].syllables[0], Syllable("Pa", start: 1, end: 1.5))
        XCTAssertEqual(session.document.lines[0].end, 4, "A long gap must not stretch the last word")
        XCTAssertTrue(session.document.lines[1].isSecondVoice)
        XCTAssertTrue(LyricsValidator.check(session.document).isEmpty)
        session.undo()
        XCTAssertEqual(session.cursor, 3)
        XCTAssertNil(session.document.lines[1].start)
    }
    func testValidatorFindsBadTiming() {
        let line = LyricLine(id: 0, start: 2, end: 1, words: [Word([Syllable("a", start: 2, end: 3)]), Word([Syllable("b", start: 1, end: 2)])])
        XCTAssertEqual(LyricsValidator.check(.init(lines: [line])).count, 2)
    }
    func testBackdropRules() {
        XCTAssertEqual(BackdropRules.decide(audio: .localFile, video: .localFile), .synced)
        for audio in [AudioOrigin.appleMusic, .spotify, .youtube] {
            XCTAssertNotEqual(BackdropRules.decide(audio: audio, video: .localFile), .synced)
        }
        XCTAssertNotEqual(BackdropRules.decide(audio: .localFile, video: .youtube), .synced)
    }

    // MARK: AI lyrics

    func testDraftSplitsLinesAndDropsMusicNotes() throws {
        let heard = [HeardWord(" [Music]", 0, 4), HeardWord(" Paper", 5, 5.6), HeardWord(" boats,", 5.6, 6.2), HeardWord("♪", 6.2, 6.5),
                     HeardWord(" sail", 8, 8.4), HeardWord(" home.", 8.4, 9)]
        let doc = try AIAlignment.draft(from: heard)
        XCTAssertEqual(doc.lines.map(\.text), ["Paper boats", "sail home"])
        XCTAssertEqual(doc.lines[0].words[0].syllables.map(\.text), ["Pa", "per"])
        XCTAssertEqual(doc.lines[0].words[0].syllables.last?.end, 5.6)
        XCTAssertThrowsError(try AIAlignment.draft(from: [HeardWord("[Music]", 0, 9)]))
    }
    func testAlignKeepsWordsAndFillsGaps() throws {
        let doc = try LyricsImporter.parse("Every light on the water\nTurns to gold")
        let heard = [HeardWord("every", 1, 1.5), HeardWord("lite", 1.5, 2), HeardWord("the", 2.4, 2.6), HeardWord("water", 2.6, 3.2),
                     HeardWord("turns", 5, 5.4), HeardWord("two", 5.4, 5.6), HeardWord("gold", 5.6, 6.5)]
        let out = try AIAlignment.align(doc, to: heard)
        XCTAssertEqual(out.lines.map(\.text), doc.lines.map(\.text))
        XCTAssertEqual(out.lines[0].start, 1)
        XCTAssertEqual(out.lines[1].start, 5)
        let on = try XCTUnwrap(out.lines[0].words[2].syllables.first)
        XCTAssertGreaterThanOrEqual(on.start ?? 0, 2); XCTAssertLessThanOrEqual(on.end ?? 9, 2.41)
        XCTAssertTrue(LyricsValidator.check(out).isEmpty)
        XCTAssertThrowsError(try AIAlignment.align(doc, to: [HeardWord("completely", 1, 2), HeardWord("different", 2, 3)]))
    }
    func testAlignUsesLineTimesForRepeats() throws {
        let doc = try LRC.parse("[00:01.00]light it up\n[00:20.00]light it up\n[00:23.00]")
        let heard = [HeardWord("light", 20, 20.4), HeardWord("it", 20.4, 20.6), HeardWord("up", 20.6, 21)]
        let out = try AIAlignment.align(doc, to: heard)
        XCTAssertEqual(out.lines[1].start, 20)
        XCTAssertLessThan(out.lines[0].start ?? 99, 3)
    }
    func testSyllables() {
        for (word, parts) in ["lantern": ["lan", "tern"], "table": ["ta", "ble"], "home": ["home"], "walked": ["walked"], "wanted": ["wan", "ted"],
                              "water": ["wa", "ter"], "together": ["to", "ge", "ther"], "さくら": ["さ", "く", "ら"], "don't": ["don't"]] {
            XCTAssertEqual(Syllabifier.split(word), parts, word)
        }
    }

    // MARK: New sources

    func testMusixmatchRichSync() throws {
        let doc = try MusixmatchFormat.richSync(#"[{"ts":1.5,"te":3,"l":[{"c":"One","o":0},{"c":" ","o":0.4},{"c":"two","o":0.5}],"x":"One two"}]"#)
        XCTAssertEqual(doc.lines[0].text, "One two")
        XCTAssertEqual(doc.lines[0].words[1].syllables[0], Syllable("two", start: 2, end: 3))
    }
    func testNetEase() throws {
        let doc = try XCTUnwrap(NetEaseFormat.parse(karaoke: "[1000,2000](0,500)Don't(0,1) (0,151)go", lines: nil, translation: "[00:01.10]No te vayas"))
        XCTAssertEqual(doc.lines[0].text, "Don't go")
        XCTAssertEqual(doc.lines[0].translation, "No te vayas")
        let plain = try XCTUnwrap(NetEaseFormat.parse(karaoke: nil, lines: "[00:00.00]作词 : Someone\n[00:02.00]Hello", translation: nil))
        XCTAssertEqual(plain.lines.map(\.text), ["Hello"])
    }
    func testYouTubeText() {
        XCTAssertEqual(YouTubeData.seconds("PT1H2M3S"), 3723)
        XCTAssertEqual(YouTubeData.playlistID(from: "https://music.youtube.com/playlist?list=PLabc123DEF_456-x"), "PLabc123DEF_456-x")
        let topic = YouTubeData.identity(title: "Hello", channel: "Adele - Topic", duration: 295, id: "x")
        XCTAssertEqual([topic.title, topic.artist], ["Hello", "Adele"])
        let video = YouTubeData.identity(title: "Adele - Hello (Official Music Video)", channel: "AdeleVEVO", duration: 367, id: "x")
        XCTAssertEqual([video.title, video.artist], ["Hello", "Adele"])
    }

    /// Asks the real servers, only when the build sets GMUSIC_LIVE. A server being down must not fail the build.
    func testLiveSources() async throws {
        guard ProcessInfo.processInfo.environment["GMUSIC_LIVE"] != nil else { throw XCTSkip("Live check is off") }
        let song = TrackIdentity(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", duration: 200, isrc: "USUG11904206")
        var noISRC = song; noISRC.isrc = nil
        // Shapes only: no lyric text is written to the log.
        for address in ["https://lrc.red/s/USUG11904206.song.json", "https://lrc.red/search.json?q=blinding%20lights%20the%20weeknd",
                        "https://music.xianqiao.wang/neteaseapiv2/search?limit=3&type=1&keywords=blinding%20lights%20the%20weeknd"] {
            do {
                let data = try await HTTP.get(address, [:]) ?? Data()
                let root = try? JSONSerialization.jsonObject(with: data)
                func shape(_ value: Any?, _ depth: Int) -> String {
                    if let object = value as? [String: Any] { return depth == 0 ? "{…}" : "{" + object.keys.sorted().prefix(14).map { "\($0):\(shape(object[$0], depth - 1))" }.joined(separator: ",") + "}" }
                    if let list = value as? [Any] { return "[\(list.count) " + (depth == 0 ? "" : shape(list.first, depth - 1)) + "]" }
                    return value == nil ? "not JSON, \(data.count) bytes" : value is String ? "text" : "number"
                }
                print("LIVE: shape \(address.prefix(60)): \(shape(root, 4))")
            } catch { print("LIVE: shape \(address.prefix(60)): error \(error)") }
        }
        for provider in [UnisonProvider(), LRCLIBProvider(), LRCRedProvider(), BetterLyricsProvider(key: nil), NetEaseProvider()] as [any LyricsProvider] {
            for (label, track) in [("isrc", song), ("search", noISRC)] {
                do {
                    let found = try await provider.lyrics(for: track)
                    print("LIVE: \(provider.name) [\(label)]: \(found.count) found, " + found.prefix(3).map { "\($0.document.level.label), \($0.document.lines.count) lines, match \(String(format: "%.2f", $0.match))" }.joined(separator: "; "))
                } catch { print("LIVE: \(provider.name) [\(label)]: error \(error)") }
            }
        }
    }
}
