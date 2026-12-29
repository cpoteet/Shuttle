import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite(.serialized)
struct SidebarFooterTests {
    private static let updates = [
        CLIUpdate(id: EngineID(rawValue: "one"), text: "Claude Code 2.1.357 is available", command: "one"),
        CLIUpdate(id: EngineID(rawValue: "two"), text: "Codex 0.180.0 is available", command: "two"),
    ]
    private static let release = ShuttleRelease(installed: CLIVersion(2026, 12, 1), latest: CLIVersion(2026, 12, 3))
    private static let advisory = "Agent One 2.1.270 stops working on January 15. Update it with its own updater."

    @MainActor private final class Frames {
        var top = CGRect.zero
        var foot = CGRect.zero
    }

    private static func frames(updates: [CLIUpdate], advisories: [String], height: CGFloat) async -> (Frames, CGFloat) {
        _ = NSApplication.shared
        let frames = Frames()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1294, height: height),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NavigationSplitView {
            VStack(spacing: 0) {
                Text("New session").frame(height: 34)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.top = $0 }
                List { Text("Project") }.listStyle(.sidebar)
                SidebarFooter(release: updates.isEmpty ? nil : release, updates: updates, advisories: advisories,
                              onAddProject: {}, onSettings: {})
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.foot = $0 }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 256, max: 400)
        } detail: { Text("Thread") }.frame(minWidth: 900, minHeight: 520))
        window.orderFront(nil)
        for _ in 0..<20 {
            window.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
        let shown = window.contentView?.bounds.height ?? 0
        window.close()
        return (frames, shown)
    }

    // See docs/notes/implementation-notes.md#main-window
    @Test(arguments: [520, 703] as [CGFloat])
    func theSidebarFitsTheWindowWithEveryNotice(height: CGFloat) async {
        let (plain, _) = await Self.frames(updates: [], advisories: [], height: height)
        let warnings = [Self.advisory, Self.advisory]
        for (updates, advisories) in [(Self.updates, []), ([], warnings), (Self.updates, warnings)] {
            let (frames, shown) = await Self.frames(updates: updates, advisories: advisories, height: height)
            #expect(frames.top == plain.top)
            #expect(frames.foot.height > plain.foot.height && frames.foot.maxY <= shown + 0.5)
        }
    }

    @Test func aNarrowMeasureStaysShort() {
        let height = NSHostingController(rootView: SidebarFooter(release: Self.release, updates: Self.updates,
                                                                 advisories: [], onAddProject: {}, onSettings: {}))
            .sizeThatFits(in: CGSize(width: 1, height: 1)).height
        #expect(height > 0 && height < 250)
    }
}
