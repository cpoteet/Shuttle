import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

enum ContextTestData {
    static let window = 1_000_000

    /// The categories of a real reading, in the order the agent lists them.
    static let breakdown = ContextBreakdown(categories: [
        category("system_prompt", "System prompt", 2_583),
        category("system_tools", "System tools", 12_715),
        category("mcp_tools_deferred", "MCP tools (deferred)", 224, .deferred),
        category("system_tools_deferred", "System tools (deferred)", 20_799, .deferred),
        category("custom_agents", "Custom agents", 337),
        category("memory_files", "Memory files", 1_294),
        category("skills", "Skills", 9_970),
        category("messages", "Messages", 10_655),
        category("empty", "Empty", 0),
        category("autocompact_buffer", "Autocompact buffer", 33_000, .buffer),
        category("free_space", "Free space", 929_446, .free),
    ], lists: [
        ContextBreakdown.ItemList(id: "mcp", title: "MCP tools", items: (1...40).map {
            ContextBreakdown.Item(name: "mcp__example-server__tool_\($0)", detail: "example-server", tokens: 900 - $0)
        }),
        ContextBreakdown.ItemList(id: "memory", title: "Memory files", items: [
            ContextBreakdown.Item(name: "/Users/me/Documents/Claude/Shuttle/CLAUDE.md", detail: "Project", tokens: 661),
            ContextBreakdown.Item(name: "/Users/me/.claude/CLAUDE.md", detail: "User", tokens: 600),
        ]),
        ContextBreakdown.ItemList(id: "none", title: "Nothing here", items: []),
    ])

    static let full = ContextUsage(usedTokens: 37_554, windowTokens: window, autoCompactTokens: 967_000,
                                   breakdown: breakdown)
    static let totalsOnly = ContextUsage(usedTokens: 118_000, windowTokens: 258_000)

    private static func category(_ id: String, _ name: String, _ tokens: Int,
                                 _ kind: ContextBreakdown.Category.Kind = .used) -> ContextBreakdown.Category {
        ContextBreakdown.Category(id: id, name: name, tokens: tokens, kind: kind)
    }
}

extension NSWindow {
    /// The app has one mouse, and tests of other suites run between a click's two events.
    private static var isClicking = false

    /// A left click in window coordinates; only one that goes through the app reaches its event monitors.
    func click(at point: NSPoint, throughApp: Bool = false) async {
        while Self.isClicking { try? await Task.sleep(for: .milliseconds(5)) }
        Self.isClicking = true
        defer { Self.isClicking = false }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if throughApp { NSApp.sendEvent(event) } else { sendEvent(event) }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }
}

@MainActor
struct ContextMeterTests {
    @Test func chipText() {
        #expect(ContextMeter.chipText(ContextUsage(usedTokens: 38_000, windowTokens: 1_000_000)) == "4%")
        #expect(ContextMeter.chipText(nil) == "Context")
    }

    @Test func levels() {
        #expect(ContextLevel(fraction: 0.699) == .normal)
        #expect(ContextLevel(fraction: 0.70) == .warning)
        #expect(ContextLevel(fraction: 0.899) == .warning)
        #expect(ContextLevel(fraction: 0.90) == .critical)
    }

    @Test func chipKeepsItsWidthBetweenReadings() {
        func width(_ percent: Int) -> CGFloat {
            let usage = ContextUsage(usedTokens: percent, windowTokens: 100)
            return Self.size(ContextMeter(menu: .constant(nil), usage: usage)).width
        }
        #expect(width(11) == width(48))
        #expect(width(1) == width(8))
    }

    @Test func usedRowsLargestFirst() {
        let model = ContextPopoverModel(ContextTestData.full)
        #expect(model.used.map(\.name) == ["System tools", "Messages", "Skills", "System prompt", "Memory files",
                                           "Custom agents"])
        #expect(model.used.map(\.share).prefix(3) == ["1.3%", "1.1%", "1.0%"])
        #expect(model.used.last?.share == "<0.1%")
        #expect(model.unused.map(\.name) == ["Free space", "Autocompact buffer"])
        #expect(model.summary == "37.6K of 1M · 4%")
        #expect(model.compactLine == "Compacts automatically at 967K")
    }

    @Test func swatchesFollowTheAgentsOrderNotTheSize() {
        let model = ContextPopoverModel(ContextTestData.full)
        let swatches = Dictionary(uniqueKeysWithValues: model.used.map { ($0.id, $0.swatch) })
        #expect(swatches == ["system_prompt": 0, "system_tools": 1, "custom_agents": 2, "memory_files": 3,
                             "skills": 4, "messages": 5])
    }

    @Test func swatchesStandOutOnTheMenu() throws {
        func luminance(_ color: NSColor) -> Double {
            let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { value -> Double in
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
        }
        func surface(_ name: NSAppearance.Name) throws -> NSColor {
            var color: NSColor?
            try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                color = NSColor.textBackgroundColor.usingColorSpace(.sRGB)
            }
            return try #require(color)
        }
        let light = luminance(try surface(.aqua))
        let dark = luminance(try surface(.darkAqua))
        for value in ContextSwatch.values {
            #expect((light + 0.05) / (luminance(ContextSwatch.rgb(value.light)) + 0.05) >= 3)
            #expect((luminance(ContextSwatch.rgb(value.dark)) + 0.05) / (dark + 0.05) >= 3)
        }
    }

    @Test func deferredIsSummedApart() {
        let model = ContextPopoverModel(ContextTestData.full)
        #expect(model.deferredTokens == 21_023)
        #expect(!model.used.contains { $0.name.contains("deferred") })
        #expect(!model.unused.contains { $0.name.contains("deferred") })
    }

    @Test func emptyListsAreLeftOut() {
        #expect(ContextPopoverModel(ContextTestData.full).lists.map(\.title) == ["MCP tools", "Memory files"])
    }

    @Test func totalsOnlyHasNoTable() {
        let model = ContextPopoverModel(ContextTestData.totalsOnly)
        #expect(model.summary == "118K of 258K · 46%")
        #expect(model.compactLine == nil)
        #expect(model.used.isEmpty && model.unused.isEmpty && model.lists.isEmpty)
        #expect(model.deferredTokens == nil)
        #expect(Self.size(ContextPopover(usage: ContextTestData.totalsOnly)).height
                < Self.size(ContextPopover(usage: ContextTestData.full)).height)
    }

    @Test func onlyAReadingThatLacksItsBreakdownSaysWhenItComes() {
        let saved = ContextUsage(usedTokens: 215_100, windowTokens: 1_000_000, breakdownNeedsSession: true)
        #expect(ContextPopoverModel(saved).breakdownLine == "The breakdown appears once this session is running.")
        #expect(ContextPopoverModel(ContextTestData.totalsOnly).breakdownLine == nil)
        #expect(ContextPopoverModel(ContextTestData.full).breakdownLine == nil)
    }

    @Test func pathsKeepTheirLastThreeParts() {
        #expect(ContextPopoverModel.shortened("/Users/me/Documents/Claude/Shuttle/CLAUDE.md")
                == "…/Claude/Shuttle/CLAUDE.md")
        #expect(ContextPopoverModel.shortened("/tmp/CLAUDE.md") == "/tmp/CLAUDE.md")
        #expect(ContextPopoverModel.shortened("team/review/a/b") == "team/review/a/b")
    }

    @Test func popoverRenders() {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            for usage in [ContextTestData.full, ContextTestData.totalsOnly, nil] {
                let size = Self.size(ContextPopover(usage: usage), appearance: name)
                #expect(size.width == 320)
                #expect(size.height > 40)
            }
        }
    }

    @Test func anOpenListScrollsBeyondItsLimit() {
        let closed = Self.size(ContextPopover(usage: ContextTestData.full)).height
        let open = Self.size(ContextPopover(usage: ContextTestData.full, openLists: ["mcp"])).height
        #expect(open - closed > 300)
        #expect(open - closed <= 332)
    }

    private static func size(_ view: some View, appearance: NSAppearance.Name = .aqua) -> CGSize {
        let host = NSHostingView(rootView: view.fixedSize())
        host.appearance = NSAppearance(named: appearance)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }
}
