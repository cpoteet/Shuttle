import SwiftUI

// See docs/notes/implementation-notes.md#corners-and-type
nonisolated enum TypeSize {
    static let small: CGFloat = 11.5
    static let detail: CGFloat = 12.5
    static let body: CGFloat = 13
    static let reading: CGFloat = 15
    /// Between the lines of what is read at length.
    static let readingLineSpacing: CGFloat = 5
    /// "Needs you" and the other groups in the sidebar.
    static let group: CGFloat = 12
    static let folder: CGFloat = 13.5
    /// A step of the setup checklist.
    static let step: CGFloat = 14
    static let card: CGFloat = 16
    static let panel: CGFloat = 18
    /// A pane's name in Settings.
    static let title: CGFloat = 20
    static let greeting: CGFloat = 34
    static let code: CGFloat = 13
    /// The six levels of heading in a reply.
    static let replyHeadings: [CGFloat] = [22, 18, 16, 15, 15, 15]
}

extension Font {
    /// SF Rounded, for Shuttle's own headings and those in a reply.
    static func heading(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }

    /// The key that picks a row.
    static let key = Font.system(size: TypeSize.small, weight: .medium, design: .rounded).monospacedDigit()

    /// Small capitals over a group of rows.
    static let label = Font.system(size: TypeSize.small, weight: .semibold)
    static let labelTracking: CGFloat = 0.4

    /// A symbol's size is its drawing's, so it isn't on the text's scale.
    static func symbol(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}
