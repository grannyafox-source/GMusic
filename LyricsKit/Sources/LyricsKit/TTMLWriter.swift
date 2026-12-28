import Foundation

public enum TTMLWriter {
    public static func write(_ document: LyricsDocument) -> String {
        let agents = Set(document.lines.map { $0.isSecondVoice ? "v2" : "v1" }).sorted()
        let timing = document.level >= .word ? "Word" : document.level == .line ? "Line" : "None"
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="\(timing)" xml:lang="\(escape(document.language ?? "en"))">
        <head><metadata>
        """
        if let title = document.title { out += "<ttm:title>\(escape(title))</ttm:title>" }
        // v1 is always declared first so that a reader can tell the second voice apart.
        for agent in agents.contains("v2") ? ["v1", "v2"] : agents { out += "<ttm:agent type=\"person\" xml:id=\"\(agent)\"/>" }
        if let writers = document.songwriters { out += "<songwriters>" + writers.map { "<songwriter>\(escape($0))</songwriter>" }.joined() + "</songwriters>" }
        if let maker = document.maker { out += "<meta key=\"ttmlAuthor\" value=\"\(escape(maker))\"/>" }
        out += "</metadata></head>\n<body><div>\n"
        for line in document.lines {
            out += "<p\(times(line.start, line.end)) ttm:agent=\"\(line.isSecondVoice ? "v2" : "v1")\" itunes:key=\"L\(line.id + 1)\">"
            out += spans(line.words)
            if !line.background.isEmpty { out += "<span ttm:role=\"x-bg\">\(spans(line.background))</span>" }
            if let text = line.translation { out += "<span ttm:role=\"x-translation\">\(escape(text))</span>" }
            if let text = line.romanization { out += "<span ttm:role=\"x-roman\">\(escape(text))</span>" }
            out += "</p>\n"
        }
        return out + "</div></body></tt>\n"
    }

    private static func spans(_ words: [Word]) -> String {
        words.map { word in
            word.syllables.map { syllable in
                syllable.start == nil ? escape(syllable.text) : "<span\(times(syllable.start, syllable.end))>\(escape(syllable.text))</span>"
            }.joined()
        }.joined(separator: " ")
    }
    private static func times(_ start: Double?, _ end: Double?) -> String {
        var out = ""
        if let start { out += " begin=\"\(Clock.string(start))\"" }
        if let end { out += " end=\"\(Clock.string(end))\"" }
        return out
    }
    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Problems an editor should show before a file is exported or submitted.
public struct LyricsIssue: Hashable, Sendable {
    public var line: Int
    public var message: String
}

public enum LyricsValidator {
    public static func check(_ document: LyricsDocument, duration: Double? = nil) -> [LyricsIssue] {
        var issues: [LyricsIssue] = []
        for line in document.lines {
            let syllables = line.words.flatMap(\.syllables)
            if let start = line.start, let end = line.end, end <= start {
                issues.append(.init(line: line.id, message: "The line ends before it starts."))
            }
            if syllables.contains(where: { $0.start != nil }), syllables.contains(where: { $0.start == nil }) {
                issues.append(.init(line: line.id, message: "Some words have no timing."))
            }
            for (a, b) in zip(syllables, syllables.dropFirst()) {
                if let first = a.start, let second = b.start, second < first {
                    issues.append(.init(line: line.id, message: "\"\(b.text)\" starts before \"\(a.text)\"."))
                }
            }
            if let duration, let end = line.end, end > duration + 0.5 {
                issues.append(.init(line: line.id, message: "The line runs past the end of the song."))
            }
        }
        return issues
    }
}
