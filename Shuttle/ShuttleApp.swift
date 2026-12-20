import AppKit
import ClaudeEngine
import ShuttleCore
import ShuttleUI
import SwiftUI

@main
struct ShuttleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // See docs/notes/implementation-notes.md#window-restoration-is-off
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        Window("Shuttle", id: AppDelegate.mainWindowID) {
            MainWindowRoot(appDelegate: appDelegate)
        }
        .defaultSize(width: 1240, height: 780)
        .defaultLaunchBehavior(.presented)
        .commands { ShuttleCommands() }
    }
}

private struct MainWindowRoot: View {
    let appDelegate: AppDelegate

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MainWindow(workspace: appDelegate.workspace, engine: appDelegate.engine)
            .onAppear {
                appDelegate.openMainWindow = { openWindow(id: AppDelegate.mainWindowID) }
            }
    }
}

private struct ShuttleCommands: Commands {
    @FocusedValue(\.sidebarActions) private var sidebar
    @AppStorage(ThreadDensity.storageKey) private var density = ThreadDensity.defaultValue
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session") {
                if let sidebar {
                    sidebar.newSession()
                } else {
                    openWindow(id: AppDelegate.mainWindowID)
                }
            }
            .keyboardShortcut("n")
        }
        CommandGroup(before: .textEditing) {
            Button("Search Sessions") { sidebar?.focusSearch() }
                .keyboardShortcut("f")
                .disabled(sidebar == nil)
        }
        CommandGroup(after: .sidebar) {
            Picker("Show Tool Activity", selection: $density) {
                ForEach(ThreadDensity.allCases) { density in
                    Text(density.title).tag(density)
                }
            }
        }
    }
}

// See docs/notes/implementation-notes.md#quitting-the-app
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let mainWindowID = "main"

    let engine: EngineDescriptor
    let workspace: Workspace
    var openMainWindow: (() -> Void)?

    override init() {
        let claude = ClaudeEngine()
        engine = claude.descriptor
        let storage = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Shuttle", directoryHint: .isDirectory)
        workspace = Workspace(engines: [claude], storage: storage)
        super.init()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // See docs/notes/implementation-notes.md#main-window
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag, let openMainWindow else { return true }
        openMainWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        workspace.terminateAllNow()
    }
}
