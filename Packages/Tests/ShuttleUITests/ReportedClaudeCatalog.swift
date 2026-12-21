import ShuttleCore

/// A catalog as a Claude session reports it, for views that need models and commands before any session runs.
enum ReportedClaudeCatalog {
    private static let effortLevels = ["low", "medium", "high", "xhigh", "max"]

    static let catalog = EngineCatalog(
        current: [
            model("opus", "Opus 5.5", "For complex work and everyday tasks", "claude-opus-5-5", fast: true,
                  recommended: true),
            model("fable", "Fable 5.2", "For your toughest challenges", "claude-fable-5-2", fast: true),
            model("sonnet", "Sonnet 5.5", "Most efficient for simpler tasks", "claude-sonnet-5-5"),
            model("haiku", "Haiku 5.5", "Fastest for quick answers", "claude-haiku-5-5"),
        ],
        more: [],
        commands: [
            command("compact", "Summarize the conversation to free context", hint: "[instructions]"),
            command("context", "Show what fills the context window"),
            command("usage", "Show plan usage"),
            command("model", "Choose the model for this session", hint: "[model]", action: .chooseModel),
            command("fast", "Turn fast mode on or off", hint: "[on|off]", action: .toggleFast),
            command("clear", "Start a new session with empty context", aliases: ["reset", "new"],
                    action: .newSession),
            command("config", "Set a setting by key", hint: "key=value"),
            command("init", "Write a CLAUDE.md that describes the codebase"),
            command("review", "Review the current changes for bugs"),
            command("help", "List the commands", available: false, action: .openCommandList),
            command("status", "Show the session's status", available: false),
            command("permissions", "Manage permission rules", available: false, action: .openPermissionModes),
            command("memory", "Edit memory files", available: false),
            command("add-dir", "Add a folder to work in", hint: "<path>", available: false, action: .addFolder),
        ])

    private static func model(_ id: String, _ name: String, _ summary: String, _ resolvedID: String,
                              fast: Bool = false, recommended: Bool = false) -> ModelOption {
        ModelOption(id: id, displayName: name, summary: summary, resolvedID: resolvedID, effortLevels: effortLevels,
                    supportsFast: fast, isRecommended: recommended)
    }

    private static func command(_ name: String, _ summary: String, hint: String? = nil, aliases: [String] = [],
                                available: Bool = true, action: CommandAction? = nil) -> SlashCommand {
        SlashCommand(name: name, summary: summary, argumentHint: hint, aliases: aliases, isAvailable: available,
                     action: action, group: .command)
    }
}
