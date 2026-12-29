import Foundation
import ShuttleCore

/// What a Send in the message box does: `.send` goes to the agent, every other route is acted on by the app.
public nonisolated enum CommandRoute: Equatable, Sendable {
    case send
    case openModelPicker
    case setModel(String)
    case toggleFast
    case openPermissionModes
    case openCommandList
    case addFolder
    case newSession
    case openToolServers
    /// Empty just opens it.
    case openSideChat(question: String)
}

// See docs/notes/implementation-notes.md#composer
nonisolated enum CommandRouting {
    static func route(_ text: String, in commands: [SlashCommand]) -> CommandRoute {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return .send }
        let name = String(trimmed.dropFirst().prefix { !$0.isWhitespace })
        let argument = trimmed.dropFirst(name.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
        let command = commands.first { $0.name == name } ?? commands.first { $0.aliases.contains(name) }
        guard let action = command?.action else { return .send }
        switch action {
        case .chooseModel: return argument.isEmpty ? .openModelPicker : .setModel(argument)
        case .toggleFast: return argument.isEmpty ? .toggleFast : .send
        case .openPermissionModes: return .openPermissionModes
        case .openCommandList: return .openCommandList
        case .addFolder: return .addFolder
        case .newSession: return .newSession
        case .openToolServers: return .openToolServers
        case .openSideChat: return .openSideChat(question: argument)
        }
    }
}
