import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#colors
nonisolated enum ActivityPalette {
    static let accent = dynamic(0x1B3A57, 0xF5E6C8)
    static let onAccent = dynamic(0xFFFFFF, 0x1B2436)
    /// `AccentColor` in the asset catalog, which colors the system's own controls.
    static let systemAccent = dynamic(0x1B3A57, 0x44739C)

    // MARK: - The icon's threads

    private static let threads = [
        dynamic(0xD9263E, 0xF04050), dynamic(0xF46036, 0xFF7A45), dynamic(0xF9B233, 0xFFC145),
        dynamic(0x2A9D8F, 0x3DBFAE), dynamic(0x1B3A57, 0xF5E6C8),
    ]

    /// Red, orange, gold, teal, and navy, which is cream in dark.
    static func thread(_ index: Int) -> Color { threads[index] }

    // MARK: - Surfaces

    static let window = dynamic(0xFFFEFA, 0x191F2C)
    /// The sidebar and the right panel, in an active and an inactive window.
    static let panel = dynamic(0xFBF4E6, 0x202838)
    static let panelInactive = dynamic(0xFDF9F0, 0x202838)
    /// Cards, menus and the message box.
    static let card = dynamic(0xFFFFFF, 0x232C3D)
    static let selected = dynamic(0xF9DFA3, 0x54461F)
    /// The row of a card that Return picks, and a menu's choice in effect.
    static let returnChoice = dynamic(0xF3EBDA, 0x323D52)
    static let returnChoiceHover = dynamic(0xE8DFCD, 0x3C4658)
    static let bubble = dynamic(0xFCEDC9, 0x43391F)
    static let taskChip = dynamic(0xFCEFCF, 0x373326)
    /// A row in the sidebar that just changed.
    static let lit = taskChip
    /// Behind the small windows that show the themes.
    static let desk = dynamic(0xFFE9C8, 0x101520)
    static let logBox = dynamic(0xF8F3E8, 0x141924)
    static let hover = tint(0.07, 0.08)
    static let sidebarHover = dynamic(0xF3EAD6, 0x2D3547)

    // MARK: - Fills on any surface

    static let faintFill = tint(0.03, 0.03)
    static let code = tint(0.04, 0.04)
    static let inlineCode = tint(0.10, 0.10)
    static let menuHover = tint(0.06, 0.05)
    static let menuPressed = tint(0.08, 0.08)
    static let switchedOff = tint(0.18, 0.18)

    // MARK: - Lines

    static let outline = dynamic(0xE8DCC5, 0x343E51)
    static let hairline = outline
    static let headerRule = outline
    static let divider = outline
    static let track = dynamic(0xEEE3CC, 0x374155)
    /// The chosen part of a segmented control, on `track`.
    static let segment = dynamic(0xFFFFFF, 0x4A566C)
    static let spinnerTrack = dynamic(0xE3D8C0, 0x465066)

    // MARK: - Text and status

    static let text = dynamic(0x26231D, 0xF4ECDC)
    static let secondary = dynamic(0x686155, 0xB0AB9F)
    static let muted = dynamic(0x7A7263, 0x8F8A7E)
    static let value = dynamic(0x5D564A, 0xC2BCAF)
    static let logText = dynamic(0x524B40, 0xD0C9BA)
    static let chipText = dynamic(0x524B40, 0xD0C9BA)
    static let link = dynamic(0x1B6B61, 0x6FD3C4)
    static let linkHover = dynamic(0x124B44, 0xA0E6DB)
    static let completed = dynamic(0x2A7247, 0x47A66F)
    static let failed = dynamic(0xB42318, 0xEE6C61)
    static let error = dynamic(0xB42318, 0xF37B70)
    static let warning = dynamic(0xB23A0A, 0xE07B3C)
    static let waiting = dynamic(0xB23A0A, 0xEE8F54)
    static let finished = dynamic(0x2A7247, 0x5CBA84)
    static let taskChipText = text
    static let taskChipElapsed = secondary

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        })
    }

    /// Brown in light and cream in dark, so it shows on every surface.
    private static func tint(_ light: CGFloat, _ dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? rgb(0xFFECC8).withAlphaComponent(dark) : rgb(0x3C2800).withAlphaComponent(light)
        })
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
