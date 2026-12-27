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
    var onFork: (() -> Void)?
    var onEdit: (() -> Void)?
    let onCopy: () -> Void

    static let padding = CGSize(width: 16, height: 9)
    private static let shape = Corner.shape(Corner.card)

    var body: some View {
        Self.text(text, isCommand: isCommand, skillNames: skillNames)
            .textSelection(.enabled)
            .background(ShuttleTheme.bubble, in: Self.shape)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(Text(verbatim: "You said: " + text))
            .accessibilityValue(Text(verbatim: sentAt.map { MessageTime.text(for: $0, now: Date()) } ?? ""),
                                isEnabled: sentAt != nil)
            .accessibilityActions {
                Button("Copy Message", action: onCopy)
                if let onEdit { Button("Edit Message", action: onEdit) }
                if let onFork { Button("Fork from This Message", action: onFork) }
            }
    }

    /// The bubble's frame when its text is at `text`.
    static func around(_ text: CGRect) -> CGRect { text.insetBy(dx: -padding.width, dy: -padding.height) }

    static func text(_ text: String, isCommand: Bool, skillNames: Set<String>) -> some View {
        Text(colored(text, skillNames: skillNames))
            .font(isCommand ? .system(size: TypeSize.code, design: .monospaced) : .system(size: TypeSize.reading))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, padding.width)
            .padding(.vertical, padding.height)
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
