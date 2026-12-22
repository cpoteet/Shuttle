import AppKit
import ShuttleCore
import ShuttleUI
import SwiftUI

// See docs/notes/implementation-notes.md#settings
struct SettingsRoot: View {
    let workspace: Workspace
    let notifications: NotificationService

    @Environment(\.appearsActive) private var appearsActive
    @State private var notificationsBlocked = false
    @State private var heightLimit = Self.heightLimit(on: .main)
    @State private var host = WindowHost()

    var body: some View {
        FittedHeight(limit: heightLimit) {
            SettingsView(agents: AgentSettings.all(in: workspace), notificationsBlocked: notificationsBlocked,
                         onOpenSystemSettings: notifications.openSystemSettings)
        }
        .navigationTitle("Settings")
        .background(WindowReader { host.window = $0 })
        .task(id: appearsActive) {
            heightLimit = Self.heightLimit(on: host.window?.screen ?? .main)
            workspace.refreshDrift()
            notificationsBlocked = await notifications.areBlocked()
            async let installations: Void = workspace.refreshInstallations()
            if appearsActive { await workspace.refreshDefaultsInEffect() }
            await installations
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { note in
            if host.isWindow(of: note) { host.moveOntoScreen() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { note in
            if host.isWindow(of: note) { heightLimit = Self.heightLimit(on: host.window?.screen) }
        }
    }

    private static func heightLimit(on screen: NSScreen?) -> CGFloat {
        guard let screen else { return 640 }
        return NSWindow.contentRect(forFrameRect: screen.visibleFrame, styleMask: .titled).height
    }
}

private final class WindowHost {
    weak var window: NSWindow?

    func isWindow(of note: Notification) -> Bool {
        window != nil && note.object as? NSWindow === window
    }

    func moveOntoScreen() {
        guard let window, let visible = window.screen?.visibleFrame else { return }
        let fitted = WindowFit.frame(window.frame, in: visible)
        if fitted != window.frame { window.setFrameOrigin(fitted.origin) }
    }
}
