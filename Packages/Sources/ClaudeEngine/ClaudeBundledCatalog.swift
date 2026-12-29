import ShuttleCore

// See docs/notes/implementation-notes.md#catalog-from-initialize
enum ClaudeBundledCatalog {
    /// Models come from the CLI only. See docs/notes/implementation-notes.md#catalog-from-initialize
    static let catalog = EngineCatalog(
        current: [],
        more: [],
        commands: [
            command("help", "List the commands", available: false),
            command("status", "Show the session's status", available: false),
            command("permissions", "Manage permission rules", available: false),
            command("memory", "Edit memory files", available: false),
            toolServers,
            command("add-dir", "Add a folder to work in", hint: "<path>", available: false),
            command("model", "Choose the model for this session", hint: "[model]"),
            command("fast", "Turn fast mode on or off", hint: "[on|off]"),
            command("clear", "Start a new session with empty context", aliases: ["reset", "new"]),
            command(sideChat, "Ask a side question without adding to the conversation", hint: "[question]"),
        ])

    private static let sideChat = "btw"
    private static let toolServers = command("mcp", "See the tool servers and turn them on or off")

    static func inPlaceOfReported(_ name: String) -> SlashCommand? { name == toolServers.name ? toolServers : nil }

    /// The CLI lists neither what it can't do here nor what Shuttle does in its place.
    static func staysUnreported(_ command: SlashCommand) -> Bool {
        !command.isAvailable || command.action == .openSideChat || command.action == .openToolServers
    }

    // See docs/notes/implementation-notes.md#catalog-from-initialize
    static func action(for name: String) -> CommandAction? {
        switch name {
        case "model": .chooseModel
        case "fast": .toggleFast
        case "permissions": .openPermissionModes
        case "help": .openCommandList
        case "add-dir": .addFolder
        case "clear": .newSession
        case "mcp": .openToolServers
        case sideChat: .openSideChat
        default: nil
        }
    }

    private static func command(_ name: String, _ summary: String, hint: String? = nil, aliases: [String] = [],
                                available: Bool = true) -> SlashCommand {
        SlashCommand(name: name, summary: summary, argumentHint: hint, aliases: aliases, isAvailable: available,
                     action: action(for: name), group: .command)
    }
}
