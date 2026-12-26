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
}
