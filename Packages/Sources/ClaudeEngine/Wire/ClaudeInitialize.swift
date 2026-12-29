import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#opening-a-session
enum ClaudeInitialize {
    static let requestID = "shuttle-initialize"

    static func requestLine(offersFamilyTools: Bool = false) throws -> Data {
        // See docs/notes/implementation-notes.md#auto-mode-without-its-check
        var request: [String: JSONValue] = ["subtype": "initialize", "askWhenAutoModeCannotCheck": true,
                                            "hooks": ClaudeSchedule.hooks]
        if offersFamilyTools { request["sdkMcpServers"] = [.string(ClaudeFamilyTools.server)] }
        return try ClaudeControl.requestLine(id: requestID, request: .object(request))
    }

    /// nil when the reply lists no model. See docs/notes/implementation-notes.md#catalog-from-initialize
    static func catalog(from payload: JSONValue?) -> EngineCatalog? {
        let entries = payload?["models"]?.arrayValue ?? []
        let recommendedID = entries.first { $0["value"]?.stringValue == "default" }?["resolvedModel"]?.stringValue
        var current: [ModelOption] = []
        var more: [ModelOption] = []
        for entry in entries {
            guard let id = entry["value"]?.stringValue, !id.isEmpty, id != "default" else { continue }
            let resolvedID = entry["resolvedModel"]?.stringValue
            let isCurrent = entry["overflow"]?.boolValue != true
            let isRecommended = isCurrent && resolvedID != nil && resolvedID == recommendedID
                && !current.contains(where: \.isRecommended)
            let option = ModelOption(
                id: id, displayName: entry["displayName"]?.stringValue ?? id,
                summary: entry["description"]?.stringValue, resolvedID: resolvedID,
                effortLevels: (entry["supportedEffortLevels"]?.arrayValue ?? []).compactMap(\.stringValue),
                supportsFast: entry["supportsFastMode"]?.boolValue == true, isRecommended: isRecommended)
            if isCurrent { current.append(option) } else { more.append(option) }
        }
        guard !current.isEmpty || !more.isEmpty else { return nil }
        return EngineCatalog(current: current, more: more, commands: commands(from: payload?["commands"]))
    }

    /// The reported command entries, then the bundled ones that stay although the CLI did not report them.
    static func commands(from entries: JSONValue?) -> [SlashCommand] {
        let commands = (entries?.arrayValue ?? []).compactMap { entry -> SlashCommand? in
            guard let name = entry["name"]?.stringValue, !name.isEmpty else { return nil }
            // Claude Code describes what the command does in Terminal.
            if let own = ClaudeBundledCatalog.inPlaceOfReported(name) { return own }
            let hint = entry["argumentHint"]?.stringValue
            return SlashCommand(name: name, summary: entry["description"]?.stringValue ?? "",
                                argumentHint: hint?.isEmpty == false ? hint : nil,
                                aliases: (entry["aliases"]?.arrayValue ?? []).compactMap(\.stringValue),
                                isAvailable: true, action: ClaudeBundledCatalog.action(for: name),
                                group: group(of: entry, name: name))
        }
        let reportedNames = Set(commands.map(\.name))
        return commands + ClaudeBundledCatalog.catalog.commands.filter {
            ClaudeBundledCatalog.staysUnreported($0) && !reportedNames.contains($0.name)
        }
    }

    private static func group(of entry: JSONValue, name: String) -> CommandGroup {
        if entry["builtin"]?.boolValue == true { return .command }
        if isSynced(entry) { return .skill }
        return group(of: name) ?? .skill
    }

    private static func isSynced(_ entry: JSONValue) -> Bool { entry["source"]?.stringValue == "synced" }

    /// `.plugin` for a qualified `<plugin>:<name>`; nil when the name alone does not say.
    private static func group(of name: String) -> CommandGroup? {
        name.contains(":") ? .plugin : nil
    }

    /// The plan from `account.subscriptionType`, the only account field Shuttle reads.
    static func planName(from payload: JSONValue?) -> String? {
        ClaudeUsage.planName(payload?["account"]?["subscriptionType"]?.stringValue)
    }

    // See docs/notes/implementation-notes.md#fast-mode
    static func fastMode(state: String, reason: String?) -> (isOn: Bool, reason: String?) {
        switch reason {
        case nil: (state == "on", nil)
        case "extra_usage_disabled": (false, "Fast mode needs extra usage turned on for this account.")
        default: (false, nil)
        }
    }

    /// The names of the reported entries that are skills synced from the user's account.
    static func syncedNames(from entries: JSONValue?) -> Set<String> {
        Set((entries?.arrayValue ?? []).compactMap {
            isSynced($0) ? $0["name"]?.stringValue : nil
        })
    }

    /// The init line's names over `commands`. See docs/notes/implementation-notes.md#catalog-from-initialize
    static func commands(named names: [String], over commands: [SlashCommand],
                         synced: Set<String> = []) -> [SlashCommand] {
        let known = Set(commands.map(\.name))
        var unclaimed = names
        var merged: [SlashCommand] = []
        for command in commands {
            if let index = unclaimed.firstIndex(of: command.name) {
                unclaimed.remove(at: index)
                merged.append(command)
            } else if let index = unclaimed.firstIndex(where: {
                !known.contains($0) && $0.hasSuffix(":" + command.name)
            }) {
                merged.append(SlashCommand(name: unclaimed.remove(at: index), summary: command.summary,
                                           argumentHint: command.argumentHint, aliases: command.aliases,
                                           isAvailable: command.isAvailable,
                                           group: synced.contains(command.name) ? command.group : .plugin))
            } else if ClaudeBundledCatalog.staysUnreported(command) {
                merged.append(command)
            }
        }
        return merged + unclaimed.map {
            SlashCommand(name: $0, summary: "", argumentHint: nil, aliases: [], isAvailable: true,
                         action: ClaudeBundledCatalog.action(for: $0), group: group(of: $0))
        }
    }
}
