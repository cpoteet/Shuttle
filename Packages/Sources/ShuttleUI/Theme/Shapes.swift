import SwiftUI

// See docs/notes/implementation-notes.md#corners-and-type
nonisolated enum Corner {
    /// Small chips, inline code.
    static let small: CGFloat = 6
    /// Rows and chips.
    static let row: CGFloat = 10
    /// Blocks in the thread or inside a card, menus.
    static let block: CGFloat = 14
    /// Cards, bubbles, the working pill.
    static let card: CGFloat = 20
    /// The message box, a pill while it has one line.
    static let box: CGFloat = 26

    static func shape(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}
