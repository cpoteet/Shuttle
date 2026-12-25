import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct RowLookTests {
    /// With text selection on, as in the diff: an empty text is measured differently there.
    private static func height(of row: DiffRow) -> CGFloat {
        let host = NSHostingView(rootView: DiffRowView(row: row, gutter: 24).textSelection(.enabled).frame(width: 600))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    @Test func diffRowsWithoutANumberAreAsTallAsContextRows() {
        let context = Self.height(of: DiffRow(id: 0, kind: .context, oldNumber: 12, newNumber: 12, text: "let a = 1"))
        #expect(context > 10)
        let others = [
            DiffRow(id: 1, kind: .added, oldNumber: nil, newNumber: 13, text: "let b = 2"),
            DiffRow(id: 2, kind: .removed, oldNumber: 13, newNumber: nil, text: "let c = 3"),
            DiffRow(id: 3, kind: .added, oldNumber: nil, newNumber: 14, text: ""),
            DiffRow(id: 4, kind: .hunk, oldNumber: nil, newNumber: nil, text: "@@ -12,5 +12,6 @@"),
        ]
        for row in others {
            let height = Self.height(of: row)
            #expect(height == context, "\(row.kind) \(row.text): \(height), context \(context)")
        }
    }

    /// The most contrasting pixel on white; of the left half, where a row's text and icon are, unless given a width.
    private static func darkest(_ view: some View, width: CGFloat? = nil) throws -> CGFloat {
        let pixels = try pixels(of: view, width: width ?? 400, wholeWidth: width != nil)
        return pixels.map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 }.min() ?? 1
    }

    private static func pixels(of view: some View, width: CGFloat = 400,
                               wholeWidth: Bool = false) throws -> [NSColor] {
        let host = NSHostingView(rootView: view.frame(width: width).background(Color.white))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let size = host.bounds.size
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
            bitsPerPixel: 0))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return (0..<(wholeWidth ? bitmap.pixelsWide : bitmap.pixelsWide / 2)).flatMap { x in
            (0..<bitmap.pixelsHigh).compactMap { bitmap.colorAt(x: x, y: $0) }
        }
    }

    @Test func aToolRowWithNothingToExpandIsNotDimmed() throws {
        let plain = try Self.darkest(ToolRowView(call: ToolCall(id: "a", name: "Read", kind: .read, summary: "a.swift"),
                                                 result: nil, isRunning: false))
        let expandable = try Self.darkest(ToolRowView(call: ToolCall(id: "b", name: "Read", kind: .read,
                                                                     summary: "a.swift", input: "a.swift"),
                                                      result: nil, isRunning: false))
        #expect(expandable < 0.3)
        #expect(abs(plain - expandable) < 0.02)
    }

    @Test func replyLinksUseThePalette() throws {
        var link = NSColor.clear
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            link = NSColor(ActivityPalette.link).usingColorSpace(.sRGB)!
        }
        for text in ["[MMMM](https://example.com)", "`code` and [MMMM](https://example.com)"] {
            let bluest = try #require(try Self.pixels(of: MarkdownView(text))
                .max { $0.blueComponent - $0.redComponent < $1.blueComponent - $1.redComponent })
            #expect(abs(bluest.redComponent - link.redComponent) < 0.04, "\(text): \(bluest)")
            #expect(abs(bluest.greenComponent - link.greenComponent) < 0.04, "\(text): \(bluest)")
        }
    }

    /// The color most of a row has, and whether anything in it is as dark as the accent's badge.
    private static func look(isDefault: Bool = false, isPicked: Bool = false) throws -> (fill: [Int], accents: Int) {
        func parts(_ color: NSColor) -> [Int] {
            [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        let row = ApprovalChoiceRow(key: "1", title: AttributedString("Allow"), isDefault: isDefault,
                                    isPicked: isPicked, action: {}, trailing: { EmptyView() })
        let pixels = try pixels(of: row).map(parts)
        let counts = Dictionary(grouping: pixels) { $0 }.mapValues(\.count)
        let accent = PaletteTests.RGBA(ActivityPalette.accent, .aqua)
        let wanted = [accent.red, accent.green, accent.blue].map { Int(($0 * 255).rounded()) }
        let accents = pixels.count { zip($0, wanted).allSatisfy { abs($0 - $1) < 12 } }
        return (try #require(counts.max { $0.value < $1.value }?.key), accents)
    }

    /// Their fills are close in lightness, so the filled badge is Return's alone.
    @Test func onlyReturnsChoiceHasAFilledBadge() throws {
        func isClose(_ pixel: [Int], _ color: Color) -> Bool {
            let color = PaletteTests.RGBA(color, .aqua)
            return zip(pixel, [color.red, color.green, color.blue]).allSatisfy { abs(Double($0) - $1 * 255) < 8 }
        }
        let (standard, picked, plain) = (try Self.look(isDefault: true), try Self.look(isPicked: true), try Self.look())
        #expect(isClose(standard.fill, ActivityPalette.returnChoice), "\(standard.fill)")
        #expect(isClose(picked.fill, ActivityPalette.selected), "\(picked.fill)")
        #expect(plain.fill == [255, 255, 255])
        #expect(standard.accents > 600, "an 18 pt badge: \(standard.accents)")
        #expect(picked.accents < 100 && plain.accents < 100, "\(picked.accents), \(plain.accents)")
    }

    @Test func anExtraFolderShowsItsRemoveButtonWithoutThePointer() throws {
        let row = ExtraFolderRow(folder: ExtraFolder(url: URL(fileURLWithPath: "/w"), path: ""), onRemove: {})
        let darkest = try Self.darkest(row, width: 40)
        #expect(darkest < 0.6)
    }
}
