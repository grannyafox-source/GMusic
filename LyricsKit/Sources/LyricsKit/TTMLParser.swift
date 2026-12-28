import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Reads Apple-style lyric TTML: word and syllable spans, singers, backing vocals and translations.
/// Neighbouring spans with no space between them are syllables of one word.
public enum TTMLParser {
    public static func parse(_ text: String) throws -> LyricsDocument {
        let clean = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let builder = TreeBuilder()
        let parser = XMLParser(data: Data(clean.utf8))
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else {
            throw LyricsError.invalidTTML("Line \(parser.lineNumber): \(parser.parserError?.localizedDescription ?? "unreadable XML").")
        }
        guard root.name == "tt" else { throw LyricsError.invalidTTML("The root element is <\(root.name)>, not <tt>.") }

        let people = root.all("agent").filter { ($0["type"] ?? "person") == "person" }.compactMap { $0["id"] }
        var translations: [String: String] = [:]
        for block in root.all("translation") {
            for entry in block.all("text") { if let key = entry["for"] { translations[key] = entry.trimmedText } }
        }

        var lines: [LyricLine] = []
        for paragraph in root.all("p") {
            var reader = LineReader()
            reader.walk(paragraph, background: false)
            if reader.words.isEmpty {
                reader.words = reader.plain.joined(separator: " ").split(whereSeparator: \.isWhitespace).map { Word([Syllable(String($0))]) }
            }
            guard !(reader.words.isEmpty && reader.background.isEmpty) else { continue }
            let timed = (reader.words + reader.background).flatMap(\.syllables)
            let agent = paragraph["agent"]
            lines.append(LyricLine(
                id: lines.count,
                start: Clock.seconds(paragraph["begin"]) ?? timed.compactMap(\.start).min(),
                end: Clock.seconds(paragraph["end"]) ?? timed.compactMap(\.end).max(),
                words: reader.words, background: reader.background, agent: agent,
                isSecondVoice: agent.flatMap { people.firstIndex(of: $0) }.map { $0 > 0 } ?? false,
                translation: reader.translation ?? paragraph["key"].flatMap { translations[$0] },
                romanization: reader.romanization))
        }
        guard !lines.isEmpty else { throw LyricsError.empty }
        if lines.contains(where: { $0.start != nil }) {
            lines = lines.filter { $0.start != nil }.sorted { $0.start! < $1.start! }
        }
        for i in lines.indices { lines[i].id = i }
        let writers = root.all("songwriter").map(\.trimmedText).filter { !$0.isEmpty }
        // Community editors keep the author in a meta element or in the TTML description.
        let maker = root.all("meta").first { ["ttmlauthorgithublogin", "ttmlauthor", "maker", "author"].contains(($0["key"] ?? "").lowercased()) }?["value"]
        return LyricsDocument(lines: lines, language: root["lang"], title: root.all("title").first?.trimmedText,
                              songwriters: writers.isEmpty ? nil : writers, maker: maker)
    }
}

private struct LineReader {
    var words: [Word] = []
    var background: [Word] = []
    var plain: [String] = []
    var translation: String?
    var romanization: String?
    private var atWordStart = true

    mutating func walk(_ node: XMLNodeLite, background isBackground: Bool) {
        for child in node.children {
            switch child {
            case .text(let text):
                if text.contains(where: { !$0.isWhitespace }) { plain.append(text) }
                if text.last?.isWhitespace == true { atWordStart = true }
            case .element(let element):
                switch element["role"] {
                case "x-translation"?: translation = element.trimmedText
                case "x-roman"?: romanization = element.trimmedText
                case "x-bg"?:
                    atWordStart = true
                    walk(element, background: true)
                    atWordStart = true
                default:
                    if element.name == "br" { atWordStart = true; continue }
                    if let start = Clock.seconds(element["begin"]), let end = Clock.seconds(element["end"]), element.all("span").isEmpty {
                        add(element.rawText, start, end, isBackground)
                    } else {
                        walk(element, background: isBackground)
                    }
                }
            }
        }
    }

    private mutating func add(_ raw: String, _ start: Double, _ end: Double, _ isBackground: Bool) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { atWordStart = true; return }
        var list = isBackground ? background : words
        let syllable = Syllable(text, start: start, end: end)
        if atWordStart || raw.first?.isWhitespace == true || list.isEmpty {
            list.append(Word([syllable]))
        } else {
            list[list.count - 1].syllables.append(syllable)
        }
        atWordStart = raw.last?.isWhitespace == true
        if isBackground { background = list } else { words = list }
    }
}

private enum XMLChild { case text(String), element(XMLNodeLite) }

private final class XMLNodeLite {
    let name: String
    private let attributes: [String: String]
    var children: [XMLChild] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        var local: [String: String] = [:]
        for (key, value) in attributes { local[key.split(separator: ":").last.map(String.init) ?? key] = value }
        self.attributes = local
    }
    /// Looks an attribute up by its local name, so `ttm:agent` and `agent` are the same.
    subscript(_ key: String) -> String? { attributes[key] }

    func all(_ wanted: String) -> [XMLNodeLite] {
        children.flatMap { child -> [XMLNodeLite] in
            guard case .element(let node) = child else { return [] }
            return (node.name == wanted ? [node] : []) + node.all(wanted)
        }
    }
    var rawText: String {
        children.map { child -> String in
            switch child {
            case .text(let text): return text
            case .element(let node): return node.rawText
            }
        }.joined()
    }
    var trimmedText: String { rawText.trimmingCharacters(in: .whitespacesAndNewlines) }
}

private final class TreeBuilder: NSObject, XMLParserDelegate {
    var root: XMLNodeLite?
    private var stack: [XMLNodeLite] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let node = XMLNodeLite(name: elementName, attributes: attributeDict)
        if let parent = stack.last { parent.children.append(.element(node)) } else { root = node }
        stack.append(node)
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        stack.removeLast()
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let node = stack.last else { return }
        // XMLParser can split one run of text into several calls, so join them back together.
        if case .text(let previous)? = node.children.last {
            node.children[node.children.count - 1] = .text(previous + string)
        } else {
            node.children.append(.text(string))
        }
    }
}
