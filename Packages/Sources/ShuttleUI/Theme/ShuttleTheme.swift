import SwiftUI

public enum ShuttleTheme {
    public static let accent = ActivityPalette.accent
    public static let window = ActivityPalette.window
    public static let text = ActivityPalette.text
    public static let secondaryText = ActivityPalette.secondary
    public static let tertiaryText = ActivityPalette.muted
    public static let hairline = ActivityPalette.outline
    static let tableRowLine = hairline.opacity(0.8)
    public static let codeBackground = ActivityPalette.code
    public static let codeHeaderBackground = ActivityPalette.code
    public static let inlineCodeBackground = ActivityPalette.inlineCode
    public static let added = ActivityPalette.completed
    public static let removed = ActivityPalette.failed
    public static let warning = ActivityPalette.warning
    public static let error = ActivityPalette.error
    public static let rowBackground = ActivityPalette.faintFill
    public static let bubble = ActivityPalette.bubble
    public static let cardShape = Corner.shape(Corner.card)
    static let blockShape = Corner.shape(Corner.block)
}
