import Foundation

// See docs/notes/implementation-notes.md#tool-servers
/// The line in the user's shell profile that keeps connectors out of `claude` in Terminal.
struct ClaudeTerminalSetting: Sendable {
    static let line = "export ENABLE_CLAUDEAI_MCP_SERVERS=false"

    let home: URL
    var shell = Self.loginShell

    private var profile: URL { home.appending(path: ".zshrc") }

    /// nil when zsh isn't the login shell or reads its files from another folder.
    func startupFile() -> URL? {
        let first = (try? Data(contentsOf: home.appending(path: ".zshenv"))).map { String(decoding: $0, as: UTF8.self) }
        guard shell.hasSuffix("/zsh"), first?.contains("ZDOTDIR") != true else { return nil }
        return profile
    }

    /// Adds the line at the end, unless it is there, and touches nothing else.
    func keepConnectorsOut() throws {
        guard FileManager.default.fileExists(atPath: profile.path) else {
            return try Data((Self.line + "\n").utf8).write(to: profile)
        }
        let text = String(decoding: try Data(contentsOf: profile), as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !lines.contains(Self.line) else { return }
        let file = try FileHandle(forWritingTo: profile)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data(((text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + Self.line + "\n").utf8))
    }

    private static var loginShell: String {
        getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) } ?? ""
    }
}
