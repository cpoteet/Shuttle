import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#tool-servers
enum ClaudeToolServers {
    /// Measured: its tools, their instructions and its three commands.
    private static let publishingTokens = 7900
    private static let tokensPerNameCharacter = 0.6

    static func list(from payload: JSONValue?, instructionTokens: [String: Int] = [:]) -> [ToolServer] {
        (payload?["mcpServers"]?.arrayValue ?? []).compactMap { server($0, instructionTokens) }
    }

    private static func server(_ entry: JSONValue, _ instructionTokens: [String: Int]) -> ToolServer? {
        guard let id = entry["name"]?.stringValue, id != ClaudeShuttleTools.server else { return nil }
        let isOffInAgent = entry["status"]?.stringValue == "disabled"
        var server = kind(of: id, entry, canSwitch: !isOffInAgent)
        server.state = state(of: entry)
        guard let names = entry["toolNames"]?.arrayValue?.compactMap(\.stringValue), !names.isEmpty else { return server }
        server.toolCount = names.count
        server.estimatedTokens = id == ClaudeServerChoices.publishing ? publishingTokens
            : tokens(ofTools: names, of: id) + (instructionTokens[id] ?? 0)
        return server
    }

    static var publishing: ToolServer {
        ToolServer(id: ClaudeServerChoices.publishing, name: "Artifacts", source: .agent, estimatedTokens: publishingTokens,
                   startsOn: false, staysOnUnchosen: true, icon: .site("claude.ai"))
    }

    private static func kind(of id: String, _ entry: JSONValue, canSwitch: Bool) -> ToolServer {
        if id == ClaudeServerChoices.publishing { return publishing }
        let source: ToolServer.Source = switch entry["source"]?.stringValue {
        case "claudeai": .account
        case "plugin": .plugin
        case "project": .project
        default: .user
        }
        let ownName = switch source {
        case .account: String(id.dropFirst(ClaudeServerChoices.connectorPrefix.count))
        case .plugin: id.split(separator: ":").last.map(String.init) ?? id
        default: id
        }
        let app = entry["app"]?.stringValue
        let titles = (entry["titles"]?.arrayValue ?? []).compactMap(\.stringValue)
        return ToolServer(id: id, name: source == .account ? ownName
                              : ToolServer.shownName(id: ownName, reported: titles, app: app),
                          source: source, startsOn: source != .account, canSwitch: canSwitch,
                          icon: entry["image"]?.stringValue.flatMap(URL.init(string:)).map(ToolServerIcon.image)
                              ?? app.map(ToolServerIcon.app) ?? entry["host"]?.stringValue.flatMap(ToolServerIcon.of))
    }

    private static func state(of entry: JSONValue) -> ToolServer.State {
        switch entry["status"]?.stringValue {
        case "pending": .connecting
        case "needs-auth": .needsSignIn
        case "failed": .failed(entry["error"]?.stringValue)
        case "disabled": .offInAgent
        default: .ready
        }
    }

    /// A new session is told each tool's full name and nothing else of it.
    private static func tokens(ofTools names: [String], of server: String) -> Int {
        let plain = String(server.unicodeScalars.map { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil)
                || "_-".unicodeScalars.contains(scalar) ? Character(scalar) : "_"
        })
        let characters = names.reduce(0) { $0 + "mcp__\(plain)__\($1)".count + 1 }
        return Int((Double(characters) * tokensPerNameCharacter).rounded())
    }
}

extension ToolServerList {
    static func claude(from payload: JSONValue?, connectorsAreOff: Bool) -> ToolServerList {
        var servers = ClaudeToolServers.list(from: payload)
        if !servers.contains(where: { $0.id == ClaudeServerChoices.publishing }) {
            servers.append(ClaudeToolServers.publishing)
        }
        return ToolServerList(servers: servers, accountServersAreOff: connectorsAreOff)
    }
}
