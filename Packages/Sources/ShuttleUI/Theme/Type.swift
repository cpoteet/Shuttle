import SwiftUI

// See docs/notes/implementation-notes.md#corners-and-type
nonisolated enum TypeSize {
    static let small: CGFloat = 11.5
    static let detail: CGFloat = 12.5
    static let body: CGFloat = 13
    static let reading: CGFloat = 15
    /// A pane's name in Settings.
    static let title: CGFloat = 20
    static let greeting: CGFloat = 28
    static let code: CGFloat = 13
}

extension Font {
    /// SF Rounded, for folder names, panel headings, card titles and the greeting.
    static func heading(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .rounded) }

    /// The key that picks a row.
    static let key = Font.system(size: TypeSize.small, weight: .medium, design: .rounded).monospacedDigit()

    /// A symbol's size is its drawing's, so it isn't on the text's scale.
    static func symbol(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}
