import AppKit
import UniformTypeIdentifiers

public protocol FolderActions {
    func reveal(_ url: URL)
    func copyPath(_ url: URL)
    func openInTerminal(_ url: URL)
    func chooseFolder(prompt: String) async -> URL?
    /// Files and folders, several at once, for "Add files or photos".
    func chooseFiles() async -> [URL]
}

public struct SystemFolderActions: FolderActions {
    public init() {}

    public func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func copyPath(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(FolderMenuItems.absolutePath(url), forType: .string)
    }

    public func openInTerminal(_ url: URL) {
        let app = TerminalApp.url { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    public func chooseFolder(prompt: String) async -> URL? {
        await run(Self.folderPanel(prompt: prompt)).first
    }

    /// As a sheet on `window` that closes when the task is cancelled.
    public func chooseFolder(prompt: String, on window: NSWindow) async -> URL? {
        guard !Task.isCancelled else { return nil }
        let panel = Self.folderPanel(prompt: prompt)
        let response = await Self.untilCancelled {
            await panel.beginSheetModal(for: window)
        } close: {
            panel.cancel(nil)
        }
        return response == .OK ? panel.url : nil
    }

    static func untilCancelled(show: () async -> NSApplication.ModalResponse,
                               close: @escaping @MainActor @Sendable () -> Void) async -> NSApplication.ModalResponse {
        await withTaskCancellationHandler(operation: show) {
            Task { @MainActor in close() }
        }
    }

    private static func folderPanel(prompt: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        return panel
    }

    public func chooseFiles() async -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        return await run(panel)
    }

    private func run(_ panel: NSOpenPanel) async -> [URL] {
        await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.urls : [])
            }
        }
    }
}

public nonisolated enum TerminalApp {
    public static let fallback = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)

    /// The app that opens `.command` files (Terminal's own type, never `public.shell-script`, which editors claim).
    public static func url(handler: (UTType) -> URL?) -> URL {
        guard let type = UTType("com.apple.terminal.shell-script"), let app = handler(type) else { return fallback }
        return app
    }
}
