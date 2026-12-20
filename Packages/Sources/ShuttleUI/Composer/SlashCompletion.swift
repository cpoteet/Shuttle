// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/SlashCommandBar.swift, Apache License 2.0. Changed: prefix then substring matching on names and aliases, available commands only, at most 8; registry and description matching dropped.
import ShuttleCore

nonisolated enum SlashCompletion {
    static let limit = 8

    /// Empty unless `text` is "/" and a partial command name with no whitespace.
    static func matches(_ text: String, in commands: [SlashCommand]) -> [SlashCommand] {
        guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return [] }
        let query = text.dropFirst().lowercased()
        let available = commands.filter(\.isAvailable)
        let names = { (command: SlashCommand) in ([command.name] + command.aliases).map { $0.lowercased() } }
        let prefixed = available.filter { names($0).contains { $0.hasPrefix(query) } }
        let containing = available.filter { command in
            !prefixed.contains(command) && names(command).contains { $0.contains(query) }
        }
        return Array((prefixed + containing).prefix(limit))
    }
}
