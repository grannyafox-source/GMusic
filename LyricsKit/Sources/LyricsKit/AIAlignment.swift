import Foundation

/// One word that the speech model heard, with its timing.
public struct HeardWord: Codable, Hashable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public init(_ text: String, _ start: Double, _ end: Double) { self.text = text; self.start = start; self.end = end }
}

public enum AIAlignmentError: LocalizedError, Equatable {
    case nothingHeard, wordsDoNotMatch
    public var errorDescription: String? {
        switch self {
        case .nothingHeard: return "No singing was recognized in this song."
        case .wordsDoNotMatch: return "These lyrics don't match what was heard, so no timing was added. Check that they belong to this song."
        }
    }
}

/// Turns speech recognition into lyrics. Everything it returns is a draft for a person to check.
public enum AIAlignment {
    /// Removes the notes a model writes for music, such as "[Music]" and "♪".
    public static func clean(_ heard: [HeardWord]) -> [HeardWord] {
        var out: [HeardWord] = []
        var closing: Character?
        for word in heard.sorted(by: { $0.start < $1.start }) {
            var text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let end = closing {
                if text.contains(end) { closing = nil }
                continue
            }
            if let first = text.first, let end = ["[": "]", "(": ")", "*": "*"][String(first)].flatMap(\.first) {
                if !text.dropFirst().contains(end) { closing = end }
                continue
            }
            text.removeAll { "♪♫".contains($0) }
            guard text.contains(where: { $0.isLetter || $0.isNumber }), word.end > word.start else { continue }
            out.append(HeardWord(text, word.start, word.end))
        }
        return out
    }

    /// Builds lyrics from nothing but the recording.
    public static func draft(from raw: [HeardWord], language: String? = nil) throws -> LyricsDocument {
        let heard = clean(raw)
        guard !heard.isEmpty else { throw AIAlignmentError.nothingHeard }
        var lines: [[HeardWord]] = [[]]
        for word in heard {
            if let last = lines[lines.count - 1].last {
                let count = lines[lines.count - 1].count
                let letters = lines[lines.count - 1].reduce(0) { $0 + $1.text.count + 1 }
                let endsSentence = last.text.last.map { ".!?。！？".contains($0) } ?? false
                let endsPhrase = last.text.last.map { ",;:、，".contains($0) } ?? false
                if word.start - last.end > 0.7 || (endsSentence && count >= 2) || (endsPhrase && letters > 24) || letters + word.text.count > 42 { lines.append([]) }
            }
            lines[lines.count - 1].append(word)
        }
        return LyricsDocument(lines: lines.enumerated().map { index, words in
            let tidy = words.enumerated().map { i, word -> Word in
                var text = word.text
                if i == words.count - 1 { while let last = text.last, ".,;:".contains(last) { text.removeLast() } }
                return timedWord(text, word.start, word.end)
            }
            return LyricLine(id: index, start: words.first?.start, end: words.last?.end, words: tidy)
        }, language: language)
    }

    /// Keeps the words of existing lyrics and adds word and syllable timing from the recording.
    public static func align(_ document: LyricsDocument, to raw: [HeardWord]) throws -> LyricsDocument {
        let heard = clean(raw)
        guard !heard.isEmpty else { throw AIAlignmentError.nothingHeard }
        struct Slot { var line: Int; var word: Int; var key: String; var length: Int; var time: (Double, Double)? }
        var slots: [Slot] = []
        for (l, line) in document.lines.enumerated() {
            for (w, word) in line.words.enumerated() { slots.append(Slot(line: l, word: w, key: key(word.text), length: max(1, word.text.count))) }
        }
        let keys = heard.map { key($0.text) }
        let n = slots.count, m = heard.count
        guard n > 0 else { throw LyricsError.empty }

        // Longest-path alignment: matching words score, skipped words on either side cost a little.
        // Existing line times keep a repeated chorus from matching the wrong repeat.
        func score(_ i: Int, _ j: Int) -> Double {
            let line = document.lines[slots[i].line]
            if let start = line.start {
                // In LRC a line "ends" when the next one starts, which can be a whole solo later.
                let end = min(line.end ?? .infinity, start + max(4, Double(line.words.count) * 0.9))
                if heard[j].start < start - 1.5 || heard[j].start > end + 1.5 { return -2 }
            }
            let likeness = similarity(slots[i].key, keys[j])
            return likeness >= 0.6 ? 2 * likeness : -2
        }
        let skip = -0.3
        var best = [Double](repeating: 0, count: (n + 1) * (m + 1))
        var step = [UInt8](repeating: 0, count: (n + 1) * (m + 1))
        func at(_ i: Int, _ j: Int) -> Int { i * (m + 1) + j }
        for i in 0...n {
            for j in 0...m where i > 0 || j > 0 {
                var top = -Double.infinity, from: UInt8 = 0
                if i > 0 { top = best[at(i - 1, j)] + skip; from = 1 }
                if j > 0, best[at(i, j - 1)] + skip > top { top = best[at(i, j - 1)] + skip; from = 2 }
                if i > 0, j > 0 {
                    let value = best[at(i - 1, j - 1)] + score(i - 1, j - 1)
                    if value > top { top = value; from = 3 }
                }
                best[at(i, j)] = top; step[at(i, j)] = from
            }
        }
        var i = n, j = m, matched = 0
        while i > 0 || j > 0 {
            switch step[at(i, j)] {
            case 3:
                if score(i - 1, j - 1) > 0 { slots[i - 1].time = (heard[j - 1].start, heard[j - 1].end); matched += 1 }
                i -= 1; j -= 1
            case 1: i -= 1
            default: j -= 1
            }
        }
        guard Double(matched) >= 0.3 * Double(n) else { throw AIAlignmentError.wordsDoNotMatch }

        // Words the model missed are placed between their neighbours.
        var a = 0
        while a < n {
            guard slots[a].time == nil else { a += 1; continue }
            var b = a
            while b + 1 < n, slots[b + 1].time == nil, slots[b + 1].line == slots[a].line { b += 1 }
            let line = document.lines[slots[a].line]
            let previous = a > 0 ? slots[a - 1].time?.1 : nil
            let next = slots[(b + 1)...].first { $0.time != nil }?.time?.0
            let sameLineBefore = a > 0 && slots[a - 1].line == slots[a].line
            let sameLineAfter = b + 1 < n && slots[b + 1].line == slots[a].line
            let left = max(previous ?? 0, sameLineBefore ? 0 : line.start ?? 0)
            var right = next ?? line.end ?? left + 0.4 * Double(b - a + 1)
            if !sameLineAfter, let end = line.end { right = min(right, max(end, left)) }
            let wanted = 0.4 * Double(b - a + 1)
            let room = max(0.06 * Double(b - a + 1), min(right - left, wanted))
            var cursor = sameLineAfter && !sameLineBefore && line.start == nil ? max(left, right - room) : left
            let total = Double(slots[a...b].reduce(0) { $0 + $1.length })
            for k in a...b {
                let length = room * Double(slots[k].length) / total
                slots[k].time = (cursor, cursor + length); cursor += length
            }
            a = b + 1
        }

        var out = document
        for l in out.lines.indices { out.lines[l].background = []; out.lines[l].start = nil; out.lines[l].end = nil }
        var floor = 0.0
        for slot in slots {
            guard let time = slot.time else { continue }
            let start = max(floor, time.0), end = max(start + 0.05, time.1)
            floor = start
            out.lines[slot.line].words[slot.word] = timedWord(document.lines[slot.line].words[slot.word].text, start, end)
            out.lines[slot.line].start = out.lines[slot.line].start ?? start
            out.lines[slot.line].end = max(out.lines[slot.line].end ?? 0, end)
        }
        return out
    }

    // MARK: Pieces

    static func timedWord(_ text: String, _ start: Double, _ end: Double) -> Word {
        let parts = end - start >= 0.24 ? Syllabifier.split(text) : [text]
        let total = Double(max(1, parts.reduce(0) { $0 + $1.count }))
        var cursor = start
        return Word(parts.enumerated().map { i, part in
            let stop = i == parts.count - 1 ? end : cursor + (end - start) * Double(part.count) / total
            defer { cursor = stop }
            return Syllable(part, start: cursor, end: stop)
        })
    }

    static func key(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber })
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return a.isEmpty ? 0 : 1 }
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var corner = row[0]
            row[0] = i
            for j in 1...y.count {
                let old = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, corner + (x[i - 1] == y[j - 1] ? 0 : 1))
                corner = old
            }
        }
        return 1 - Double(row[y.count]) / Double(max(x.count, y.count))
    }
}

/// Splits a word where its vowels fall. A good guess for Latin-script languages, and exact for scripts
/// written one syllable per character. The parts always join back into the original word.
public enum Syllabifier {
    public static func split(_ word: String) -> [String] {
        let letters = Array(word)
        if letters.contains(where: isSyllabic) { return blocks(letters) }
        let vowels = Set("aeiouy")
        let plain = letters.map { Character(String($0).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).first.map(String.init) ?? "-") }
        func isVowel(_ i: Int) -> Bool { vowels.contains(plain[i]) && !(i == 0 && plain[i] == "y") }

        var groups: [ClosedRange<Int>] = []
        var i = 0
        while i < plain.count {
            guard isVowel(i) else { i += 1; continue }
            var end = i
            while end + 1 < plain.count, isVowel(end + 1) { end += 1 }
            groups.append(i...end); i = end + 1
        }
        // A closing "e" is silent unless it follows a consonant + l ("ta-ble").
        if groups.count > 1, let last = groups.last, last.count == 1, plain[last.lowerBound] == "e", letters[last.lowerBound] != "é" {
            let after = plain[(last.lowerBound + 1)...].filter(\.isLetter)
            let i = last.lowerBound
            let consonantL = i >= 2 && plain[i - 1] == "l" && !isVowel(i - 2)
            if (after.isEmpty && !consonantL) || (after == ["d"] && !"td".contains(plain[i - 1])) || (after == ["s"] && !"sxzcgh".contains(plain[i - 1]) && !consonantL) {
                groups.removeLast()
            }
        }
        guard groups.count > 1 else { return [word] }

        let pairs: Set<String> = ["bl", "br", "ch", "cl", "cr", "dr", "fl", "fr", "gl", "gr", "ph", "pl", "pr", "sh", "th", "tr", "wh", "qu"]
        var cuts: [Int] = []
        for (a, b) in zip(groups, groups.dropFirst()) {
            let first = a.upperBound + 1, count = b.lowerBound - first
            if count <= 1 { cuts.append(first) }
            else {
                let lastTwo = String(plain[(b.lowerBound - 2)..<b.lowerBound])
                cuts.append(pairs.contains(lastTwo) ? b.lowerBound - 2 : b.lowerBound - 1)
            }
        }
        var parts: [String] = [], start = 0
        for cut in cuts + [letters.count] { parts.append(String(letters[start..<cut])); start = cut }
        return parts
    }

    private static func isSyllabic(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0xAC00...0xD7A3).contains(v)
    }
    private static func blocks(_ letters: [Character]) -> [String] {
        let attached = Set("ゃゅょャュョぁぃぅぇぉァィゥェォっッーんン")
        var out: [String] = []
        for c in letters {
            if isSyllabic(c) && !attached.contains(c) || out.isEmpty { out.append(String(c)) } else { out[out.count - 1].append(c) }
        }
        return out
    }
}
