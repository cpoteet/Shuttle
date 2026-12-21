import ShuttleCore

public nonisolated struct SlashSection: Sendable, Equatable {
    public let title: String
    public let commands: [SlashCommand]
}

public nonisolated enum SlashSections {
    private static let order: [(group: CommandGroup, title: String)] = [
        (.command, "Commands"), (.plugin, "Plugins"), (.skill, "Skills"),
    ]

    public static func sections(of commands: [SlashCommand]) -> [SlashSection] {
        let groups = Dictionary(grouping: commands) { $0.group ?? .command }
        return order.compactMap { entry in
            groups[entry.group].map { SlashSection(title: entry.title, commands: $0) }
        }
    }
}
