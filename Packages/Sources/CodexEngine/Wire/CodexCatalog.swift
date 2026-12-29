import Foundation
import ShuttleCore

struct CodexSkill: Equatable, Sendable {
    let name: String
    let description: String
    let path: String
    let pluginID: String?

    var group: CommandGroup { pluginID != nil || name.contains(":") ? .plugin : .skill }
}

// See docs/notes/implementation-notes.md#codex-catalog
enum CodexCatalog {
    static let commandTable: [SlashCommand] = [
        command("model", "Choose the model for this session", hint: "[model]", action: .chooseModel),
        command("fast", "Turn fast mode on or off", action: .toggleFast),
        command("permissions", "Choose the permission mode", action: .openPermissionModes),
        command("mcp", "See the tool servers and turn them on or off", action: .openToolServers),
        command("compact", "Summarize the conversation to free context"),
        command("new", "Start a new session", aliases: ["clear"], action: .newSession),
        command("add-dir", "Add a folder to work in", hint: "<path>", action: .addFolder),
        command("review", "Review the current changes", hint: "[instructions]"),
        command("btw", "Ask a side question without adding to the conversation", hint: "[question]",
                action: .openSideChat),
    ]

    /// `models`: one `model/list` reply, or an array of the pages in order. Each list may be nil when it was not read.
    static func catalog(models: JSONValue, skills: JSONValue?, profiles: JSONValue? = nil,
                        collaborationModes: JSONValue? = nil, workspaceDefaults: JSONValue? = nil) -> EngineCatalog {
        let options = modelEntries(models).filter { $0["hidden"]?.boolValue != true }.compactMap(model)
        let newest = newestPerFamily(options.map(\.id))
        let taken = Set(commandTable.flatMap { [$0.name] + $0.aliases })
        var seen: Set<String> = []
        let skillCommands = self.skills(from: skills).compactMap { skill -> SlashCommand? in
            guard !taken.contains(skill.name), seen.insert(skill.name).inserted else { return nil }
            return SlashCommand(name: skill.name, summary: skill.description, argumentHint: nil, aliases: [],
                                isAvailable: true, group: skill.group)
        }
        return EngineCatalog(current: options.filter { newest.contains($0.id) },
                             more: options.filter { !newest.contains($0.id) },
                             commands: commandTable + skillCommands,
                             permissionModes: CodexModes.options(profiles: profiles,
                                                                 collaborationModes: collaborationModes,
                                                                 workspaceDefaults: workspaceDefaults))
    }

    static func skills(from reply: JSONValue?) -> [CodexSkill] {
        guard let reply else { return [] }
        return CodexModes.listEntries(reply).flatMap { $0["skills"]?.arrayValue ?? [] }.compactMap { entry in
            guard entry["enabled"]?.boolValue != false, let name = entry["name"]?.stringValue, !name.isEmpty,
                  let path = entry["path"]?.stringValue else { return nil }
            return CodexSkill(name: name, description: entry["description"]?.stringValue ?? "", path: path,
                              pluginID: entry["pluginId"]?.stringValue)
        }
    }

    // MARK: - Models

    private static func modelEntries(_ models: JSONValue) -> [JSONValue] {
        if let pages = models.arrayValue {
            return pages.flatMap { $0["data"]?.arrayValue ?? ($0.objectValue != nil ? [$0] : []) }
        }
        return models["data"]?.arrayValue ?? []
    }

    private static func model(_ entry: JSONValue) -> ModelOption? {
        guard let id = entry["model"]?.stringValue ?? entry["id"]?.stringValue, !id.isEmpty else { return nil }
        let efforts = entry["supportedReasoningEfforts"]?.arrayValue?.compactMap {
            $0["reasoningEffort"]?.stringValue ?? $0.stringValue
        } ?? []
        return ModelOption(id: id, displayName: entry["displayName"]?.stringValue ?? id,
                           summary: entry["description"]?.stringValue, resolvedID: id, effortLevels: efforts,
                           supportsFast: !(entry["serviceTiers"]?.arrayValue ?? []).isEmpty,
                           isRecommended: entry["isDefault"]?.boolValue ?? false,
                           defaultEffort: entry["defaultReasoningEffort"]?.stringValue)
    }

    static func newestPerFamily(_ ids: [String]) -> Set<String> {
        var best: [String: (id: String, version: [Int])] = [:]
        for id in ids {
            let (family, version) = familyAndVersion(id)
            if let current = best[family], !isNewer(version, than: current.version) { continue }
            best[family] = (id, version)
        }
        return Set(best.values.map(\.id))
    }

    /// `gpt-6.3-astra` → (`gpt-astra`, [6, 3]); an id without a numeric part is its own family.
    static func familyAndVersion(_ id: String) -> (family: String, version: [Int]) {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard let index = parts.firstIndex(where: isVersion) else { return (id, []) }
        var rest = parts
        rest.remove(at: index)
        return (rest.joined(separator: "-"), parts[index].split(separator: ".").compactMap { Int($0) })
    }

    private static func isNewer(_ version: [Int], than other: [Int]) -> Bool {
        for index in 0..<max(version.count, other.count) {
            let left = index < version.count ? version[index] : 0
            let right = index < other.count ? other[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    private static func isVersion(_ part: String) -> Bool {
        !part.isEmpty && part.first?.isNumber == true && part.allSatisfy { $0.isNumber || $0 == "." }
    }

    private static func command(_ name: String, _ summary: String, hint: String? = nil,
                                aliases: [String] = [], action: CommandAction? = nil) -> SlashCommand {
        SlashCommand(name: name, summary: summary, argumentHint: hint, aliases: aliases, isAvailable: true,
                     action: action, group: .command)
    }
}
