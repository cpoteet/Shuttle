import AppKit
import ShuttleCore
import ShuttleUI
import SwiftUI

// See docs/notes/implementation-notes.md#settings
struct SettingsRoot: View {
    let workspace: Workspace
    let notifications: NotificationService
    @Binding var pane: SettingsPane

    @Environment(\.appearsActive) private var appearsActive
    @AppStorage(AppTheme.storageKey) private var theme = AppTheme.defaultValue
    @State private var notificationsBlocked = false
    @State private var height = Self.height(on: .main)
    @State private var host = WindowHost()

    private static let titleHeight = NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height

    var body: some View {
        SettingsView(agents: AgentSettings.all(in: workspace), toolServers: AgentToolServers.all(in: workspace),
                     notificationsBlocked: notificationsBlocked,
                     onOpenSystemSettings: notifications.openSystemSettings, pane: $pane)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
            .frame(width: SettingsView.size.width, height: height - Self.titleHeight)
            .navigationTitle("Settings")
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .background(WindowReader(onWindow: prepare))
            .onChange(of: theme) { theme.apply() }
            .task(id: appearsActive) {
                height = Self.height(on: host.window?.screen ?? .main)
                workspace.refreshDrift()
                notificationsBlocked = await notifications.areBlocked()
                async let installations: Void = workspace.refreshInstallations()
                if appearsActive { await workspace.refreshDefaultsInEffect() }
                await installations
            }
            .task(id: pane) {
                guard pane == .toolServers else { return }
                await withTaskGroup { group in
                    for engine in workspace.engineDescriptors {
                        group.addTask { await workspace.refreshToolServers(of: engine.id, in: nil) }
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { note in
                if let window = host.window, note.object as? NSWindow === window {
                    height = Self.height(on: window.screen)
                }
            }
    }

    private func prepare(_ window: NSWindow) {
        host.window = window
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
    }

    private static func height(on screen: NSScreen?) -> CGFloat {
        min(SettingsView.size.height, screen?.visibleFrame.height ?? .infinity)
    }
}

private final class WindowHost {
    weak var window: NSWindow?
}
