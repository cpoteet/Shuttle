import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct ThemeTests {
    private struct Exception {
        let file: String
        let value: String
        let reason: String
    }

    /// Every number `pattern` captures in the views' sources, `Theme/` aside.
    private static func literals(_ pattern: Regex<(Substring, Substring)>) throws -> [(file: String, value: String)] {
        let sources = URL(fileURLWithPath: #filePath).appending(path: "../../../Sources/ShuttleUI").standardizedFileURL
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: [(file: String, value: String)] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            guard file.deletingLastPathComponent().lastPathComponent != "Theme" else { continue }
            found += try String(contentsOf: file, encoding: .utf8).matches(of: pattern)
                .map { (file.lastPathComponent, String($0.1)) }
        }
        return found
    }

    private static func unexplained(_ found: [(file: String, value: String)], _ allowed: [Exception]) -> [String] {
        found.filter { literal in !allowed.contains { $0.file == literal.file && $0.value == literal.value } }
            .map { "\($0.file): \($0.value)" }
    }

    @Test func cornersComeFromTheScale() throws {
        let allowed = [
            Exception(file: "UsageSection.swift", value: "2", reason: "a bar 4 pt high"),
            Exception(file: "ContextPopover.swift", value: "2", reason: "a swatch 8 pt high"),
            Exception(file: "TaskSections.swift", value: "2", reason: "the mark on a stop button"),
            Exception(file: "MarkdownView.swift", value: "1.5", reason: "the bar beside a quote"),
        ]
        let found = Self.unexplained(try Self.literals(/cornerRadius: ?([0-9.]+)/), allowed)
        #expect(found.isEmpty, "\(found)")
    }

    /// Symbols say `.symbol(9)`, and the headings in a reply keep a list of their own in `MarkdownView`.
    @Test func sizesComeFromTheScale() throws {
        let found = Self.unexplained(try Self.literals(/[ (](?:size|ofSize): ?([0-9.]+)/), [])
        #expect(found.isEmpty, "\(found)")
    }

    @Test func finishedWorkHasNoBox() throws {
        let items = [ThreadItem.tool(call: ToolCall(id: "c", name: "Run", kind: .command, summary: "ls"),
                                     result: ToolResult(toolCallID: "c", isError: false))]
        let work = WorkSummaryView(summary: WorkSummary(items: items, durationMs: nil), items: items, isRunning: false,
                                   streamingItemID: nil, startedAt: nil, folder: URL(fileURLWithPath: "/w"))
        let line = NSHostingView(rootView: Text(verbatim: "1 command").font(.system(size: TypeSize.detail)))
        let host = NSHostingView(rootView: work.background(ActivityPalette.window))
        #expect(host.fittingSize.height == line.fittingSize.height + 8)

        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.colorSpace = .sRGB
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        for (x, y) in [(0, 0), (bitmap.pixelsWide / 2, 0), (0, bitmap.pixelsHigh / 2), (bitmap.pixelsWide - 1, 1)] {
            var pixel = [0, 0, 0, 0]
            bitmap.getPixel(&pixel, atX: x, y: y)
            #expect(pixel == [0xFF, 0xFE, 0xFA, 0xFF], "\(x), \(y)")
        }
    }
}
