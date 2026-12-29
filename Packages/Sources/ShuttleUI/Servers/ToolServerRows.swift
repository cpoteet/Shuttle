import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#tool-servers
nonisolated struct ToolServerRow: Identifiable, Equatable {
    let server: ToolServer
    let isOn: Bool
    /// What is the matter with it, or what it waits for.
    let status: String?
    /// A failure's reason.
    let help: String?
    /// It needs a sign-in, which may be under way or have failed.
    var needsSignIn = false
    var signIn: ServerSignIn?
    /// Tells it from another server of the same name.
    var kind: String?

    var id: String { server.id }

    /// For a row with room for a second line.
    var detail: String {
        if case .failed(let reason?) = signIn { return "Sign-in failed: \(reason)" }
        if let status { return status }
        guard let count = server.toolCount else { return "Not running" }
        let tools = count == 1 ? "1 tool" : "\(ToolServerRows.number(count)) tools"
        if !server.canSwitch { return tools + ", always on with its plugin" }
        return ([tools] + [server.estimatedTokens.map(ToolServerRows.tokens)].compactMap { $0 }).joined(separator: ", ")
    }
}

nonisolated struct ToolServerRows: Equatable {
    /// What a changed server waits for before the session opens again.
    enum Waiting { case reply, work }

    /// By name.
    let rows: [ToolServerRow]

    /// `live`: what the running process has; nil without one.
    init(list: ToolServerList?, live: [ToolServer]? = nil, choices: ToolServerChoices?, waiting: Waiting? = nil,
         signIns: [String: ServerSignIn] = [:], agentName: String) {
        let listed = list?.servers ?? []
        let known = Set(listed.map(\.id))
        let running = Dictionary((live ?? []).map { ($0.id, $0) }) { $1 }
        let hasSettled = live.map { !$0.contains { $0.state == .connecting } } ?? false
        let rows = (listed + (live ?? []).filter { !known.contains($0.id) }).map { server in
            var server = server
            let current = running[server.id]
            if let current {
                server.toolCount = current.toolCount ?? server.toolCount
                server.estimatedTokens = [current.estimatedTokens, server.estimatedTokens].compactMap { $0 }.max()
                server.state = current.state
                server.canSwitch = current.canSwitch
            }
            let isOn = server.state != .offInAgent && server.isOn(in: choices)
            let waits = waiting != nil && live != nil && isOn != (current != nil)
            var status: String? = switch server.state {
            case .offInAgent: "Off in \(agentName)"
            case _ where waits: waiting == .reply ? "After this reply" : "After running work"
            case _ where !isOn: nil
            case _ where current == nil && hasSettled: "Unavailable"
            case .connecting: "Connecting…"
            case .needsSignIn: Self.status(signIns[server.id])
            case .failed: "Didn’t start"
            case .ready: nil
            }
            var help: String?
            if isOn, !waits, case .failed(let reason) = server.state { help = reason }
            if waiting != nil, !waits, status == "Unavailable" { status = nil }
            var row = ToolServerRow(server: server, isOn: isOn, status: status, help: help)
            if server.state == .needsSignIn, status == Self.status(signIns[server.id]) {
                row.needsSignIn = true
                row.signIn = signIns[server.id]
            }
            return row
        }.sorted { ($0.server.name.lowercased(), $0.id) < ($1.server.name.lowercased(), $1.id) }
        let names = Dictionary(grouping: rows, by: \.server.name)
        self.rows = rows.map { row in
            var row = row
            if names[row.server.name]?.count != 1 { row.kind = Self.kind(of: row.server) }
            return row
        }
    }

    private static func status(_ signIn: ServerSignIn?) -> String {
        switch signIn {
        case nil: "Needs sign-in"
        case .waiting: "Signing in…"
        case .failed: "Sign-in failed"
        }
    }

    private static func kind(of server: ToolServer) -> String {
        switch server.source {
        case .account: "Connector"
        case .plugin: "Plugin"
        case .project: "Project"
        case .user, .agent: "Server"
        }
    }

    // MARK: - In Settings

    struct Group: Equatable {
        let title: String
        let rows: [ToolServerRow]
    }

    /// Without the servers of a project, which only its sessions have.
    func groups(agentName: String) -> [Group] {
        func group(_ title: String, _ belongs: (ToolServer) -> Bool) -> Group? {
            let rows = rows.filter { belongs($0.server) }
            return rows.isEmpty ? nil : Group(title: title, rows: rows)
        }
        return [
            group("Connectors") { $0.source == .account },
            group("Servers") { $0.source == .user || $0.source == .plugin && $0.canSwitch },
            group("From plugins") { $0.source == .plugin && !$0.canSwitch },
            group("From \(agentName)") { $0.source == .agent },
        ].compactMap { $0 }
    }

    /// nil when the agent gives no estimate.
    var total: String? {
        let on = rows.filter { $0.isOn && $0.server.source != .project }.compactMap(\.server.estimatedTokens)
        guard rows.contains(where: { $0.server.estimatedTokens != nil }) else { return nil }
        return Self.tokens(on.reduce(0, +)).capitalizedFirst + " at the start of a session"
    }

    static func tokens(_ count: Int) -> String {
        guard count >= 100 else { return count == 0 ? "no tokens" : "under 100 tokens" }
        let step = count < 1000 ? 50 : 100
        return "about \(number(Int((Double(count) / Double(step)).rounded()) * step)) tokens"
    }

    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }
}

private extension String {
    nonisolated var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
