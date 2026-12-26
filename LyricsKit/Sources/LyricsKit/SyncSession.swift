import Foundation

/// The tap-to-sync logic behind Lyrics Studio, kept free of UI so it can be tested.
/// Type "lan|terns" to split a word into syllables and start a line with ">" for the second voice.
public struct SyncSession: Codable, Sendable {
    public private(set) var document: LyricsDocument
    public private(set) var cursor = 0
    private var undoStack: [Snapshot] = []
    private struct Snapshot: Codable, Sendable { var document: LyricsDocument; var cursor: Int }
    private struct Slot { var line: Int; var word: Int; var syllable: Int }

    public init(text: String) {
        let rows = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        document = LyricsDocument(lines: rows.enumerated().map { (index, row) -> LyricLine in
            let second = row.hasPrefix(">")
            let words = (second ? String(row.dropFirst()) : row).split(whereSeparator: \.isWhitespace).map { raw -> Word in
                Word(raw.split(separator: "|").map { Syllable(String($0)) })
            }.filter { !$0.syllables.isEmpty }
            return LyricLine(id: index, words: words, isSecondVoice: second)
        }.filter { !$0.words.isEmpty })
        for i in document.lines.indices { document.lines[i].id = i }
    }
    public init(document: LyricsDocument) { self.document = document; cursor = slots.count }

    private var slots: [Slot] {
        document.lines.indices.flatMap { l in document.lines[l].words.indices.flatMap { w in
            document.lines[l].words[w].syllables.indices.map { Slot(line: l, word: w, syllable: $0) } } }
    }
    public var total: Int { slots.count }
    public var isFinished: Bool { cursor >= total }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var currentLine: Int? { let all = slots; return cursor < all.count ? all[cursor].line : nil }
    public func isCurrent(line: Int, word: Int, syllable: Int) -> Bool {
        let all = slots
        guard cursor < all.count else { return false }
        return all[cursor].line == line && all[cursor].word == word && all[cursor].syllable == syllable
    }

    /// Starts the current syllable, closing the one before it.
    public mutating func tap(at time: Double) {
        let all = slots
        guard cursor < all.count else { return }
        save()
        // Keep a long pause between lines as a pause, not one stretched syllable.
        if cursor > 0 { close(all[cursor - 1], at: all[cursor - 1].line == all[cursor].line ? time : min(time, lastStart(all) + 2)) }
        update(all[cursor]) { $0.start = time; $0.end = nil }
        cursor += 1
        if cursor == all.count { close(all[cursor - 1], at: time + 1) }
        refreshLines()
    }
    /// Ends the syllable being sung, for the last word before a break.
    public mutating func release(at time: Double) {
        let all = slots
        guard cursor > 0, cursor <= all.count else { return }
        save(); update(all[cursor - 1]) { $0.end = max(time, ($0.start ?? time) + 0.05) }; refreshLines()
    }
    public mutating func undo() {
        guard let last = undoStack.popLast() else { return }
        document = last.document; cursor = last.cursor
    }
    public mutating func moveCursor(toLine line: Int) {
        save(); cursor = slots.firstIndex { $0.line == line } ?? cursor
    }
    public mutating func nudgeAll(by seconds: Double) { save(); document = document.shifted(by: seconds) }
    public mutating func nudge(line: Int, by seconds: Double) {
        guard document.lines.indices.contains(line) else { return }
        save()
        document.lines[line] = LyricsDocument(lines: [document.lines[line]]).shifted(by: seconds).lines[0]
    }

    private func lastStart(_ all: [Slot]) -> Double {
        let s = all[cursor - 1]
        return document.lines[s.line].words[s.word].syllables[s.syllable].start ?? 0
    }
    private mutating func save() {
        undoStack.append(Snapshot(document: document, cursor: cursor))
        if undoStack.count > 200 { undoStack.removeFirst() }
    }
    private mutating func close(_ slot: Slot, at time: Double) {
        update(slot) { if $0.end == nil, let start = $0.start { $0.end = max(time, start + 0.05) } }
    }
    private mutating func update(_ slot: Slot, _ change: (inout Syllable) -> Void) {
        change(&document.lines[slot.line].words[slot.word].syllables[slot.syllable])
    }
    private mutating func refreshLines() {
        for i in document.lines.indices {
            let all = document.lines[i].words.flatMap(\.syllables)
            document.lines[i].start = all.compactMap(\.start).min()
            document.lines[i].end = all.compactMap { $0.end ?? $0.start }.max()
        }
    }
}
