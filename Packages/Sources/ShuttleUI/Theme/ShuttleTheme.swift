import SwiftUI

public enum ShuttleTheme {
    public static let accent = ActivityPalette.accent
    public static let secondaryText = ActivityPalette.secondary
    public static let tertiaryText = ActivityPalette.muted
    public static let hairline = ActivityPalette.outline
    static let tableRowLine = hairline.opacity(0.7)
    public static let codeBackground = Color.primary.opacity(0.04)
    public static let codeHeaderBackground = Color.primary.opacity(0.04)
    public static let inlineCodeBackground = Color.primary.opacity(0.10)
    public static let added = ActivityPalette.completed
    public static let removed = ActivityPalette.failed
    public static let warning = ActivityPalette.warning
    public static let error = ActivityPalette.failed
    public static let rowBackground = Color.primary.opacity(0.03)
    public static let bubble = ActivityPalette.bubble
    public static let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
}
