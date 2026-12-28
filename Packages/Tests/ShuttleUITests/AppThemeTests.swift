import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct AppThemeTests {
    @Test func unsetAndUnknownAreSystem() throws {
        let scratch = try ScratchDefaults()
        defer { scratch.remove() }
        #expect(AppTheme.stored(in: scratch.defaults) == .system)
        scratch.defaults.set("sepia", forKey: AppTheme.storageKey)
        #expect(AppTheme.stored(in: scratch.defaults) == .system)
        scratch.defaults.set(3, forKey: AppTheme.storageKey)
        #expect(AppTheme.stored(in: scratch.defaults) == .system)
    }

    @Test(arguments: [("light", AppTheme.light), ("dark", .dark), ("system", .system)])
    func storedValuesAreRead(_ value: String, _ theme: AppTheme) throws {
        let scratch = try ScratchDefaults()
        defer { scratch.remove() }
        scratch.defaults.set(value, forKey: "appearance")
        #expect(AppTheme.stored(in: scratch.defaults) == theme)
    }

    @Test func eachThemeHasItsAppearance() {
        #expect(AppTheme.light.appearanceName == .aqua)
        #expect(AppTheme.dark.appearanceName == .darkAqua)
        #expect(AppTheme.system.appearanceName == nil)
    }

    @Test func titlesInOrder() {
        #expect(AppTheme.allCases.map(\.title) == ["Light", "Dark", "System"])
    }

    @Test(arguments: [nil, NSAppearance.Name.aqua])
    func anOpenMenuTakesItsWindowsOwnAppearance(_ name: NSAppearance.Name?) throws {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = name.flatMap(NSAppearance.init(named:))
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
        window.contentView?.addSubview(anchor)
        let menu = MenuPanelController()
        menu.anchor = anchor
        menu.update(isPresented: true, root: AnyView(Text(verbatim: "Menu")))
        defer { menu.close() }
        let panel = try #require(window.childWindows?.first)
        #expect(panel.appearance?.name == name)
    }
}
