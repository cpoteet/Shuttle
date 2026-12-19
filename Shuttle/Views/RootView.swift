import AppKit
import ClaudeEngine
import ShuttleCore
import SwiftUI

/// Folder choice, then the plain dev session window. Later plans replace this.
struct RootView: View {
    /// The permission mode every dev session opens with.
    static let devPermissionMode = "auto"

    @State private var host = DevSessionHost()

    var body: some View {
        content
            .frame(minWidth: 800, minHeight: 500)
            .navigationTitle(title)
            .background(HostingWindowReader { host.attach(to: $0) })
    }

    @ViewBuilder
    private var content: some View {
        switch host.phase {
        case .choosing:
            Button("Choose folder…", action: chooseFolder)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .checking:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .missing(let cliName):
            Text("Claude Code isn't installed (looked for `\(cliName)`).")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .session(_, let controller):
            HSplitView {
                DevThreadView(controller: controller)
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                DevActivityView(model: controller.model)
            }
        }
    }

    private var title: String {
        switch host.phase {
        case .checking(let folder), .session(let folder, _): folder.lastPathComponent
        case .choosing, .missing: "Shuttle"
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        host.open(folder, permissionMode: Self.devPermissionMode)
    }
}

/// One window's session: the phase it shows, the folder's one controller, and the close
/// that runs exactly once when that window closes.
@Observable
final class DevSessionHost {
    enum Phase {
        case choosing
        case checking(URL)
        case missing(cliName: String)
        case session(URL, SessionController)
    }

    private(set) var phase: Phase = .choosing

    /// Checking for the CLI, then creating and starting the controller.
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// The window has closed. Final: nothing opens after it.
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var closeObserver: (any NSObjectProtocol)?

    func open(_ folder: URL, permissionMode: String) {
        guard !isClosed, case .choosing = phase else { return }
        phase = .checking(folder)
        opening = Task { [weak self] in
            let engine = ClaudeEngine()
            let availability = await engine.availability()
            // The window closed while the CLI was being looked for: start nothing.
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            switch availability {
            case .missing(let cliName):
                self.phase = .missing(cliName: cliName)
            case .installed:
                let request = SessionRequest(folder: folder, permissionMode: permissionMode)
                let controller = SessionController(engine: engine, request: request)
                LiveControllers.shared.add(controller)
                self.phase = .session(folder, controller)
                await controller.start()
            }
        }
    }

    /// Watches `window` for its close. Only that window's close counts; a view that
    /// moves to another window follows it. A nil window (the view left its window for a
    /// moment) keeps the current one.
    func attach(to window: NSWindow?) {
        guard let window, window !== self.window, !isClosed else { return }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        self.window = window
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowWillClose() }
        }
    }

    /// Runs once: stops a pending open and closes the controller.
    private func windowWillClose() {
        guard !isClosed else { return }
        isClosed = true
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        opening?.cancel()
        if case .session(_, let controller) = phase {
            Task {
                await controller.close()
                LiveControllers.shared.remove(controller)
            }
        }
    }
}

/// Reports the `NSWindow` that hosts it, whenever that changes.
private struct HostingWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowReportingView {
        WindowReportingView(onWindow: onWindow)
    }

    func updateNSView(_ view: WindowReportingView, context: Context) {
        view.onWindow = onWindow
    }
}

private final class WindowReportingView: NSView {
    var onWindow: (NSWindow?) -> Void

    init(onWindow: @escaping (NSWindow?) -> Void) {
        self.onWindow = onWindow
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow(window)
    }
}
