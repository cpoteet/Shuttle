// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/SlashCommandBar.swift, Apache License 2.0. Changed: prefix then substring matching on names and aliases, available commands only, ordered by section; registry and description matching dropped.
import ShuttleCore

nonisolated enum SlashCompletion {
    /// In the order the list shows them; empty unless `text` is "/" and a partial command name with no whitespace.
    static func matches(_ text: String, in commands: [SlashCommand]) -> [SlashCommand] {
        guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return [] }
        let query = query(text)
        var prefixed: [SlashCommand] = []
        var containing: [SlashCommand] = []
        for command in commands where command.isAvailable {
            let names = names(command)
            if names.contains(where: { $0.hasPrefix(query) }) {
                prefixed.append(command)
            } else if names.contains(where: { $0.contains(query) }) {
                containing.append(command)
            }
        }
        return SlashSections.sections(of: prefixed + containing).flatMap(\.commands)
    }

    /// The first prefix match, which can sit in a later section than a match inside a name.
    static func firstChoice(_ matches: [SlashCommand], for text: String) -> Int {
        let query = query(text)
        return matches.firstIndex { names($0).contains { $0.hasPrefix(query) } } ?? 0
    }

    private static func query(_ text: String) -> String { text.dropFirst().lowercased() }

    private static func names(_ command: SlashCommand) -> [String] {
        ([command.name] + command.aliases).map { $0.lowercased() }
    }
}
