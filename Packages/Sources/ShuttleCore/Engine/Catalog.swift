import Foundation

public struct ModelOption: Sendable, Equatable, Identifiable {
    /// The value sent to the engine.
    public let id: String
    public let displayName: String
    public let summary: String?
    /// What the engine reports while this model runs.
    public let resolvedID: String?
    public let effortLevels: [String]
    public let supportsFast: Bool
    public let isRecommended: Bool

    public init(id: String, displayName: String, summary: String?, resolvedID: String?, effortLevels: [String],
                supportsFast: Bool, isRecommended: Bool) {
        self.id = id
        self.displayName = displayName
        self.summary = summary
        self.resolvedID = resolvedID
        self.effortLevels = effortLevels
        self.supportsFast = supportsFast
        self.isRecommended = isRecommended
    }
}

/// `title` is the engine's display name.
public struct ModelGroup: Sendable, Equatable {
    public let title: String
    public let models: [ModelOption]

    public init(title: String, models: [ModelOption]) {
        self.title = title
        self.models = models
    }
}

/// What the app does itself when the user sends a command, instead of sending it to the agent.
public enum CommandAction: String, Sendable, Equatable, Codable {
    /// Alone it opens the model picker; with an argument it sets that model.
    case chooseModel
    /// Alone only: with an argument the command goes to the agent.
    case toggleFast
    case openPermissionModes
    case openCommandList
    case addFolder
    case newSession
}

public struct SlashCommand: Sendable, Equatable, Identifiable {
    public var id: String { name }
    /// Without the leading "/".
    public let name: String
    public let summary: String
    public let argumentHint: String?
    public let aliases: [String]
    /// False when the engine lists the command but answers that it is not available here.
    public let isAvailable: Bool
    /// nil: the command is sent to the agent.
    public let action: CommandAction?

    public init(name: String, summary: String, argumentHint: String?, aliases: [String], isAvailable: Bool,
                action: CommandAction? = nil) {
        self.name = name
        self.summary = summary
        self.argumentHint = argumentHint
        self.aliases = aliases
        self.isAvailable = isAvailable
        self.action = action
    }
}

public struct EngineCatalog: Sendable, Equatable {
    public let current: [ModelOption]
    public let more: [ModelOption]
    public let commands: [SlashCommand]

    public init(current: [ModelOption], more: [ModelOption], commands: [SlashCommand]) {
        self.current = current
        self.more = more
        self.commands = commands
    }

    public static let empty = EngineCatalog(current: [], more: [], commands: [])

    // See docs/notes/implementation-notes.md#matching-a-reported-model
    public func model(matching id: String?) -> ModelOption? {
        guard let id, !id.isEmpty else { return nil }
        let models = current + more
        if let byID = models.first(where: { $0.id == id }) { return byID }
        if let byResolvedID = models.first(where: { $0.resolvedID == id }) { return byResolvedID }
        return models
            .filter { $0.resolvedID.map { Self.id(id, extends: $0) } ?? false }
            .max { ($0.resolvedID?.count ?? 0) < ($1.resolvedID?.count ?? 0) }
    }

    private static func id(_ id: String, extends resolvedID: String) -> Bool {
        guard !resolvedID.isEmpty, id.hasPrefix(resolvedID), let next = id.dropFirst(resolvedID.count).first else {
            return false
        }
        return !next.isLetter && !next.isNumber && next != "-"
    }
}
