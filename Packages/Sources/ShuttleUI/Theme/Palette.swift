import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#colors
nonisolated enum ActivityPalette {
    static let accent = dynamic(0x3B5BDB, 0x4F6CE8)

    // MARK: - Surfaces

    /// The sidebar as macOS draws it, in an active and an inactive window.
    static let panel = dynamic(0xEEECED, 0x25262A)
    static let panelInactive = dynamic(0xF3F1F2, 0x25262A)
    static let card = dynamic(0xFFFFFF, 0x28282B)
    static let logBox = dynamic(0xF4F4F6, 0x151517)
    static let sidebarButton = dynamic(0xF9F9FA, 0x36363A)
    static let searchField = Color.primary.opacity(0.065)
    static let hover = tint(0.07, 0.08)
    static let sidebarHover = dynamic(0xE6E6EB, 0x303035)
    static let sidebarOpen = dynamic(0xDCDCE3, 0x3D3D44)
    static let taskChip = dynamic(0xEEF1FD, 0x232A45)
    static let bubble = dynamic(0xEFEFF2, 0x2D2D31)

    // MARK: - Lines

    static let outline = tint(0.115, 0.14)
    static let hairline = tint(0.10, 0.12)
    static let headerRule = tint(0.09, 0.09)
    static let divider = tint(0.09, 0.09)
    static let track = tint(0.10, 0.13)
    static let spinnerTrack = dynamic(0xC9D1F5, 0x3B4678)

    // MARK: - Text and status

    static let text = dynamic(0x1C1C1E, 0xE0E0E4)
    static let secondary = dynamic(0x5D5D65, 0xA2A2AA)
    static let muted = dynamic(0x737379, 0x82828A)
    static let value = dynamic(0x55555D, 0xB8B8C0)
    static let logText = dynamic(0x4A4A52, 0xC8C8CF)
    static let chipText = dynamic(0x4A4A52, 0xC8C8CF)
    static let link = dynamic(0x3451C7, 0x92A6F5)
    static let linkHover = dynamic(0x23389A, 0xB9C6F9)
    static let completed = dynamic(0x2A7247, 0x46A56E)
    static let failed = dynamic(0xB42318, 0xEE6A5F)
    static let error = dynamic(0xB42318, 0xF2796E)
    static let warning = dynamic(0xB23A0A, 0xE07B3C)
    static let waiting = dynamic(0xB23A0A, 0xEE8F54)
    static let finished = dynamic(0x2A7247, 0x5CBA84)
    static let taskChipText = dynamic(0x23389A, 0xB9C6F9)
    static let taskChipElapsed = dynamic(0x4A5BA8, 0x97A5E0)

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        })
    }

    /// Black in light and white in dark, so it shows on every surface.
    private static func tint(_ light: CGFloat, _ dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor(white: 1, alpha: dark) : NSColor(white: 0, alpha: light)
        })
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
