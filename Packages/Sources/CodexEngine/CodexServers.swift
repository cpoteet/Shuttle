import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#tool-servers
enum CodexServers {
    static let apps = "codex_apps"

    /// What Shuttle keeps of a server's config, which also holds commands, addresses and keys.
    struct Configured: Sendable, Equatable {
        var isOn = true
        var icon: ToolServerIcon?
    }

    /// `config`: the servers of `config/read`; nil when it couldn't be read. Any other name, or a plugin's, would make
    /// Codex refuse the thread.
    static func config(for choices: ToolServerChoices?, config: [String: Configured]?) -> JSONValue {
        guard let choices, let config, var fields = CodexLiveSession.threadConfig.objectValue else {
            return CodexLiveSession.threadConfig
        }
        let chosen = config.keys.reduce(into: [String: JSONValue]()) { chosen, name in
            chosen[name] = choices[name].map { ["enabled": .bool($0)] }
        }
        if !chosen.isEmpty { fields["mcp_servers"] = .object(chosen) }
        if let on = choices[apps] { fields["features.apps"] = .bool(on) }
        return .object(fields)
    }

    /// `home`: the names in the config outside any project.
    static func list(status: [JSONValue], config: [String: Configured], home: Set<String>,
                     states: [String: ToolServer.State]) -> [ToolServer] {
        let entries = Dictionary(status.compactMap { entry in entry["name"]?.stringValue.map { ($0, entry) } }) { $1 }
        return Set(entries.keys).union(config.keys).sorted().compactMap { name in
            let entry = entries[name]
            let tools = entry?["tools"]?.objectValue?.count ?? 0
            let isPlugins = config[name] == nil && name != apps
            if isPlugins, tools == 0, states[name] == nil { return nil }
            let icon = config[name]?.icon
            let titles = [entry?["serverInfo"]?["title"]?.stringValue, entry?["serverInfo"]?["name"]?.stringValue]
                .compactMap { $0 }
            var server = if name == apps {
                ToolServer(id: name, name: "ChatGPT apps", source: .account, startsOn: true, icon: .site("chatgpt.com"))
            } else if isPlugins {
                ToolServer(id: name, name: ToolServer.shownName(id: name, reported: titles, app: nil), source: .plugin,
                           startsOn: true, canSwitch: false)
            } else {
                ToolServer(id: name, name: ToolServer.shownName(id: name, reported: titles, app: icon?.appPath),
                           source: home.contains(name) ? .user : .project, startsOn: config[name]?.isOn ?? true, icon: icon)
            }
            server.toolCount = tools > 0 ? tools : nil
            server.state = states[name] ?? (entry?["authStatus"] == "notLoggedIn" ? .needsSignIn : .ready)
            return server
        }
    }

    static func configured(in reply: JSONValue?) -> [String: Configured]? {
        guard let config = reply?["config"] else { return nil }
        return config["mcp_servers"]?.objectValue?.mapValues { server in
            let app = server["command"]?.stringValue.flatMap(ToolServerIcon.app(inCommand:))
            let host = server["url"]?.stringValue.flatMap { URL(string: $0)?.host() }
            return Configured(isOn: server["enabled"]?.boolValue ?? true,
                              icon: app.map(ToolServerIcon.app) ?? host.flatMap(ToolServerIcon.of))
        } ?? [:]
    }

    static func status(of threadID: String?, through connection: CodexConnection) async throws -> [JSONValue] {
        var params: [String: JSONValue] = ["limit": 100, "detail": "toolsAndAuthOnly"]
        params["threadId"] = threadID.map(JSONValue.string)
        return try await connection.pages("mcpServerStatus/list", params).flatMap(CodexModes.listEntries)
    }
}

private extension ToolServerIcon {
    var appPath: String? {
        if case .app(let path) = self { path } else { nil }
    }
}
