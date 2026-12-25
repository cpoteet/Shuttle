import AppKit
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct FullScreenTitleTests {
    /// The title bar as macOS builds it in full screen: a background for each column, the bar, and what lies over it.
    @MainActor private final class TitleBar {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1_000, height: 52))
        let main = NSView(frame: NSRect(x: 256, y: 0, width: 744, height: 52))
        let sidebar = NSView(frame: NSRect(x: 0, y: 0, width: 256, height: 52))
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 1_000, height: 52))
        let decoration = NSView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 52), styleMask: [.borderless],
                              backing: .buffered, defer: false)

        init(_ appearance: NSAppearance.Name = .aqua) {
            window.isReleasedWhenClosed = false
            window.colorSpace = .sRGB
            window.appearance = NSAppearance(named: appearance)
            window.contentView = container
            for view in [main, sidebar, bar, decoration] { container.addSubview(view) }
        }

        func color(atX x: Int) throws -> [Int] {
            let backdrop = try #require(container.subviews.first { $0 is TitleBackdrop })
            let bitmap = try #require(backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds))
            backdrop.cacheDisplay(in: backdrop.bounds, to: bitmap)
            let scale = bitmap.pixelsWide / Int(backdrop.bounds.width)
            var pixel = [0, 0, 0, 0]
            bitmap.getPixel(&pixel, atX: x * scale, y: 26 * scale)
            return Array(pixel.prefix(3))
        }
    }

    private static func isClose(_ pixel: [Int], _ wanted: Color, in appearance: NSAppearance.Name) -> Bool {
        var expected = NSColor.clear
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            expected = NSColor(wanted).usingColorSpace(.sRGB)!
        }
        let parts = [expected.redComponent, expected.greenComponent, expected.blueComponent]
        return zip(pixel, parts).allSatisfy { abs(CGFloat($0) - $1 * 255) < 3 }
    }

    @Test func theWindowsOwnColorsShowBehindTheBar() {
        let title = FullScreenTitle()
        let bar = TitleBar()
        title.cover(behind: bar.bar, isLowered: false, isActive: true)
        #expect(bar.main.isHidden && bar.sidebar.isHidden)
        #expect(!bar.bar.isHidden && !bar.decoration.isHidden)
        #expect(bar.container.subviews.allSatisfy { !($0 is TitleBackdrop) || $0.isHidden })
    }

    /// With the menu bar down, the bar lies over the sidebar's rows and the thread.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [true, false])
    func aLoweredBarCoversWhatIsUnderIt(appearance: NSAppearance.Name, isActive: Bool) throws {
        let title = FullScreenTitle()
        title.panel(UUID(), is: 312)
        let bar = TitleBar(appearance)
        title.cover(behind: bar.bar, isLowered: true, isActive: isActive)
        let views = bar.container.subviews
        let backdrop = try #require(views.firstIndex { $0 is TitleBackdrop })
        #expect(backdrop < views.firstIndex(of: bar.bar)! && !views[backdrop].isHidden)
        #expect(views[backdrop].frame == bar.container.bounds)
        let panel = isActive ? ActivityPalette.panel : ActivityPalette.panelInactive
        #expect(Self.isClose(try bar.color(atX: 100), panel, in: appearance))
        #expect(Self.isClose(try bar.color(atX: 400), ActivityPalette.window, in: appearance))
        #expect(Self.isClose(try bar.color(atX: 900), panel, in: appearance))
    }

    @Test func aHiddenSidebarLeavesNoColumn() throws {
        let title = FullScreenTitle()
        let bar = TitleBar()
        bar.sidebar.removeFromSuperview()
        bar.main.frame = bar.container.bounds
        title.cover(behind: bar.bar, isLowered: true, isActive: true)
        #expect(Self.isClose(try bar.color(atX: 100), ActivityPalette.window, in: .aqua))
    }

    @Test func leavingFullScreenGivesTheBarBack() {
        let title = FullScreenTitle()
        let bar = TitleBar()
        let alreadyHidden = NSView()
        alreadyHidden.isHidden = true
        bar.container.addSubview(alreadyHidden, positioned: .below, relativeTo: bar.bar)
        title.cover(behind: bar.bar, isLowered: true, isActive: true)
        title.cover(behind: bar.bar, isLowered: false, isActive: true)
        title.uncover()
        #expect(!bar.main.isHidden && !bar.sidebar.isHidden && alreadyHidden.isHidden)
        #expect(!bar.container.subviews.contains { $0 is TitleBackdrop })
    }

    /// Another session's panel may come before the old one is gone.
    @Test func onlyTheLastPanelCounts() {
        let title = FullScreenTitle()
        let (old, new) = (UUID(), UUID())
        title.panel(old, is: 312)
        title.panel(new, is: 480)
        title.panel(old, is: nil)
        #expect(title.panelWidth == 480)
        title.panel(new, is: nil)
        #expect(title.panelWidth == 0)
    }

    @Test func aPanelSaysHowWideItIs() async throws {
        let title = FullScreenTitle()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 312, height: 200), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: AnyView(PanelBackground().frame(width: 312)
            .environment(\.fullScreenTitle, title)))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for _ in 0..<100 where title.panelWidth == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(title.panelWidth == 312)
        host.rootView = AnyView(EmptyView())
        for _ in 0..<100 where title.panelWidth != 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(title.panelWidth == 0)
    }
}
