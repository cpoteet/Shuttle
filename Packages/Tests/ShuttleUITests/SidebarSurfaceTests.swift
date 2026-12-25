import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite(.serialized)
struct SidebarSurfaceTests {
    /// No folder and one project with two sessions, the first of them selected.
    @MainActor private final class Sidebar {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        let workspace: Workspace
        let project: Project
        let scratch: ScratchDefaults
        let host: NSView
        let window: NSWindow

        init(_ appearance: NSAppearance.Name = .aqua) throws {
            workspace = Workspace(engines: [], storage: storage)
            project = workspace.addProject(storage.appendingPathComponent("one"))
            scratch = try ScratchDefaults()
            host = NSHostingView(rootView: SidebarView(workspace: workspace).defaultAppStorage(scratch.defaults)
                .frame(width: 256, height: 600))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 256, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.colorSpace = .sRGB
            window.contentView = host
            window.orderFront(nil)
            addSession()
            addSession()
        }

        func addSession() {
            workspace.selection = workspace.newSession(in: project.id, engine: EngineID(rawValue: "one"))
        }

        var table: NSTableView? { Self.table(in: host) }

        private static func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }

        /// Just right of the middle, where a short title and its time leave the row empty.
        func color(ofRow index: Int) throws -> [Int] {
            let table = try #require(table)
            let row = table.convert(table.rect(ofRow: index), to: host)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let y = host.isFlipped ? row.midY : host.bounds.height - row.midY
            var pixel = [0, 0, 0, 0]
            bitmap.getPixel(&pixel, atX: Int(170 * scale), y: Int(y * scale))
            return pixel
        }

        func close() {
            window.orderOut(nil)
            scratch.remove()
            workspace.terminateAllNow()
            try? FileManager.default.removeItem(at: storage)
        }
    }

    private func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func theListDrawsNoHighlightOfItsOwn() async throws {
        let sidebar = try Sidebar()
        defer { sidebar.close() }
        func isPlain() -> Bool { sidebar.table?.selectionHighlightStyle == NSTableView.SelectionHighlightStyle.none }
        // No folder: header. One: header and its two sessions.
        await until { sidebar.table?.numberOfRows == 4 && isPlain() }
        #expect(isPlain())

        sidebar.addSession()
        await until { sidebar.table?.numberOfRows == 5 }
        #expect(isPlain())

        let field = try #require(Self.searchField(in: sidebar.host))
        for search in ["nothing has this title", ""] {
            field.stringValue = search
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification,
                                                               object: field))
            await until { (sidebar.table?.numberOfRows == 1) == !search.isEmpty }
            try await Task.sleep(for: .milliseconds(100))
            #expect(isPlain(), "searching for \"\(search)\"")
        }
    }

    @Test(arguments: [(NSAppearance.Name.aqua, 0xF9DFA3), (.darkAqua, 0x54461F)])
    func theSelectedRowIsGold(_ appearance: NSAppearance.Name, _ gold: Int) async throws {
        let sidebar = try Sidebar(appearance)
        defer { sidebar.close() }
        await until { sidebar.table?.numberOfRows == 4 && sidebar.table?.selectedRow == 2 }
        try await Task.sleep(for: .milliseconds(400))
        let selected = try sidebar.color(ofRow: 2)
        let above = try sidebar.color(ofRow: 1)
        #expect(Self.isNear(selected, gold), "\(selected)")
        #expect(!Self.isNear(above, gold), "\(above)")
    }

    private static func isNear(_ pixel: [Int], _ hex: Int) -> Bool {
        zip(pixel, [(hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF, 0xFF]).allSatisfy { abs($0 - $1) <= 2 }
    }

    private static func searchField(in view: NSView) -> NSSearchField? {
        (view as? NSSearchField) ?? view.subviews.lazy.compactMap { searchField(in: $0) }.first
    }
}
