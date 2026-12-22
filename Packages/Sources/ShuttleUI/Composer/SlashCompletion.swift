// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/SlashCommandBar.swift, Apache License 2.0. Changed: prefix then substring matching on names and aliases, available commands only, ordered by section; registry and description matching dropped.
import ShuttleCore

nonisolated enum SlashCompletion {
    /// In the order the list shows them. After the start of the text only what works there, by the start of its name.
    static func matches(for token: SlashToken, in commands: [SlashCommand]) -> [SlashCommand] {
        let query = token.query.lowercased()
        var prefixed: [SlashCommand] = []
        var containing: [SlashCommand] = []
        for command in commands where command.isAvailable && (token.isAtStart || command.isMentionable) {
            let names = names(command)
            if names.contains(where: { $0.hasPrefix(query) }) {
                prefixed.append(command)
            } else if names.contains(where: { token.isAtStart ? $0.contains(query) : $0.contains(":" + query) }) {
                containing.append(command)
            }
        }
        return SlashSections.sections(of: prefixed + containing).flatMap(\.commands)
    }

    /// The name typed in full, else the first prefix match, which can sit in a later section than another match.
    static func firstChoice(_ matches: [SlashCommand], for token: SlashToken) -> Int {
        if let typed = matches.firstIndex(where: { $0.name == token.query }) { return typed }
        let query = token.query.lowercased()
        return matches.firstIndex { names($0).contains { $0.hasPrefix(query) } } ?? 0
    }

    private static func names(_ command: SlashCommand) -> [String] {
        ([command.name] + command.aliases).map { $0.lowercased() }
    }
}
