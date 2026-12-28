import SwiftUI
import LyricsKit

/// One row of the credits under the last line.
struct CreditRow: Hashable {
    var label: String
    var text: String
    var url: URL?
}

/// The scrolling lyrics: active line near the top, later lines blurred by distance, each line
/// following on its own slightly delayed spring.
struct LyricsView: View {
    let document: LyricsDocument
    var credits: [CreditRow] = []
    let offset: Double
    var fontSize: CGFloat = 34
    var anchor: CGFloat = 0.17
    /// Lines that have a meaning attached.
    var noted: Set<Int> = []
    let time: () -> Double
    let isPlaying: Bool
    var hold: ((LyricLine) -> Void)?
    let seek: (Double) -> Void

    @AppStorage("lyrics.blur") private var blurs = true
    @AppStorage("lyrics.translation") private var showsTranslation = false
    @AppStorage("lyrics.look") private var look = LyricStyle.Look.solid
    @AppStorage("lyrics.thickness") private var thickness = LyricStyle.Thickness.bold
    @AppStorage("lyrics.scale") private var scale = 1.0
    @AppStorage("lyrics.wave") private var wave = 1.0
    @AppStorage("lyrics.glowAmount") private var glow = 1.0
    @AppStorage("lyrics.lift") private var lift = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heights: [Int: CGFloat] = [:]
    @State private var active: Int?
    @State private var drag: CGFloat = 0
    @State private var dragStart: CGFloat = 0
    @State private var browsing = false
    @State private var resume: Task<Void, Never>?

    private var size: CGFloat { fontSize * scale }
    private var spacing: CGFloat { size * 0.8 }
    private var isSynced: Bool { document.level != .unsynced }
    private var free: Bool { browsing || !isSynced }
    private var style: LyricStyle { LyricStyle(look: look, thickness: thickness, wave: reduceMotion ? 0 : wave, glow: glow, lift: reduceMotion ? 0 : lift) }

    var body: some View {
        GeometryReader { box in
            let focus = active ?? 0
            let shift = box.size.height * anchor - top(of: focus) + drag
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(document.lines) { line in row(line, focus: focus, shift: shift) }
                creditList.offset(y: shift).animation(free ? .interactiveSpring() : .spring(response: 0.62, dampingFraction: 0.86), value: shift)
            }
            .padding(.horizontal, 24)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: box.size.width, height: box.size.height, alignment: .top)
        }
        .contentShape(.rect)
        .gesture(scroll)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.09),
                                   .init(color: .black, location: 0.78), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
        }
        .background { clock }
    }

    private var creditList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(credits, id: \.self) { credit in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if !credit.label.isEmpty { Text(credit.label).foregroundStyle(.white.opacity(0.6)) }
                    if let url = credit.url { Link(credit.text, destination: url).underline().foregroundStyle(.white.opacity(0.9)) } else { Text(credit.text).foregroundStyle(.white.opacity(0.8)) }
                }
            }
        }.font(.subheadline)
    }

    /// Checks the song position many times a second but only changes state when the line changes.
    private var clock: some View {
        TimelineView(.animation(minimumInterval: isPlaying ? 1.0 / 30.0 : 0.25)) { context in
            Color.clear.onChange(of: context.date, initial: true) {
                let now = document.activeLine(at: time() + offset)
                if now != active { active = now }
            }
        }
    }

    private func top(of index: Int) -> CGFloat { (0..<index).reduce(0) { $0 + (heights[$1] ?? size * 1.2) + spacing } }

    private func row(_ line: LyricLine, focus: Int, shift: CGFloat) -> some View {
        let distance = line.id - focus
        let isActive = line.id == active && isSynced
        let blur: CGFloat = free || !blurs || distance == 0 ? 0 : min(0.5 + CGFloat(abs(distance)) * 0.75, 4.5)
        let opacity: Double = free || isActive ? 1 : distance < 0 ? 0.55 : max(0.45, 1 - Double(distance) * 0.1)
        let lag = Double(min(max(distance, 0), 7)) * 0.045
        var spring: Animation? = Animation.spring(response: 0.62, dampingFraction: 0.86).delay(lag)
        if free { spring = Animation.interactiveSpring() } else if reduceMotion { spring = nil }
        let side: Alignment = line.isSecondVoice ? .trailing : .leading

        return LineView(line: line, isActive: isActive, plain: free, size: size, style: style, showsTranslation: showsTranslation,
                        isNoted: noted.contains(line.id), isPlaying: isPlaying) { time() + offset }
            .modifier(GlassPanel(isOn: style.look == .panel && isActive && !free))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[line.id] = $0 }
            .frame(maxWidth: .infinity, alignment: side)
            .scaleEffect(isActive || free ? 1 : 0.975, anchor: line.isSecondVoice ? .trailing : .leading)
            .blur(radius: blur)
            .opacity(opacity)
            .offset(y: shift)
            .animation(spring, value: shift)
            .animation(.easeOut(duration: 0.4), value: free)
            .contentShape(.rect)
            .onTapGesture { if let start = line.start { drag = 0; browsing = false; seek(start - offset + 0.01) } }
            .onLongPressGesture { hold?(line) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(line))
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(named: "Meaning and loop") { hold?(line) }
    }

    private func spoken(_ line: LyricLine) -> String {
        var parts = [line.text]
        if !line.background.isEmpty { parts.append(line.background.map(\.text).joined(separator: " ")) }
        if showsTranslation, let translation = line.translation { parts.append(translation) }
        return parts.joined(separator: ", ")
    }

    private var scroll: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                if !browsing { browsing = true }
                resume?.cancel()
                drag = dragStart + value.translation.height
            }
            .onEnded { value in
                drag = dragStart + value.predictedEndTranslation.height
                dragStart = drag
                guard isSynced else { return }
                resume = Task {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    browsing = false; drag = 0; dragStart = 0
                }
            }
    }
}

private struct GlassPanel: ViewModifier {
    let isOn: Bool
    func body(content: Content) -> some View {
        content.background {
            if isOn { Color.clear.glass(in: .rect(cornerRadius: 22)).padding(.horizontal, -14).padding(.vertical, -9).transition(.opacity) }
        }.animation(.easeOut(duration: 0.3), value: isOn)
    }
}

private struct LineView: View {
    let line: LyricLine
    let isActive: Bool
    let plain: Bool
    let size: CGFloat
    let style: LyricStyle
    let showsTranslation: Bool
    let isNoted: Bool
    let isPlaying: Bool
    let time: () -> Double

    private var isTimedByWord: Bool { line.words.first?.syllables.first?.start != nil }

    var body: some View {
        // Only the line being sung redraws every frame.
        if isActive && isTimedByWord {
            TimelineView(.animation(minimumInterval: isPlaying ? 1.0 / 60.0 : 0.25)) { _ in content(at: time()) }
        } else {
            content(at: nil)
        }
    }

    private func content(at now: Double?) -> some View {
        let base = plain || (isActive && !isTimedByWord) ? 1 : 0.42
        return VStack(alignment: line.isSecondVoice ? .trailing : .leading, spacing: 6) {
            LyricText(words: line.words, time: now, base: base, size: size, style: style, trailing: line.isSecondVoice)
            if !line.background.isEmpty { LyricText(words: line.background, time: now, base: base, size: size * 0.58, style: style, trailing: line.isSecondVoice) }
            if showsTranslation, let text = line.translation {
                Text(text).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(line.isSecondVoice ? .trailing : .leading)
            }
            if isNoted && (isActive || plain) { Label("Hold for meaning", systemImage: "text.bubble").font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.6)) }
        }
    }
}
