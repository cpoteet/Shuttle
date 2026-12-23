import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#colors
nonisolated enum ActivityPalette {
    static let accent = dynamic(0x3B5BDB, 0x4F6CE8)

    // MARK: - Surfaces

    static let background = dynamic(0xFBFBFC, 0x19191B)
    static let card = dynamic(0xFFFFFF, 0x252528)
    static let logBox = dynamic(0xF4F4F6, 0x151517)
    static let sidebarButton = dynamic(0xF9F9FA, 0x36363A)
    static let searchField = Color.primary.opacity(0.065)
    static let hover = dynamic(0xEDEDF0, 0x303035)
    static let sidebarHover = dynamic(0xE6E6EB, 0x303035)
    static let sidebarOpen = dynamic(0xDCDCE3, 0x3D3D44)
    static let taskChip = dynamic(0xEEF1FD, 0x232A45)
    static let bubble = dynamic(0xEFEFF2, 0x2D2D31)

    // MARK: - Lines

    static let outline = dynamic(0xE2E2E6, 0x3D3D42)
    static let hairline = dynamic(0xE6E6E9, 0x38383D)
    static let headerRule = dynamic(0xE9E9EC, 0x303035)
    static let divider = dynamic(0xE9E9EC, 0x303035)
    static let track = dynamic(0xE6E6EA, 0x3A3A40)
    static let spinnerTrack = dynamic(0xC9D1F5, 0x3B4678)

    // MARK: - Text and status

    static let text = dynamic(0x1C1C1E, 0xE0E0E4)
    static let secondary = dynamic(0x65656D, 0xA2A2AA)
    static let muted = dynamic(0x7C7C84, 0x82828A)
    static let value = dynamic(0x55555D, 0xB8B8C0)
    static let logText = dynamic(0x4A4A52, 0xC8C8CF)
    static let chipText = dynamic(0x4A4A52, 0xC8C8CF)
    static let link = dynamic(0x3451C7, 0x92A6F5)
    static let linkHover = dynamic(0x23389A, 0xB9C6F9)
    static let completed = dynamic(0x2F7D4F, 0x46A56E)
    static let failed = dynamic(0xB42318, 0xEE6A5F)
    static let warning = dynamic(0xC2410C, 0xE07B3C)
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

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
