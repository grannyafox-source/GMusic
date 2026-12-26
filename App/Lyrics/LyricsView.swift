import SwiftUI
import LyricsKit

/// The scrolling lyrics: active line near the top, later lines blurred by distance, each line
/// following on its own slightly delayed spring.
struct LyricsView: View {
    let document: LyricsDocument
    let footer: String
    let offset: Double
    var fontSize: CGFloat = 34
    var anchor: CGFloat = 0.17
    let time: () -> Double
    let isPlaying: Bool
    let seek: (Double) -> Void

    @AppStorage("lyrics.blur") private var blurs = true
    @AppStorage("lyrics.translation") private var showsTranslation = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var heights: [Int: CGFloat] = [:]
    @State private var active: Int?
    @State private var drag: CGFloat = 0
    @State private var dragStart: CGFloat = 0
    @State private var browsing = false
    @State private var resume: Task<Void, Never>?

    private let spacing: CGFloat = 28
    private var isSynced: Bool { document.level != .unsynced }
    private var free: Bool { browsing || !isSynced }

    var body: some View {
        GeometryReader { box in
            let focus = active ?? 0
            let shift = box.size.height * anchor - top(of: focus) + drag
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(document.lines) { line in row(line, focus: focus, shift: shift) }
                Text(footer).font(.footnote).foregroundStyle(.white.opacity(0.7)).offset(y: shift)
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

    /// Checks the song position many times a second but only changes state when the line changes.
    private var clock: some View {
        TimelineView(.animation(minimumInterval: isPlaying ? 1.0 / 30.0 : 0.25)) { context in
            Color.clear.onChange(of: context.date, initial: true) {
                let now = document.activeLine(at: time() + offset)
                if now != active { active = now }
            }
        }
    }

    private func top(of index: Int) -> CGFloat { (0..<index).reduce(0) { $0 + (heights[$1] ?? fontSize * 1.2) + spacing } }

    private func row(_ line: LyricLine, focus: Int, shift: CGFloat) -> some View {
        let distance = line.id - focus
        let isActive = line.id == active && isSynced
        let blur: CGFloat = free || !blurs || distance == 0 ? 0 : min(0.5 + CGFloat(abs(distance)) * 0.75, 4.5)
        let opacity: Double = free || isActive ? 1 : distance < 0 ? 0.5 : max(0.42, 1 - Double(distance) * 0.1)
        let lag = Double(min(max(distance, 0), 7)) * 0.045
        var spring: Animation? = Animation.spring(response: 0.62, dampingFraction: 0.86).delay(lag)
        if free { spring = Animation.interactiveSpring() } else if reduceMotion { spring = nil }

        return LineView(line: line, isActive: isActive, plain: free, fontSize: fontSize, showsTranslation: showsTranslation,
                        isPlaying: isPlaying, reduceMotion: reduceMotion) { time() + offset }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[line.id] = $0 }
            .frame(maxWidth: .infinity, alignment: line.isSecondVoice ? .trailing : .leading)
            .scaleEffect(isActive || free ? 1 : 0.975, anchor: line.isSecondVoice ? .trailing : .leading)
            .blur(radius: blur)
            .opacity(opacity)
            .offset(y: shift)
            .animation(spring, value: shift)
            .animation(.easeOut(duration: 0.4), value: free)
            .contentShape(.rect)
            .onTapGesture { if let start = line.start { drag = 0; browsing = false; seek(start - offset + 0.01) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(line))
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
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

private struct LineView: View {
    let line: LyricLine
    let isActive: Bool
    let plain: Bool
    let fontSize: CGFloat
    let showsTranslation: Bool
    let isPlaying: Bool
    let reduceMotion: Bool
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
        VStack(alignment: line.isSecondVoice ? .trailing : .leading, spacing: 6) {
            words(line.words, size: fontSize, now: now)
            if !line.background.isEmpty { words(line.background, size: fontSize * 0.58, now: now) }
            if showsTranslation, let text = line.translation {
                Text(text).font(.system(size: fontSize * 0.5, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(line.isSecondVoice ? .trailing : .leading)
            }
        }
    }

    private func words(_ words: [Word], size: CGFloat, now: Double?) -> some View {
        WordFlow(spacing: size * 0.25, trailing: line.isSecondVoice) {
            ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                HStack(spacing: 0) {
                    ForEach(Array(word.syllables.enumerated()), id: \.offset) { _, syllable in
                        SyllableView(syllable: syllable, size: size, now: now, bright: isActive && !isTimedByWord || plain, effects: !reduceMotion)
                    }
                }
            }
        }
    }
}

private struct SyllableView: View {
    let syllable: Syllable
    let size: CGFloat
    let now: Double?
    let bright: Bool
    let effects: Bool
    @AppStorage("lyrics.glow") private var glows = true

    var body: some View {
        let progress = now.map { syllable.progress(at: $0) } ?? 0
        let singing = progress > 0 && progress < 1
        let held = singing && syllable.isHeld && glows && effects
        text.foregroundStyle(.white.opacity(bright ? 1 : 0.46))
            .overlay {
                if now != nil {
                    // A soft-edged bright copy is uncovered from left to right.
                    let edge = progress * 1.3
                    let solid = max(0, min(1, edge - 0.3))
                    let faded = max(0.0001, min(1, edge))
                    text.foregroundStyle(.white).mask {
                        LinearGradient(stops: [.init(color: .black, location: solid),
                                               .init(color: .clear, location: faded)], startPoint: .leading, endPoint: .trailing)
                            .opacity(progress > 0 ? 1 : 0)
                            .padding(.vertical, -size * 0.2)
                    }
                }
            }
            .shadow(color: .white.opacity(held ? 0.7 : 0), radius: 10)
            .scaleEffect(held ? 1.035 : 1)
            .offset(y: progress > 0 && glows && effects ? -size * 0.045 : 0)
            .animation(.spring(response: 0.5, dampingFraction: 0.8), value: progress > 0)
            .animation(.easeInOut(duration: 0.35), value: held)
    }
    private var text: some View { Text(syllable.text).font(.system(size: size, weight: .bold)).tracking(-size * 0.015).fixedSize() }
}

/// Wraps words onto new lines, aligned left or right.
private struct WordFlow: Layout {
    var spacing: CGFloat
    var trailing: Bool

    private func rows(_ sizes: [CGSize], width: CGFloat) -> [(range: Range<Int>, width: CGFloat, height: CGFloat)] {
        var out: [(range: Range<Int>, width: CGFloat, height: CGFloat)] = []
        var start = 0, x: CGFloat = 0, height: CGFloat = 0
        for (i, size) in sizes.enumerated() {
            if i > start, x + spacing + size.width > width {
                out.append((start..<i, x, height)); start = i; x = 0; height = 0
            }
            x += (i > start ? spacing : 0) + size.width
            height = max(height, size.height)
        }
        if start < sizes.count { out.append((start..<sizes.count, x, height)) }
        return out
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let all = rows(subviews.map { $0.sizeThatFits(.unspecified) }, width: proposal.width ?? .infinity)
        return CGSize(width: all.map(\.width).max() ?? 0, height: all.map(\.height).reduce(0, +))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var y = bounds.minY
        // Half a point of slack stops rounding from wrapping a row that was measured to fit.
        for row in rows(sizes, width: bounds.width + 0.5) {
            var x = trailing ? bounds.maxX - row.width : bounds.minX
            for i in row.range {
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - sizes[i].height) / 2), proposal: .unspecified)
                x += sizes[i].width + spacing
            }
            y += row.height
        }
    }
}
