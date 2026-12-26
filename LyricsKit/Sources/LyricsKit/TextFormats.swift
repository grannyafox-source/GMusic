import Foundation

/// Opens any supported lyric file by looking at its contents, not its name.
public enum LyricsImporter {
    public static func parse(_ text: String) throws -> LyricsDocument {
        let body = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        guard !body.isEmpty else { throw LyricsError.empty }
        if body.hasPrefix("<") { return try TTMLParser.parse(body) }
        if body.contains("-->") { return try SubtitleParser.parse(body) }
        if let lrc = try? LRC.parse(body) { return lrc }
        let lines = body.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return LyricsDocument(lines: lines.enumerated().map { LyricLine(id: $0.offset, words: plainWords($0.element)) })
    }
}

func plainWords(_ text: String) -> [Word] {
    text.split(whereSeparator: \.isWhitespace).map { Word([Syllable(String($0))]) }
}

/// LRC and enhanced LRC (`<mm:ss.xx>` before each word).
public enum LRC {
    public static func parse(_ text: String) throws -> LyricsDocument {
        let stamp = try NSRegularExpression(pattern: #"^\s*\[(\d+:\d+(?:[.:]\d+)?)\]"#)
        let inline = try NSRegularExpression(pattern: #"<(\d+:\d+(?:\.\d+)?)>"#)
        var offset = 0.0
        var lines: [LyricLine] = []

        for raw in text.components(separatedBy: .newlines) {
            if raw.lowercased().hasPrefix("[offset:"), let close = raw.firstIndex(of: "]") {
                offset = (Double(raw[raw.index(raw.startIndex, offsetBy: 8)..<close].trimmingCharacters(in: .whitespaces)) ?? 0) / 1000
                continue
            }
            var rest = raw
            var starts: [Double] = []
            while let match = stamp.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
                  let whole = Range(match.range, in: rest), let group = Range(match.range(at: 1), in: rest) {
                if let time = lrcSeconds(String(rest[group])) { starts.append(max(0, time - offset)) }
                rest = String(rest[whole.upperBound...])
            }
            for start in starts {
                lines.append(LyricLine(id: 0, start: start, words: words(in: rest, inline, offset)))
            }
        }
        lines.sort { ($0.start ?? 0) < ($1.start ?? 0) }
        for i in lines.indices {
            // An empty timed line marks where the previous one stops.
            let end = i + 1 < lines.count ? lines[i + 1].start : lines[i].start.map { $0 + 5 }
            lines[i].end = end
            if let w = lines[i].words.indices.last, let s = lines[i].words[w].syllables.indices.last,
               lines[i].words[w].syllables[s].start != nil, lines[i].words[w].syllables[s].end == nil {
                lines[i].words[w].syllables[s].end = end
            }
        }
        lines.removeAll { $0.words.isEmpty }
        guard !lines.isEmpty else { throw LyricsError.noTimedLines }
        for i in lines.indices { lines[i].id = i }
        return LyricsDocument(lines: lines)
    }

    /// `[01:02:50]` uses a colon for hundredths in some files.
    private static func lrcSeconds(_ text: String) -> Double? {
        let parts = text.split(separator: ":")
        return Clock.seconds(parts.count == 3 ? "\(parts[0]):\(parts[1]).\(parts[2])" : text)
    }

    private static func words(in text: String, _ inline: NSRegularExpression, _ offset: Double) -> [Word] {
        let matches = inline.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return plainWords(text) }
        var out: [Word] = []
        var gap = true
        for (i, match) in matches.enumerated() {
            guard let tag = Range(match.range, in: text), let time = Range(match.range(at: 1), in: text) else { continue }
            let next = i + 1 < matches.count ? matches[i + 1] : nil
            let stop = next.flatMap { Range($0.range, in: text)?.lowerBound } ?? text.endIndex
            let nextTime = next.flatMap { Range($0.range(at: 1), in: text) }.flatMap { Clock.seconds(String(text[$0])) }
            let piece = String(text[tag.upperBound..<stop])
            let trimmed = piece.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { gap = true; continue }
            let syllable = Syllable(trimmed, start: Clock.seconds(String(text[time])).map { max(0, $0 - offset) },
                                    end: nextTime.map { max(0, $0 - offset) })
            if gap || piece.first?.isWhitespace == true || out.isEmpty { out.append(Word([syllable])) }
            else { out[out.count - 1].syllables.append(syllable) }
            gap = piece.last?.isWhitespace == true
        }
        return out
    }

    /// Writes enhanced LRC when words are timed, ordinary LRC otherwise.
    public static func write(_ document: LyricsDocument) -> String {
        document.lines.compactMap { line -> String? in
            guard let start = line.start else { return nil }
            let words = line.words.map { word in
                word.syllables.map { s in (s.start.map { "<\(Clock.string($0, digits: 2))>" } ?? "") + s.text }.joined()
            }.joined(separator: " ")
            let tail = line.words.last?.syllables.last?.end.map { " <\(Clock.string($0, digits: 2))>" } ?? ""
            return "[\(Clock.string(start, digits: 2))]\(words)\(tail)"
        }.joined(separator: "\n") + "\n"
    }
}

/// SRT and WebVTT.
public enum SubtitleParser {
    public static func parse(_ text: String) throws -> LyricsDocument {
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        var lines: [LyricLine] = []
        for block in blocks {
            let rows = block.components(separatedBy: "\n")
            guard let index = rows.firstIndex(where: { $0.contains("-->") }) else { continue }
            let sides = rows[index].components(separatedBy: "-->")
            let end = sides[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init)
            let body = rows[(index + 1)...].joined(separator: " ").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let words = plainWords(body)
            guard let start = Clock.seconds(sides[0]), !words.isEmpty else { continue }
            lines.append(LyricLine(id: lines.count, start: start, end: Clock.seconds(end), words: words))
        }
        guard !lines.isEmpty else { throw LyricsError.noTimedLines }
        return LyricsDocument(lines: lines)
    }
}
