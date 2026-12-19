import AppKit
import ShuttleCore
import SwiftUI

@main
struct ShuttleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Sessions aren't restorable yet. A saved window from an older build otherwise
        // fails to restore and leaves the app with no window at launch. A scene id plus
        // `.defaultLaunchBehavior(.presented)` did not prevent that, so this stays app-wide.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// Stops every session's CLI when the app quits. Closing a window closes its session, but
/// a quit does not wait for that, and a CLI left running (with any command it started)
/// would outlive the app. Only a normal quit runs this: a force quit, a kill signal sent
/// to the app, or a crash still leaves the CLI running.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        LiveControllers.shared.terminateAllNow()
    }
}

/// Every controller whose session may still have a process: added when it is created,
/// removed once its `close()` has returned. Held strongly, so a controller whose window
/// has closed stays reachable while its close is still waiting for the CLI to exit.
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

    /// Asks every session's process to stop now, without waiting.
    func terminateAllNow() {
        for controller in controllers.values { controller.terminateNow() }
    }
}
