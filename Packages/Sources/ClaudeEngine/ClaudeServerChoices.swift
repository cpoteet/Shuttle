import Foundation
import ShuttleCore
import Synchronization

// See docs/notes/implementation-notes.md#tool-servers
/// What one launch does about the user's tool servers.
struct ClaudeServerChoices {
    /// Not denied by name: the CLI then offers a longer tool in its place.
    static let publishing = "claude-artifacts"
    static let connectorPrefix = "claude.ai "

    let publishes: Bool
    let wantsConnectors: Bool
    /// Sorted, without `publishing`.
    let denied: [String]
    private let turnedOn: Set<String>

    init(_ request: SessionRequest, alsoDenied: Set<String> = []) {
        let choices = request.toolServers
        turnedOn = choices?.turnedOn ?? []
        publishes = choices.map { $0[Self.publishing] ?? $0.startedUnchosen } ?? true
        let wantsConnectors = turnedOn.contains(where: Self.isConnector)
        self.wantsConnectors = wantsConnectors
        denied = (choices?.turnedOff ?? []).union(request.offToolServers).union(alsoDenied)
            .subtracting(turnedOn).subtracting([Self.publishing])
            .filter { wantsConnectors || !Self.isConnector($0) }.sorted()
    }

    static func isConnector(_ name: String) -> Bool { name.hasPrefix(connectorPrefix) }

    /// There although the launch didn't deny it and the user didn't turn it on.
    func isUnwanted(_ name: String) -> Bool { Self.isConnector(name) && !turnedOn.contains(name) }

    var settings: [String: JSONValue] {
        denied.isEmpty ? [:] : ["deniedMcpServers": .array(denied.map { ["serverName": .string($0)] })]
    }
}

/// Connectors found on although nobody turned them on, so later launches deny them from the start.
final class ClaudeUnwantedConnectors: Sendable {
    private let state = Mutex<Set<String>>([])

    var names: Set<String> { state.withLock { $0 } }

    func note(_ names: [String]) { state.withLock { $0.formUnion(names) } }
}
