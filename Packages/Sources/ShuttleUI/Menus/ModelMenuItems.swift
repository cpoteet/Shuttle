import AppKit
import ShuttleCore

// See docs/notes/implementation-notes.md#composer-menus
public nonisolated struct ModelMenuItems: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public let model: ModelOption
        /// The engine's display name.
        public let group: String
        public let key: Int?
        public let isCurrent: Bool

        public var id: String { group + "/" + model.id }
    }

    public struct Section: Sendable, Equatable, Identifiable {
        public let title: String
        public let rows: [Row]

        public var id: String { title }
    }

    public let rows: [Row]
    public let more: [ModelOption]
    /// The model the chip names: what the engine reports, matched through the catalog, else the recommended one.
    public let currentModel: ModelOption?
    private let reported: String?

    /// `lockedTo` is the engine display name of a session that already has messages; `more` fills "More models".
    public init(groups: [ModelGroup], more: [ModelGroup] = [], current: String?, lockedTo engine: String?) {
        let shown = groups.filter { engine == nil || $0.title == engine }
        let shownMore = more.filter { engine == nil || $0.title == engine }
        let models = shown.flatMap(\.models)
        let moreModels = shownMore.flatMap(\.models)
        let matched = EngineCatalog(current: models, more: moreModels, commands: []).model(matching: current)
        let resolved = matched ?? (current?.isEmpty ?? true ? models.first(where: \.isRecommended) : nil)

        var rows: [Row] = []
        for group in shown {
            for model in group.models {
                let key = rows.count < 9 ? rows.count + 1 : nil
                rows.append(Row(model: model, group: group.title, key: key, isCurrent: model == resolved))
            }
        }
        self.rows = rows
        self.more = moreModels
        currentModel = resolved
        reported = current?.isEmpty ?? true ? nil : current
    }

    public var sections: [Section] {
        var sections: [Section] = []
        for row in rows {
            if let last = sections.last, last.title == row.group {
                sections[sections.count - 1] = Section(title: last.title, rows: last.rows + [row])
            } else {
                sections.append(Section(title: row.group, rows: [row]))
            }
        }
        return sections
    }

    public func row(forKey key: Int) -> Row? {
        rows.first { $0.key == key }
    }

    /// Model name, effort and "Fast" joined by " · "; the name alone when no effort is known.
    public func chipTitle(effort: String?, fastMode: Bool?) -> String {
        var parts = [currentModel?.displayName ?? reported ?? "Model"]
        if let effort, !effort.isEmpty { parts.append(Self.levelName(effort)) }
        if fastMode == true { parts.append("Fast") }
        return parts.joined(separator: " · ")
    }

    public static func levelName(_ level: String) -> String {
        level.prefix(1).uppercased() + level.dropFirst()
    }
}

public nonisolated struct MenuKeyPress: Sendable, Equatable {
    public let characters: String
    public let modifiers: NSEvent.ModifierFlags

    public init(characters: String, modifiers: NSEvent.ModifierFlags) {
        self.characters = characters
        self.modifiers = modifiers
    }

    /// The digit typed with no Command, Option or Control held.
    public var digit: Int? {
        guard modifiers.isDisjoint(with: [.command, .option, .control]), characters.count == 1,
              let value = characters.first?.wholeNumberValue, characters.first?.isASCII == true else { return nil }
        return value
    }
}
