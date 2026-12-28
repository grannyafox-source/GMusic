import SwiftUI
import LyricsKit

/// How the lyrics look. Saved in settings and shared by every lyrics screen.
struct LyricStyle: Equatable {
    enum Look: String, CaseIterable, Identifiable { case solid = "Solid", glass = "Liquid Glass letters", panel = "Liquid Glass panel"; var id: Self { self } }
    enum Thickness: String, CaseIterable, Identifiable {
        case normal = "Normal", bold = "Bold", heavy = "Extra bold"
        var id: Self { self }
        var weight: Font.Weight { self == .normal ? .medium : self == .bold ? .bold : .heavy }
    }
    var look = Look.solid
    var thickness = Thickness.bold
    /// 0 turns the effect off, 1 is the designed amount.
    var wave = 1.0, glow = 1.0, lift = 1.0
}

/// Marks a piece of text with the time it is sung.
struct SungText: TextAttribute {
    var id: Int
    var start: Double
    var end: Double
}

/// Draws a line letter by letter: a soft sweep, a small rise, a wave through long words, and a glow that grows with the length of the note.
struct LyricRenderer: TextRenderer {
    var time: Double?
    var base: Double
    var size: CGFloat
    var style: LyricStyle

    var displayPadding: EdgeInsets { EdgeInsets(top: size * 0.4, leading: size * 0.5, bottom: size * 0.4, trailing: size * 0.5) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if let time, let sung = run[SungText.self] { draw(run, sung, time, context) }
                else {
                    var plain = context
                    plain.opacity = base
                    if style.look == .glass { edge(&plain) }
                    plain.draw(run)
                }
            }
        }
    }

    /// Bright upper rim and soft lower shade, the way light catches the edge of glass.
    private func edge(_ context: inout GraphicsContext) {
        context.addFilter(.shadow(color: .white.opacity(0.75), radius: 0.4, x: -0.5, y: -0.8))
        context.addFilter(.shadow(color: .black.opacity(0.28), radius: 1.6, x: 0.4, y: 1.4))
    }

    private func draw(_ run: Text.Layout.Run, _ sung: SungText, _ time: Double, _ context: GraphicsContext) {
        let box = run.typographicBounds.rect
        let length = max(0.05, sung.end - sung.start), since = time - sung.start
        let progress = min(1, max(0, since / length))
        let soft = size * 0.55
        let front = box.minX + progress * (box.width + soft)
        // Nothing below a third of a second, full strength at two seconds.
        let long = min(1, max(0, (length - 0.3) / 1.7))
        let swell = progress > 0 && since < length + 0.4 ? min(1, since / 0.25) * min(1, max(0, (length + 0.4 - since) / 0.4)) : 0

        for letter in run {
            let area = letter.typographicBounds.rect
            let place = box.width > 0 ? (area.midX - box.minX) / box.width : 0
            // Seconds since the sweep reached this letter.
            let local = since - Double(place) * length
            let rise = smooth(local / 0.35)
            let crest = local > -0.12 && local < 0.6 ? pow(sin((local + 0.12) / 0.72 * .pi), 2) : 0
            let dy = -size * CGFloat(0.018 * rise * style.lift + (0.02 + 0.05 * long) * crest * style.wave)
            let scale = 1 + CGFloat(0.05 * long * crest * style.wave)

            var place2 = context
            place2.translateBy(x: area.midX, y: area.midY + dy)
            place2.scaleBy(x: scale, y: scale)
            place2.translateBy(x: -area.midX, y: -area.midY)

            if front < area.maxX + soft {
                var dim = place2
                dim.opacity = base
                if style.look == .glass { edge(&dim) }
                dim.draw(letter)
            }
            guard progress > 0, front > area.minX else { continue }
            var bright = place2
            let shine = (0.10 + 0.75 * long) * swell * style.glow
            if shine > 0.02 { bright.addFilter(.shadow(color: .white.opacity(min(0.9, shine)), radius: size * CGFloat(0.1 + 0.22 * long))) }
            if front - soft < area.maxX {
                bright.clipToLayer { layer in
                    layer.fill(Path(area.insetBy(dx: -size, dy: -size)), with: .linearGradient(Gradient(colors: [.white, .clear]),
                                                                                              startPoint: CGPoint(x: front - soft, y: area.midY), endPoint: CGPoint(x: front, y: area.midY)))
                }
            }
            bright.draw(letter)
        }
    }
    private func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
}

/// One line of lyrics as a single piece of text, so that words wrap and kern the same whether or not they are being sung.
struct LyricText: View {
    let words: [Word]
    let time: Double?
    let base: Double
    let size: CGFloat
    let style: LyricStyle
    let trailing: Bool

    private var text: Text {
        var out = Text(verbatim: ""), id = 0
        for (w, word) in words.enumerated() {
            for syllable in word.syllables {
                let piece = Text(verbatim: syllable.text)
                out = out + (syllable.start.map { piece.customAttribute(SungText(id: id, start: $0, end: syllable.end ?? $0 + 0.3)) } ?? piece)
                id += 1
            }
            if w < words.count - 1 { out = out + Text(verbatim: " ") }
        }
        return out
    }
    var body: some View {
        let styled = text.font(.system(size: size, weight: style.thickness.weight)).tracking(-size * 0.012)
            .multilineTextAlignment(trailing ? .trailing : .leading).foregroundStyle(.white)
        styled
            .textRenderer(LyricRenderer(time: time, base: base, size: size, style: style))
            .background {
                // The material shows a blurred, brightened view of what is behind it, cut to the shape of the letters.
                if style.look == .glass { Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .light).opacity(0.55).mask { styled } }
            }
            .fixedSize(horizontal: false, vertical: true)
    }
}
