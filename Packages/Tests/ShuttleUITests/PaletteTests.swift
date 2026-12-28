import AppKit
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct PaletteTests {
    struct RGBA {
        var red, green, blue, alpha: Double

        init(_ color: Color, _ appearance: NSAppearance.Name) {
            var resolved = NSColor.clear
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                resolved = NSColor(color).usingColorSpace(.sRGB)!
            }
            (red, green, blue, alpha) = (resolved.redComponent, resolved.greenComponent, resolved.blueComponent,
                                         resolved.alphaComponent)
        }

        func over(_ below: RGBA) -> RGBA {
            var mixed = self
            mixed.red = red * alpha + below.red * (1 - alpha)
            mixed.green = green * alpha + below.green * (1 - alpha)
            mixed.blue = blue * alpha + below.blue * (1 - alpha)
            mixed.alpha = 1
            return mixed
        }

        var luminance: Double {
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }

    /// Colors painted on each other, the opaque one first.
    struct Surface {
        let name: String
        let layers: [Color]

        func painted(_ appearance: NSAppearance.Name) -> RGBA {
            layers.dropFirst().reduce(RGBA(layers[0], appearance)) { RGBA($1, appearance).over($0) }
        }

        func with(_ name: String, _ layer: Color) -> Surface { Surface(name: name, layers: layers + [layer]) }
    }

    struct Pair {
        let name: String
        let color: Color
        let surfaces: [Surface]
        let allowed: ClosedRange<Double>

        init(_ name: String, _ color: Color, on surfaces: [Surface], _ allowed: ClosedRange<Double>) {
            (self.name, self.color, self.surfaces, self.allowed) = (name, color, surfaces, allowed)
        }
    }

    static func contrast(_ color: Color, on surface: Surface, _ appearance: NSAppearance.Name) -> Double {
        let below = surface.painted(appearance)
        let front = RGBA(color, appearance).over(below).luminance
        let back = below.luminance
        return (max(front, back) + 0.05) / (min(front, back) + 0.05)
    }

    // MARK: - Surfaces

    static let window = Surface(name: "window", layers: [ActivityPalette.window])
    static let box = Surface(name: "message box, card or menu", layers: [ActivityPalette.card])
    static let hoveredRow = box.with("hovered row", ComposerLook.hoverFill)
    static let badge = hoveredRow.with("key badge in a hovered row", ComposerLook.hoverFill)
    static let openChip = window.with("open menu chip", ComposerLook.pressedFill)
    static let row = window.with("tool or work row", ShuttleTheme.rowBackground)
    static let code = window.with("code block", ShuttleTheme.codeBackground)
    static let codeHeader = code.with("code header or hunk line", ShuttleTheme.codeHeaderBackground)
    static let toolText = row.with("tool row text", ShuttleTheme.codeBackground)
    static let cardCode = box.with("command in a card", ShuttleTheme.codeBackground)
    static let inlineCode = window.with("inline code", ShuttleTheme.inlineCodeBackground)
    static let addedLine = code.with("added line", ShuttleTheme.added.opacity(0.12))
    static let removedLine = code.with("removed line", ShuttleTheme.removed.opacity(0.12))
    static let panel = Surface(name: "panel", layers: [ActivityPalette.panel])
    static let card = Surface(name: "panel card", layers: [ActivityPalette.card])
    static let highlightedCard = Surface(name: "highlighted card", layers: [ActivityPalette.lit])
    static let highlightedRow = panel.with("highlighted finished row", ActivityPalette.lit)
    static let hover = panel.with("panel hover", ActivityPalette.hover)
    static let toolbarHover = window.with("toolbar button", ActivityPalette.hover)
    static let logBox = Surface(name: "log box", layers: [ActivityPalette.logBox])
    static let chip = Surface(name: "task chip", layers: [ActivityPalette.taskChip])
    static let selectedRow = panel.with("selected row", ActivityPalette.selected)
    static let pickedAnswer = box.with("picked answer", ActivityPalette.selected)
    static let goldBadge = pickedAnswer.with("key badge on a picked answer", ActivityPalette.menuHover)
    static let accent = Surface(name: "accent", layers: [ShuttleTheme.accent])
    static let returnChoice = box.with("Return's choice", ActivityPalette.returnChoice)
    static let hoveredReturnChoice = box.with("Return's choice under the pointer", ActivityPalette.returnChoiceHover)
    static let litRow = panel.with("a row that just changed", ActivityPalette.lit)
    static let sidebarRow = panel.with("sidebar row under the pointer", ComposerLook.hoverFill)
    static let foundWords = box.with("words found", ActivityPalette.selected)
    static let bubble = window.with("sent message bubble", ShuttleTheme.bubble)
    static let segments = [ActivityPalette.track, ActivityPalette.segment]
        .map { Surface(name: "segmented control", layers: [$0]) }
    static let settingsNotice = window.with("notice in Settings", ActivityPalette.taskChip)
    static let hoveredChip = window.with("hovered task chip", ActivityPalette.taskChip.opacity(0.8))

    static let panelRow = panel.with("panel transcript row", ShuttleTheme.rowBackground)
    static let panelToolText = panelRow.with("panel transcript tool text", ShuttleTheme.codeBackground)
    static let panelBubble = panel.with("panel transcript message bubble", ShuttleTheme.bubble)
    static let panelCode = panel.with("panel transcript code", ShuttleTheme.codeBackground)
    static let panelCodeHeader = panelCode.with("panel transcript code header",
                                                ShuttleTheme.codeHeaderBackground)
    static let panelAddedLine = panelCode.with("added line in the panel", ShuttleTheme.added.opacity(0.12))
    static let panelRemovedLine = panelCode.with("removed line in the panel", ShuttleTheme.removed.opacity(0.12))

    static let thread = [window, box, hoveredRow, row, code, toolText, cardCode, panel, panelRow, panelToolText]
    static let codeLines = [codeHeader, panelCodeHeader, addedLine, removedLine, panelAddedLine, panelRemovedLine]
    static let pressedRow = box.with("pressed menu row", ComposerLook.pressedFill)
    static let activity = [panel, card, highlightedCard]

    // MARK: - Pairs

    static let text = 4.5...21.0
    static let muted = 3.0...21.0
    static let hairline = 1.15...2.0

    static let pairs: [Pair] = [
        Pair("primary", .primary, on: thread + codeLines + [openChip, inlineCode, bubble, panelBubble], text),
        Pair("secondaryText", ShuttleTheme.secondaryText, on: thread + [openChip, codeHeader, panelCodeHeader, badge],
             text),
        Pair("tertiaryText", ShuttleTheme.tertiaryText, on: thread + codeLines, muted),
        Pair("added", ShuttleTheme.added, on: [window, box, row, code, panel, panelRow], text),
        Pair("removed", ShuttleTheme.removed, on: [window, box, row, code, panel, panelRow], text),
        Pair("warning", ShuttleTheme.warning, on: [window, box, row, panel, panelRow], text),
        Pair("error", ShuttleTheme.error, on: [window, box, row, toolText, panel, panelToolText], text),
        // Nothing in the accent sits in a tool's output, the last of `thread`.
        Pair("accent", ShuttleTheme.accent, on: thread.dropLast() + activity + [chip, hoveredChip, openChip, pressedRow],
             muted),
        Pair("reply link", ActivityPalette.link, on: [window, row, panel, panelRow], text),
        Pair("link in a bubble", ActivityPalette.link, on: [bubble, panelBubble], text),
        Pair("skill name in the message box", ActivityPalette.link, on: [box], text),

        Pair("panel text", ActivityPalette.text, on: activity + [hover, highlightedRow], text),
        Pair("panel secondary", ActivityPalette.secondary, on: activity + [hover, highlightedRow, logBox], text),
        Pair("panel value", ActivityPalette.value, on: [panel], text),
        Pair("new session text", ActivityPalette.text, on: [panel, sidebarRow], text),
        Pair("search placeholder", ActivityPalette.muted, on: [box], muted),
        Pair("search icon", ActivityPalette.value, on: [box], muted),
        Pair("text on a lit row", ActivityPalette.text, on: [litRow], text),
        Pair("secondary on a lit row", ActivityPalette.secondary, on: [litRow], text),
        Pair("log text", ActivityPalette.logText, on: [logBox], text),
        Pair("chip text", ActivityPalette.chipText, on: [window, panel, card, hover, toolbarHover], text),
        Pair("link", ActivityPalette.link, on: activity, text),
        Pair("link hover", ActivityPalette.linkHover, on: activity, text),
        Pair("completed", ActivityPalette.completed, on: [panel], text),
        Pair("failed", ActivityPalette.failed, on: [panel], text),
        Pair("usage warning", ActivityPalette.warning, on: [panel], muted),
        Pair("panel muted", ActivityPalette.muted, on: activity + [hover, highlightedRow], muted),
        Pair("task chip text", ActivityPalette.taskChipText, on: [chip, hoveredChip], text),
        Pair("task chip time", ActivityPalette.taskChipElapsed, on: [chip, hoveredChip], text),

        Pair("text", ActivityPalette.text, on: thread + codeLines + [openChip, inlineCode, bubble, panelBubble], text),
        Pair("text on gold", ActivityPalette.text, on: [selectedRow, pickedAnswer, goldBadge, foundWords], text),
        Pair("on the accent", ActivityPalette.onAccent, on: [accent], text),
        Pair("text on Return's choice", ActivityPalette.text, on: [returnChoice, hoveredReturnChoice], text),
        Pair("secondary on Return's choice", ActivityPalette.secondary, on: [returnChoice], text),
        Pair("Return's key badge", ShuttleTheme.accent, on: [returnChoice, hoveredReturnChoice], muted),
        Pair("segmented control", ActivityPalette.text, on: segments, text),
        Pair("notice in Settings", ActivityPalette.text, on: [settingsNotice], text),
        Pair("warning sign", ActivityPalette.warning, on: [settingsNotice, panel, sidebarRow], muted),
        Pair("settings symbol", ActivityPalette.secondary, on: [panel, sidebarRow], muted),
        Pair("update sign", ActivityPalette.link, on: [panel, sidebarRow], muted),
        Pair("white glyph", .white, on: [ActivityPalette.completed, ActivityPalette.failed, ActivityPalette.muted]
            .map { Surface(name: "status dot", layers: [$0]) }, muted),

        Pair("hairline", ShuttleTheme.hairline, on: [window, box, row, code, panel, panelRow],
             hairline),
        Pair("approval border", ApprovalLook.border, on: [box], hairline),
        Pair("plan block border", ApprovalLook.border.opacity(0.6), on: [box], hairline),
        Pair("table row line", ShuttleTheme.tableRowLine, on: [window, panel], hairline),
        Pair("menu divider", ShuttleTheme.hairline.opacity(0.6), on: [box], hairline),
        Pair("panel hairline", ActivityPalette.hairline, on: [window, panel, card], hairline),
        Pair("panel header rule", ActivityPalette.headerRule, on: [panel], hairline),
        Pair("panel divider", ActivityPalette.divider, on: [panel], hairline),
        Pair("usage track", ActivityPalette.track, on: [panel], hairline),
        Pair("spinner track", ActivityPalette.spinnerTrack, on: activity + [chip, hoveredChip], hairline),
    ] + syntax

    static let syntax: [Pair] = [
        ("keyword", TokenKind.keyword), ("string", .string), ("comment", .comment), ("number", .number),
        ("type", .builtinType), ("attribute", .attribute), ("property", .property), ("plain", .plain),
    ].map { Pair("syntax \($0.0)", SyntaxHighlighter.color(for: $0.1), on: [code, panelCode], text) }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func contrast(_ appearance: NSAppearance.Name) {
        for pair in Self.pairs {
            for surface in pair.surfaces {
                let ratio = Self.contrast(pair.color, on: surface, appearance)
                #expect(pair.allowed.contains(ratio),
                        "\(pair.name) on \(surface.name), \(appearance.rawValue): \(ratio)")
            }
        }
    }

    /// Navy is the icon's; anything brighter is the old look's blue. System controls keep theirs.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func noBrightBlueIsLeft(_ appearance: NSAppearance.Name) {
        var colors = Self.pairs.map { ($0.name, $0.color) }
        colors += ContextSwatch.values.indices.map { ("context swatch \($0)", ContextSwatch.color($0)) }
        for (name, color) in colors {
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                NSColor(color).usingColorSpace(.sRGB)!.getHue(&hue, saturation: &saturation, brightness: &brightness,
                                                              alpha: nil)
            }
            let isBlue = (195...255).contains(hue * 360) && saturation > 0.35 && brightness > 0.5
            #expect(!isBlue, "\(name), \(appearance.rawValue): \(hue * 360)°")
        }
    }

    @Test func contrastFormula() {
        let black = Surface(name: "black", layers: [.black])
        #expect(abs(Self.contrast(.white, on: black, .aqua) - 21) < 0.01)
        let white = Surface(name: "white", layers: [.white])
        let gray = Color(nsColor: NSColor(srgbRed: 0x76 / 255, green: 0x76 / 255, blue: 0x76 / 255, alpha: 1))
        #expect(abs(Self.contrast(gray, on: white, .aqua) - 4.54) < 0.01)
        #expect(abs(Self.contrast(.black.opacity(0.5), on: white, .aqua) - 3.95) < 0.05)
    }

    @Test func darkSurfacesKeepTheirOrder() {
        func light(_ color: Color, _ appearance: NSAppearance.Name) -> Double { RGBA(color, appearance).luminance }
        let window = ActivityPalette.window
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            #expect(light(ActivityPalette.card, appearance) > light(ActivityPalette.panel, appearance))
            #expect(light(ActivityPalette.logBox, appearance) < light(ActivityPalette.card, appearance))
        }
        #expect(light(ActivityPalette.panel, .aqua) < light(window, .aqua))
    }

    @Test func noViewUsesTheSystemsSurfaces() throws {
        let sources = URL(fileURLWithPath: #filePath).appending(path: "../../../Sources/ShuttleUI").standardizedFileURL
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var count = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            count += 1
            guard file.deletingLastPathComponent().lastPathComponent != "Theme" else { continue }
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in ["windowBackgroundColor", "textBackgroundColor"] {
                #expect(!text.contains(name), "\(name) in \(file.lastPathComponent)")
            }
        }
        #expect(count > 80)
    }

    /// System controls take the app's accent color, which only the asset catalog can set.
    @Test func theAppsAccentIsThePalettes() throws {
        struct ColorSet: Decodable {
            struct Entry: Decodable {
                struct Appearance: Decodable { let value: String }
                struct Value: Decodable { let components: [String: String] }
                let appearances: [Appearance]?
                let color: Value
            }
            let colors: [Entry]
        }
        let file = URL(fileURLWithPath: #filePath).appending(path: "../../../../Shuttle/Assets.xcassets")
            .appending(path: "AccentColor.colorset/Contents.json").standardizedFileURL
        let set = try JSONDecoder().decode(ColorSet.self, from: Data(contentsOf: file))
        #expect(set.colors.count == 2)
        for entry in set.colors {
            let isDark = entry.appearances?.contains { $0.value == "dark" } ?? false
            let accent = RGBA(ActivityPalette.systemAccent, isDark ? .darkAqua : .aqua)
            for (name, value) in [("red", accent.red), ("green", accent.green), ("blue", accent.blue)] {
                let hex = try #require(entry.color.components[name]?.dropFirst(2))
                #expect(Int(hex, radix: 16) == Int((value * 255).rounded()), "\(name), dark: \(isDark)")
            }
        }
    }
}
