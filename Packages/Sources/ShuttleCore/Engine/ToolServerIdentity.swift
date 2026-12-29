import Foundation

// See docs/notes/implementation-notes.md#tool-servers
/// Where a server's picture comes from. Kept in memory only: a site can say whose server it is.
public enum ToolServerIcon: Sendable, Equatable {
    /// The server names it itself.
    case image(URL)
    /// The site whose own icon stands for the server.
    case site(String)
    /// The Mac app that brings it.
    case app(path: String)

    private static let serviceLabels: Set<Substring> = ["api", "mcp", "public-api", "www"]

    /// nil for a host only this Mac or its network knows.
    package static func of(host: String) -> ToolServerIcon? {
        let host = host.lowercased()
        guard isPublic(host) else { return nil }
        var labels = host.split(separator: ".")
        while labels.count > 2, serviceLabels.contains(labels[0]) { labels.removeFirst() }
        return .site(labels.joined(separator: "."))
    }

    /// False for a host only this Mac or its network knows, and for a bare address.
    package static func isPublic(_ host: String) -> Bool {
        let labels = host.lowercased().split(separator: ".")
        return labels.count > 1 && labels.last?.contains(where: \.isLetter) == true && !host.contains(":")
            && !["local", "internal", "localhost", "lan"].contains(labels.last)
    }

    package static func app(inCommand command: String) -> String? {
        guard command.hasPrefix("/"), let end = command.range(of: ".app/") else { return nil }
        return String(command[..<end.lowerBound]) + ".app"
    }
}

extension ToolServer {
    private static let words = [
        "ai": "AI", "api": "API", "aws": "AWS", "cli": "CLI", "css": "CSS", "db": "DB", "github": "GitHub",
        "gitlab": "GitLab", "html": "HTML", "http": "HTTP", "id": "ID", "ios": "iOS", "json": "JSON", "macos": "macOS",
        "mcp": "MCP", "pdf": "PDF", "repl": "REPL", "sdk": "SDK", "sql": "SQL", "ui": "UI",
        "url": "URL", "vm": "VM",
        "openai": "OpenAI",
    ]

    /// `reported`: what the server calls itself, the best first. `app`: the path of the app that brings it.
    package static func shownName(id: String, reported: [String], app: String?) -> String {
        if let uuid = id.firstRange(of: /[-_][0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$/), uuid.lowerBound > id.startIndex {
            let base = shownName(id: String(id[..<uuid.lowerBound]), reported: reported, app: app)
            return "\(base) (\(id[uuid].dropFirst().prefix(8)))"
        }
        let appName = app.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        if let same = ([appName].compactMap { $0 } + reported).first(where: { letters($0) == letters(id) && isProper($0) }) {
            return same
        }
        let isTechnical = id.contains { "-_".contains($0) } && !id.contains(where: \.isUppercase)
        if isTechnical, let title = reported.first(where: { isProper($0) && $0.contains(" ") }) { return title }
        return tidied(id)
    }

    private static func letters(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func isProper(_ name: String) -> Bool { name.contains(where: \.isUppercase) }

    /// `openaiDeveloperDocs` and `node_repl` as words.
    package static func tidied(_ id: String) -> String {
        let spaced = id.replacing(/([a-z0-9])([A-Z])/) { "\($0.output.1) \($0.output.2)" }
        let parts = spaced.split { "-_ ".contains($0) }.map { word in
            words[word.lowercased()] ?? word.prefix(1).uppercased() + word.dropFirst()
        }
        return parts.isEmpty ? id : parts.joined(separator: " ")
    }
}
