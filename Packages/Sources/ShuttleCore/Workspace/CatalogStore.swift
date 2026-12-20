import Foundation

struct StoredModel: Codable, Equatable {
    var id: String
    var displayName: String
    var summary: String?
    var resolvedID: String?
    var effortLevels: [String]
    var supportsFast: Bool
    var isRecommended: Bool

    init(_ option: ModelOption) {
        id = option.id
        displayName = option.displayName
        summary = option.summary
        resolvedID = option.resolvedID
        effortLevels = option.effortLevels
        supportsFast = option.supportsFast
        isRecommended = option.isRecommended
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? id
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        resolvedID = try container.decodeIfPresent(String.self, forKey: .resolvedID)
        effortLevels = try container.decodeIfPresent([String].self, forKey: .effortLevels) ?? []
        supportsFast = try container.decodeIfPresent(Bool.self, forKey: .supportsFast) ?? false
        isRecommended = try container.decodeIfPresent(Bool.self, forKey: .isRecommended) ?? false
    }

    var option: ModelOption {
        ModelOption(id: id, displayName: displayName, summary: summary, resolvedID: resolvedID,
                    effortLevels: effortLevels, supportsFast: supportsFast, isRecommended: isRecommended)
    }
}

struct StoredCommand: Codable, Equatable {
    var name: String
    var summary: String
    var argumentHint: String?
    var aliases: [String]
    var isAvailable: Bool
    var action: CommandAction?

    init(_ command: SlashCommand) {
        name = command.name
        summary = command.summary
        argumentHint = command.argumentHint
        aliases = command.aliases
        isAvailable = command.isAvailable
        action = command.action
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        argumentHint = try container.decodeIfPresent(String.self, forKey: .argumentHint)
        aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        isAvailable = try container.decodeIfPresent(Bool.self, forKey: .isAvailable) ?? true
        action = (try? container.decodeIfPresent(String.self, forKey: .action)).flatMap(CommandAction.init)
    }

    var command: SlashCommand {
        SlashCommand(name: name, summary: summary, argumentHint: argumentHint, aliases: aliases,
                     isAvailable: isAvailable, action: action)
    }
}

/// One engine's last reported models, and its commands by folder path.
struct StoredCatalog: Codable, Equatable {
    var current: [StoredModel] = []
    var more: [StoredModel] = []
    var commands: [String: [StoredCommand]] = [:]

    init(models catalog: EngineCatalog) {
        current = catalog.current.map(StoredModel.init)
        more = catalog.more.map(StoredModel.init)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        current = try container.decodeIfPresent([StoredModel].self, forKey: .current) ?? []
        more = try container.decodeIfPresent([StoredModel].self, forKey: .more) ?? []
        commands = try container.decodeIfPresent([String: [StoredCommand]].self, forKey: .commands) ?? [:]
    }

    /// The models, with no commands.
    var models: EngineCatalog {
        EngineCatalog(current: current.map(\.option), more: more.map(\.option), commands: [])
    }
}

// See docs/notes/implementation-notes.md#catalog
struct CatalogStore {
    let file: URL

    init(storage: URL) {
        file = storage.appending(path: "catalog.json")
    }

    /// By engine id.
    func load() -> [String: StoredCatalog] {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return [:] }
        if let data = try? Data(contentsOf: file),
           let catalogs = try? JSONDecoder().decode([String: StoredCatalog].self, from: data) {
            return catalogs
        }
        let setAside = file.deletingLastPathComponent().appending(path: file.lastPathComponent + ".unreadable")
        _ = try? FileManager.default.replaceItemAt(setAside, withItemAt: file)
        return [:]
    }

    func save(_ catalogs: [String: StoredCatalog]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(catalogs) else { return }
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
