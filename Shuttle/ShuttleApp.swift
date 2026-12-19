import AppKit
import ShuttleCore
import SwiftUI

@main
struct ShuttleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // See docs/notes/implementation-notes.md#window-restoration-is-off
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

// See docs/notes/implementation-notes.md#quitting-the-app
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        LiveControllers.shared.terminateAllNow()
    }
}

/// Held strongly until `close()` returns, so a closing controller stays reachable at quit.
@MainActor
final class LiveControllers {
    static let shared = LiveControllers()

    private var controllers: [ObjectIdentifier: SessionController] = [:]

    func add(_ controller: SessionController) {
        controllers[ObjectIdentifier(controller)] = controller
    }

    func remove(_ controller: SessionController) {
        controllers[ObjectIdentifier(controller)] = nil
    }

    func terminateAllNow() {
        for controller in controllers.values { controller.terminateNow() }
    }
}
