import SwiftUI

// See docs/notes/implementation-notes.md#the-working-pill
/// The line at the end of the thread while the agent works; it has no steps to open.
struct WorkingPill: View {
    let isWaiting: Bool
    let startedAt: Date?

    var body: some View {
        PillRow(isPill: true, startedAt: startedAt,
                spokenTime: { WorkSummaryView.workingLine(tool: nil, elapsedMs: $0, isWaiting: isWaiting) }) {
            PillLabel(tool: nil, isWaiting: isWaiting)
                .padding(PillLook.labelInsets)
                .frame(height: PillLook.height)
                .accessibilityHidden(startedAt != nil)
        }
    }
}

enum PillLook {
    static let height: CGFloat = 38
    static let labelInsets = EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 15)
    static let chevron: CGFloat = 10
    static let timeGap: CGFloat = 12
    /// Kept free beside the pill, so the time never leaves the column.
    static let timeRoom: CGFloat = 72
}

/// Draws a pill around its content, with the time beside it; without `isPill`, the content alone.
struct PillRow<Content: View>: View {
    let isPill: Bool
    let startedAt: Date?
    let spokenTime: (Int) -> String
    /// nil when there is nothing to open.
    var isExpanded: Bool?
    @ViewBuilder let content: Content

    /// Follows the content's width with the animation; what is laid out is there at once.
    @State private var width: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        content
            .background { if isPill { shape } }
            .overlay(alignment: .topLeading) { if isPill, let width { edge(at: width) } }
            .padding(.trailing, isPill && startedAt != nil ? PillLook.timeRoom : 0)
    }

    private var shape: some View {
        PillShape(width: width)
            .fill(ActivityPalette.card)
            .overlay { PillShape(width: width, inset: 0.5).stroke(ShuttleTheme.hairline, lineWidth: 1) }
            .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { new in
                withAnimation(width == nil ? nil : Motion.move.move(reduceMotion: reduceMotion)) { width = new }
            }
    }

    /// What keeps to the pill's end while its width changes.
    private func edge(at width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            if let isExpanded {
                WorkChevron(isExpanded: isExpanded)
                    .offset(x: -PillLook.chevron - PillLook.labelInsets.trailing)
            }
            if let startedAt {
                ElapsedTime(startedAt: startedAt, spoken: spokenTime)
                    .fixedSize()
                    .offset(x: PillLook.timeGap)
            }
        }
        .frame(width: 0, height: PillLook.height, alignment: .leading)
        .modifier(Shift(scale: displayScale, start: 0, done: -width).ignoredByLayout())
        .allowsHitTesting(false)
    }
}

/// Its own width rather than the one it is laid out with, so it can grow to it.
nonisolated private struct PillShape: Shape {
    var width: CGFloat?
    var inset: CGFloat = 0

    var animatableData: CGFloat {
        get { width ?? 0 }
        set { if width != nil { width = newValue } }
    }

    func path(in rect: CGRect) -> Path {
        let drawn = CGRect(x: rect.minX, y: rect.minY, width: width ?? rect.width, height: rect.height)
        return Corner.shape(Corner.card - inset).path(in: drawn.insetBy(dx: inset, dy: inset))
    }
}

struct WorkChevron: View {
    let isExpanded: Bool

    var body: some View {
        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.symbol(9, .semibold))
            .foregroundStyle(ShuttleTheme.tertiaryText)
            .frame(width: PillLook.chevron)
            .accessibilityHidden(true)
    }
}

/// Reads as `spoken`, which gets the milliseconds.
private struct ElapsedTime: View {
    let startedAt: Date
    let spoken: (Int) -> String

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince(startedAt) * 1_000))
            Text(verbatim: DurationText.format(milliseconds: elapsed))
                .accessibilityLabel(Text(verbatim: spoken(elapsed)))
        }
        .font(.system(size: TypeSize.body).monospacedDigit())
        .foregroundStyle(ShuttleTheme.secondaryText)
    }
}

// MARK: - The label

/// The threads and the step they work on, whose words come in one after another.
struct PillLabel: View {
    let tool: String?
    let isWaiting: Bool

    @State private var label: StepLabel
    @State private var wordsDue = 0.0
    @State private var wordsDone = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(tool: String?, isWaiting: Bool) {
        self.tool = tool
        self.isWaiting = isWaiting
        _label = State(initialValue: StepLabel(Self.step(tool, isWaiting), at: .now))
    }

    private static func step(_ tool: String?, _ isWaiting: Bool) -> String {
        isWaiting ? StepLabel.waiting : tool ?? "Working"
    }

    var body: some View {
        let step = Self.step(tool, isWaiting)
        let words = WordMotion.split(label.shown)
        HStack(spacing: 10) {
            WeaveView(.pill, isResting: isWaiting)
            Self.text(words)
                .textRenderer(WordsIn(due: wordsDue, done: wordsDone, last: reduceMotion ? nil : words.count - 1))
                .font(.system(size: TypeSize.body))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityLabel(Text(verbatim: spoken))
        }
        .task(id: step) { await show(step) }
    }

    private var spoken: String {
        label.shown == StepLabel.waiting || label.shown == "Working" ? label.shown : "Working · " + label.shown
    }

    private static func text(_ words: [String]) -> Text {
        words.enumerated().reduce(Text(verbatim: "")) { text, word in
            Text("\(text)\(Text(verbatim: word.element).customAttribute(WordIndex(index: word.offset)))")
        }
    }

    private func show(_ step: String) async {
        let old = label.shown
        while let again = label.offer(step, at: .now) {
            try? await Task.sleep(for: .seconds(again.timeIntervalSinceNow))
            if Task.isCancelled { return }
        }
        guard label.shown != old else { return }
        let time = WordMotion.time(words: reduceMotion ? 1 : WordMotion.split(step).count)
        wordsDue += time
        withAnimation(WordMotion.pace(time)) { wordsDone += time }
    }
}

nonisolated private struct WordIndex: TextAttribute {
    let index: Int
}

nonisolated private struct WordsIn: TextRenderer {
    private static let rise: CGFloat = 6

    let due: Double
    var done: Double
    /// The last word's index; nil when all come in together, without rising.
    let last: Int?

    var animatableData: Double {
        get { done }
        set { done = newValue }
    }

    var displayPadding: EdgeInsets { EdgeInsets(top: 0, leading: 0, bottom: Self.rise, trailing: 0) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for run in layout.flatMap({ $0 }) {
            let after = last.map { $0 - (run[WordIndex.self]?.index ?? $0) } ?? 0
            let shown = WordMotion.progress(after: after, timeLeft: due - done)
            var word = context
            word.opacity = shown
            if last != nil { word.translateBy(x: 0, y: Self.rise * (1 - shown)) }
            word.draw(run)
        }
    }
}
