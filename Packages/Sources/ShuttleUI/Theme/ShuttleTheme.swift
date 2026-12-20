import AppKit
import SwiftUI

public enum ShuttleTheme {
    public static let accent = Color(nsColor: .systemBlue)
    public static let secondaryText = Color(nsColor: .secondaryLabelColor)
    public static let tertiaryText = Color(nsColor: .tertiaryLabelColor)
    public static let hairline = Color(nsColor: .separatorColor)
    public static let codeBackground = Color.primary.opacity(0.04)
    public static let codeHeaderBackground = Color.primary.opacity(0.07)
    public static let inlineCodeBackground = Color.primary.opacity(0.10)
    public static let added = Color(nsColor: .systemGreen)
    public static let removed = Color(nsColor: .systemRed)
    public static let warning = Color(nsColor: .systemOrange)
    public static let error = Color(nsColor: .systemRed)
    public static let rowBackground = Color.primary.opacity(0.03)
    public static let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
}
