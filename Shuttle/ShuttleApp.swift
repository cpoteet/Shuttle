import AppKit
import ClaudeEngine
import CodexEngine
import ShuttleCore
import ShuttleUI
import SwiftUI

@main
struct ShuttleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settingsPane = SettingsPane.appearance

    init() {
        // See docs/notes/implementation-notes.md#window-restoration-is-off
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        Window(AppIdentity.current.name, id: AppDelegate.mainWindowID) {
            MainWindowRoot(appDelegate: appDelegate)
        }
        .defaultSize(width: 1240, height: 780)
        .defaultLaunchBehavior(.presented)
        .commands { ShuttleCommands(search: appDelegate.search) }

        Settings {
            SettingsRoot(workspace: appDelegate.workspace, notifications: appDelegate.notifications,
                         pane: $settingsPane)
        }
    }
}

private struct MainWindowRoot: View {
    let appDelegate: AppDelegate

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MainWindow(workspace: appDelegate.workspace, notices: appDelegate.notices, intake: appDelegate.intake,
                   drafts: appDelegate.drafts, commands: appDelegate.commands, search: appDelegate.search,
                   pasteFallback: appDelegate.pasteFallback)
            .onAppear {
                appDelegate.openMainWindow = { openWindow(id: AppDelegate.mainWindowID) }
            }
    }
}

private struct ShuttleCommands: Commands {
    let search: SessionSearch

    @FocusedValue(\.sidebarActions) private var sidebar
    @FocusedValue(\.composerActions) private var composer
    @AppStorage(ThreadDensity.storageKey) private var density = ThreadDensity.defaultValue
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(AppIdentity.current.name)") { AboutPanel.show() }
        }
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
        CommandGroup(after: .newItem) {
            Button("Add Files or Photos…") { composer?.addFiles() }
                .keyboardShortcut("u")
                .disabled(composer == nil)
        }
        CommandGroup(before: .textEditing) {
            Button("Search Sessions") {
                if !search.isOpen { openWindow(id: AppDelegate.mainWindowID) }
                search.opened()
            }
            .keyboardShortcut("f")
        }
        CommandGroup(after: .sidebar) {
            Picker("Show Tool Activity", selection: $density) {
                ForEach(ThreadDensity.allCases) { density in
                    Text(density.title).tag(density)
                }
            }
        }
        CommandGroup(replacing: .help) {
            Button("\(AppIdentity.current.name) Help") { openURL(ShuttleLinks.help) }
            Button("Keyboard Shortcuts") { openURL(ShuttleLinks.shortcuts) }
            Button("What’s New") { openURL(ShuttleLinks.whatsNew) }
            Divider()
            Button("Report an Issue…") { openURL(ShuttleLinks.issues) }
        }
    }
}

// See docs/notes/implementation-notes.md#quitting-the-app
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let mainWindowID = "main"
    private static let idleShutdownKey = "ShuttleIdleShutdownSeconds"
    private static let defaultIdleShutdownSeconds = 1200.0

    let workspace: Workspace
    private let drift: DriftRecorder
    let intake: AttachmentIntake
    let drafts: ComposerDrafts
    let commands: CommandRuns
    let search: SessionSearch
    let pasteFallback = ComposerPasteFallback()
    var openMainWindow: (() -> Void)?
    let notifications: NotificationService
    let notices = InAppNotices()
    private lazy var dockBadge = DockBadge(workspace: workspace)
    private let launchDate = Date()

    #if SHUTTLE_PERF
    private let perf: PerfDriver
    #endif

    override init() {
        #if SHUTTLE_PERF
        let storage = PerfDriver.prepareStorage()
        #else
        let setup = SetupFolder.current
        let storage = setup?.storage ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: AppIdentity.current.name, directoryHint: .isDirectory)
        #endif
        drift = DriftRecorder(file: storage.appending(path: "drift.json"))
        #if SHUTTLE_PERF
        workspace = Workspace(engines: [PerfEngine()], storage: storage, drift: drift)
        perf = PerfDriver(workspace: workspace, storage: storage)
        #else
        let codex = setup?.codex(drift: drift) ?? CodexEngine(drift: drift)
        let claude = setup?.claude(drift: drift, appControl: codex.appControl)
            ?? ClaudeEngine(cache: storage, drift: drift, appControl: codex.appControl)
        let engines: [any AgentEngine] = [claude, codex]
        workspace = Workspace(engines: engines, storage: storage,
                              drift: drift, releases: HomebrewReleases(),
                              shuttleReleases: ShuttleReleases(version: Bundle.main.object(
                                  forInfoDictionaryKey: "CFBundleShortVersionString") as? String))
        #endif
        notifications = NotificationService(workspace: workspace)
        search = SessionSearch(workspace: workspace, file: storage.appending(path: "search.sqlite"))
        intake = AttachmentIntake(store: storage.appending(path: "Attachments", directoryHint: .isDirectory))
        drafts = ComposerDrafts(file: storage.appending(path: "drafts.json"), intake: intake) { [workspace] in
            workspace.startPlace(ofSession: $0)
        }
        commands = CommandRuns(logs: storage.appending(path: "Command Output", directoryHint: .isDirectory))
        super.init()
        workspace.onDeleted = { [drafts, commands] in
            drafts.discard($0.sessionID)
            commands.discard(session: $0.sessionID)
        }
        workspace.onMoved = { [drafts] in drafts.move(from: $0.sessionID, to: $1.sessionID) }
        workspace.startWatchingHistory()
        workspace.beginLaunch()
        Task { await workspace.refreshCatalogs() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppTheme.stored(in: .standard).apply()
        #if !SHUTTLE_PERF
        notifications.install()
        notifications.onOpen = { [weak self] ref in self?.open(ref) }
        workspace.onNotice = { [weak self] event in self?.announce(event) }
        #endif
        followMainWindow()
        dockBadge.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        intake.removeStoredFiles(olderThan: launchDate, keeping: drafts.filesInUse)
        let configured = UserDefaults.standard.double(forKey: Self.idleShutdownKey)
        let seconds = configured > 0 ? configured : Self.defaultIdleShutdownSeconds
        workspace.startIdleShutdown(after: .seconds(seconds), checkEvery: .seconds(60))
        #if SHUTTLE_PERF
        perf.start()
        #endif
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await workspace.appBecameActive() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // See docs/notes/implementation-notes.md#main-window
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let showsMainWindow = sender.windows.contains {
            $0.identifier?.rawValue == Self.mainWindowID && $0.isVisible
        }
        guard !showsMainWindow, let openMainWindow else { return true }
        openMainWindow()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = workspace.runningWorkCount + commands.runningCount
        guard let question = QuitQuestion(running: running, scheduled: workspace.scheduledRunCount) else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.detail
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        drafts.saveNow()
        notifications.withdrawWaits()
        workspace.stopIdleShutdown()
        workspace.stopWatchingHistory()
        workspace.terminateAllNow()
        commands.terminateAllNow()
        drift.flush()
    }

    private func announce(_ event: SessionNoticeEvent) {
        notifications.post(event)
        notices.show(event, status: workspace.status(of: event.ref), viewed: workspace.viewed,
                     isInFront: workspace.isInFront, choices: NoticeStorage.choices(in: .standard))
    }

    // See docs/notes/implementation-notes.md#session-status
    private func followMainWindow() {
        let names = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification]
        for name in names {
            NotificationCenter.default.addObserver(self, selector: #selector(windowsChanged), name: name, object: nil)
        }
    }

    /// In the next turn of the main loop, since a closing window still counts as visible.
    @objc private func windowsChanged(_ notification: Notification) {
        Task { workspace.isInFront = NSApp.isActive && showsMainWindow }
    }

    private var showsMainWindow: Bool {
        NSApp.windows.contains {
            $0.identifier?.rawValue == Self.mainWindowID && $0.isVisible && !$0.isMiniaturized
        }
    }

    private func open(_ ref: SessionRef) {
        NSApp.activate()
        openMainWindow?()
        workspace.selectNotified(ref)
    }
}
