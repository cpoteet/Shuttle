import ShuttleCore
import SwiftUI

nonisolated enum MessageTime {
    static func text(for date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        // The system's formats put a narrow no-break space before "PM".
        let time = date.formatted(style.hour().minute()).replacingOccurrences(of: "\u{202F}", with: " ")
        if calendar.isDate(date, inSameDayAs: now) { return time }
        return date.formatted(style.month(.abbreviated).day()) + ", " + time
    }
}

/// Proposes `fraction` of the offered width, lets the child be narrower, and puts it at the trailing edge.
struct TrailingBubbleLayout: Layout {
    var fraction: CGFloat = 0.8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(offer(proposal))
        guard let width = proposal.width, width.isFinite else { return size }
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing,
                              proposal: offer(proposal))
    }

    private func offer(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard let width = proposal.width, width.isFinite else { return .unspecified }
        return ProposedViewSize(width: width * fraction, height: nil)
    }
}

struct UserBubble: View {
    let text: String
    let isCommand: Bool
    var sentAt: Date?
    var skillNames: Set<String> = []
    let onCopy: () -> Void

    private static let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        Text(Self.colored(text, skillNames: skillNames))
            .font(isCommand ? .system(size: 13.5, design: .monospaced) : .system(size: 15))
            .multilineTextAlignment(.leading)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(ShuttleTheme.bubble, in: Self.shape)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(Text(verbatim: "You said: " + text))
            .accessibilityValue(Text(verbatim: sentAt.map { MessageTime.text(for: $0, now: Date()) } ?? ""),
                                isEnabled: sentAt != nil)
            .accessibilityAction(named: "Copy Message", onCopy)
    }

    static func colored(_ text: String, skillNames: Set<String>) -> AttributedString {
        var colored = AttributedString(text)
        for mention in SkillMentions.find(in: text, names: skillNames) {
            guard let range = Range(mention.range, in: colored) else { continue }
            colored[range].foregroundColor = ActivityPalette.link
        }
        return colored
    }
}
