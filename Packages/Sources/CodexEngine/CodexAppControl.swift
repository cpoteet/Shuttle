import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#mac-apps-for-claude
/// The ChatGPT app's computer use, for a session of another agent.
struct CodexAppControl: AppControl {
    static let plugin = "unified-computer-use"

    private let codexHome: URL
    private let isInstalled: @Sendable () async -> Bool
    private let connect: @Sendable () async throws -> CodexConnection

    init(codexHome: URL, isInstalled: @escaping @Sendable () async -> Bool,
         connect: @escaping @Sendable () async throws -> CodexConnection) {
        self.codexHome = codexHome
        self.isInstalled = isInstalled
        self.connect = connect
    }

    let usage = """
        `code` is JavaScript. The first call is only `var app = await cua.getApp("Calculator");`, with the app's name. \
        Its answer holds the manual and what the app shows: follow the manual from then on, also in what to confirm \
        with the user first. `await app.getScreenshot()` returns a picture to you, and the user sees it in that step; the \
        code can't save files. Variables last until your reply ends; in the next one, start with getApp again.
        """

    func state() async -> AppControlState {
        guard await isInstalled() else { return .missing("Needs Codex") }
        return hasPlugin ? .ready : .missing("Needs the ChatGPT app")
    }

    func makeSession() -> any AppControlSession { CodexAppControlSession(connect: connect) }

    private var hasPlugin: Bool {
        let versions = codexHome.appending(path: "plugins/cache/openai-bundled/\(Self.plugin)", directoryHint: .isDirectory)
        let files = FileManager.default
        return (try? files.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil))?.contains { version in
            guard let data = try? Data(contentsOf: version.appending(path: ".mcp.json")),
                  let config = try? JSONValue(parsing: data),
                  let command = config["mcpServers"]?[CodexAppControlSession.server]?["command"]?.stringValue
            else { return false }
            return files.isExecutableFile(atPath: command)
        } ?? false
    }
}
