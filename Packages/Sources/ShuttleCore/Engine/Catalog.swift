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
    /// The effort the agent uses for this model when none is chosen; nil when it does not say.
    public let defaultEffort: String?

    public init(id: String, displayName: String, summary: String?, resolvedID: String?, effortLevels: [String],
                supportsFast: Bool, isRecommended: Bool, defaultEffort: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.summary = summary
        self.resolvedID = resolvedID
        self.effortLevels = effortLevels
        self.supportsFast = supportsFast
        self.isRecommended = isRecommended
        self.defaultEffort = defaultEffort
    }
}

/// One engine's models; `title` is its display name.
public struct ModelGroup: Sendable, Equatable {
    public let engine: EngineID
    public let title: String
    public let current: [ModelOption]
    public let more: [ModelOption]

    public init(engine: EngineID, title: String, current: [ModelOption], more: [ModelOption] = []) {
        self.engine = engine
        self.title = title
        self.current = current
        self.more = more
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
    case openToolServers
    /// With an argument it also asks that question.
    case openSideChat
}

public enum CommandGroup: String, Sendable, Equatable, Codable {
    case command, skill, plugin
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
    /// nil when the engine does not say.
    public let group: CommandGroup?

    public init(name: String, summary: String, argumentHint: String?, aliases: [String], isAvailable: Bool,
                action: CommandAction? = nil, group: CommandGroup? = nil) {
        self.name = name
        self.summary = summary
        self.argumentHint = argumentHint
        self.aliases = aliases
        self.isAvailable = isAvailable
        self.action = action
        self.group = group
    }
}

public struct EngineCatalog: Sendable, Equatable {
    public let current: [ModelOption]
    public let more: [ModelOption]
    public let commands: [SlashCommand]
    /// Empty when the agent reports none; see `modes(fallback:)`.
    public let permissionModes: [PermissionModeOption]

    public init(current: [ModelOption], more: [ModelOption], commands: [SlashCommand],
                permissionModes: [PermissionModeOption] = []) {
        self.current = current
        self.more = more
        self.commands = commands
        self.permissionModes = permissionModes
    }

    public static let empty = EngineCatalog(current: [], more: [], commands: [])

    var hasModels: Bool { !current.isEmpty || !more.isEmpty }

    /// With `known`'s models and permission modes where this catalog has none.
    func filled(from known: EngineCatalog) -> EngineCatalog {
        let models = hasModels ? self : known
        return EngineCatalog(current: models.current, more: models.more, commands: commands,
                             permissionModes: modes(fallback: known.permissionModes))
    }

    public func modes(fallback: [PermissionModeOption]) -> [PermissionModeOption] {
        permissionModes.isEmpty ? fallback : permissionModes
    }

    /// For a session without a folder, which can't take another one.
    public var withoutFolderCommands: EngineCatalog {
        EngineCatalog(current: current, more: more, commands: commands.filter { $0.action != .addFolder },
                      permissionModes: permissionModes)
    }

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

    /// What a reported model is called; the id itself when the catalog doesn't have it.
    public func modelName(for id: String) -> String { model(matching: id)?.displayName ?? id }

    /// As the user may say it: an id, or the name it is shown by.
    func model(named name: String) -> ModelOption? {
        if let known = model(matching: name) { return known }
        let models = current + more
        return models.first { $0.id.caseInsensitiveCompare(name) == .orderedSame }
            ?? models.first { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
            ?? models.first { $0.displayName.localizedCaseInsensitiveContains(name) }
    }

    /// With no model, the levels every current model lists; an unknown model has none.
    public func effortLevels(forModel id: String?) -> [String] {
        if let id { return model(matching: id)?.effortLevels ?? [] }
        guard let first = current.first else { return [] }
        return first.effortLevels.filter { level in current.allSatisfy { $0.effortLevels.contains(level) } }
    }

    private static func id(_ id: String, extends resolvedID: String) -> Bool {
        guard !resolvedID.isEmpty, id.hasPrefix(resolvedID), let next = id.dropFirst(resolvedID.count).first else {
            return false
        }
        return !next.isLetter && !next.isNumber && next != "-"
    }
}
