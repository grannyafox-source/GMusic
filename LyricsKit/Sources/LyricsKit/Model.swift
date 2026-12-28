import Foundation

public enum SyncLevel: Int, Codable, Comparable, Sendable {
    case unsynced, line, word, syllable
    public static func < (a: SyncLevel, b: SyncLevel) -> Bool { a.rawValue < b.rawValue }
    public var label: String {
        switch self {
        case .unsynced: return "Not synced"
        case .line: return "Line synced"
        case .word: return "Word synced"
        case .syllable: return "Syllable synced"
        }
    }
}

/// The smallest timed unit. `start` and `end` are nil when only the line is timed.
public struct Syllable: Codable, Hashable, Sendable {
    public var text: String
    public var start: Double?
    public var end: Double?
    public init(_ text: String, start: Double? = nil, end: Double? = nil) {
        self.text = text; self.start = start; self.end = end
    }
    /// 0 before the syllable starts, 1 once it has been sung.
    public func progress(at time: Double) -> Double {
        guard let start else { return 1 }
        let length = max(0.05, (end ?? start) - start)
        return min(1, max(0, (time - start) / length))
    }
    public var length: Double { max(0, (end ?? 0) - (start ?? 0)) }
}

public struct Word: Codable, Hashable, Sendable {
    public var syllables: [Syllable]
    public init(_ syllables: [Syllable]) { self.syllables = syllables }
    public var text: String { syllables.map(\.text).joined() }
}

public struct LyricLine: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var start: Double?
    public var end: Double?
    public var words: [Word]
    public var background: [Word]
    public var agent: String?
    public var isSecondVoice: Bool
    public var translation: String?
    public var romanization: String?

    public init(id: Int, start: Double? = nil, end: Double? = nil, words: [Word], background: [Word] = [],
                agent: String? = nil, isSecondVoice: Bool = false, translation: String? = nil, romanization: String? = nil) {
        self.id = id; self.start = start; self.end = end; self.words = words; self.background = background
        self.agent = agent; self.isSecondVoice = isSecondVoice
        self.translation = translation; self.romanization = romanization
    }
    public var text: String { words.map(\.text).joined(separator: " ") }
}

public struct LyricsDocument: Codable, Hashable, Sendable {
    public var lines: [LyricLine]
    public var language: String?
    public var title: String?
    public var songwriters: [String]?
    /// Who made this file, when the file says so.
    public var maker: String?
    public init(lines: [LyricLine], language: String? = nil, title: String? = nil, songwriters: [String]? = nil, maker: String? = nil) {
        self.lines = lines; self.language = language; self.title = title; self.songwriters = songwriters; self.maker = maker
    }

    public var level: SyncLevel {
        let words = lines.flatMap(\.words)
        if words.contains(where: { $0.syllables.count > 1 && $0.syllables[0].start != nil }) { return .syllable }
        if words.contains(where: { $0.syllables.first?.start != nil }) { return .word }
        return lines.contains(where: { $0.start != nil }) ? .line : .unsynced
    }

    /// Index of the last line that has started, or nil before the first one.
    public func activeLine(at time: Double, lead: Double = 0.12) -> Int? {
        lines.lastIndex { ($0.start ?? .infinity) - lead <= time }
    }

    public func shifted(by seconds: Double) -> LyricsDocument {
        func move(_ value: Double?) -> Double? { value.map { max(0, $0 + seconds) } }
        func move(_ words: [Word]) -> [Word] {
            words.map { Word($0.syllables.map { Syllable($0.text, start: move($0.start), end: move($0.end)) }) }
        }
        var copy = self
        for i in copy.lines.indices {
            copy.lines[i].start = move(copy.lines[i].start)
            copy.lines[i].end = move(copy.lines[i].end)
            copy.lines[i].words = move(copy.lines[i].words)
            copy.lines[i].background = move(copy.lines[i].background)
        }
        return copy
    }
}

public enum LyricsError: LocalizedError, Equatable {
    case invalidTTML(String), noTimedLines, empty
    public var errorDescription: String? {
        switch self {
        case .invalidTTML(let why): return "This file is not valid TTML. \(why)"
        case .noTimedLines: return "No timed lines were found in this file."
        case .empty: return "This file has no lyrics in it."
        }
    }
}

enum Clock {
    /// Reads "1:02.500", "00:01:02.500", "62.5", "62.5s" and "900ms".
    static func seconds(_ raw: String?) -> Double? {
        guard let text = raw?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        for (unit, scale) in [("ms", 0.001), ("s", 1.0), ("m", 60.0), ("h", 3600.0)] where text.hasSuffix(unit) {
            return Double(text.dropLast(unit.count)).map { $0 * scale }
        }
        let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 3 else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return total
    }

    static func string(_ seconds: Double, digits: Int = 3) -> String {
        let unit = digits == 2 ? 100 : 1000
        let ticks = Int((max(0, seconds) * Double(unit)).rounded())
        let minutes = ticks / (60 * unit)
        let rest = ticks % (60 * unit)
        return String(format: digits == 2 ? "%02d:%02d.%02d" : "%d:%02d.%03d", minutes, rest / unit, rest % unit)
    }
}
