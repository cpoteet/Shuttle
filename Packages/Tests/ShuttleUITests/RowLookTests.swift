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

    @Test func anExtraFolderShowsItsRemoveButtonWithoutThePointer() throws {
        let row = ExtraFolderRow(folder: ExtraFolder(url: URL(fileURLWithPath: "/w"), path: ""), onRemove: {})
        let darkest = try Self.darkest(row, width: 40)
        #expect(darkest < 0.6)
    }
}
