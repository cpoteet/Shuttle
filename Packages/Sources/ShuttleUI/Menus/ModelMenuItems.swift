import AppKit
import ShuttleCore

// See docs/notes/implementation-notes.md#composer-menus
public nonisolated struct ModelMenuItems: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public let engine: EngineID
        public let model: ModelOption
        public let key: Int?
        public let isCurrent: Bool

        public var id: String { engine.rawValue + "/" + model.id }
    }

    public struct Section: Sendable, Equatable, Identifiable {
        public let engine: EngineID
        /// The engine's display name.
        public let title: String
        public let rows: [Row]

        public var id: EngineID { engine }
    }

    public let sections: [Section]
    /// The rows under "More models", without keys.
    public let more: [Row]
    /// The model the chip names: what the session's engine reports, matched through its catalog.
    public let currentModel: ModelOption?
    private let reported: String?

    /// `engine` is the session's own; `isLocked` leaves out every other engine's models.
    public init(groups: [ModelGroup], current: String?, engine: EngineID, isLocked: Bool) {
        let own = groups.first { $0.engine == engine }
        let resolved = EngineCatalog(current: own?.current ?? [], more: own?.more ?? [], commands: [])
            .model(matching: current)
        func row(_ model: ModelOption, of group: ModelGroup, key: Int?) -> Row {
            Row(engine: group.engine, model: model, key: key, isCurrent: group.engine == engine && model == resolved)
        }

        var sections: [Section] = []
        var more: [Row] = []
        var count = 0
        for group in groups where group.engine == engine || !isLocked {
            let rows = group.current.map { model in
                count += 1
                return row(model, of: group, key: count <= 9 ? count : nil)
            }
            if !rows.isEmpty || group.engine == engine {
                sections.append(Section(engine: group.engine, title: group.title, rows: rows))
            }
            more += group.more.map { row($0, of: group, key: nil) }
        }
        self.sections = sections
        self.more = more
        currentModel = resolved
        reported = current?.isEmpty ?? true ? nil : current
    }

    public var rows: [Row] { sections.flatMap(\.rows) }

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
        level == "xhigh" ? "Extra high" : level.prefix(1).uppercased() + level.dropFirst()
    }
}

public nonisolated struct MenuKeyPress: Sendable, Equatable {
    public let characters: String
    public let modifiers: NSEvent.ModifierFlags
    public let isRepeat: Bool

    public init(characters: String, modifiers: NSEvent.ModifierFlags, isRepeat: Bool = false) {
        self.characters = characters
        self.modifiers = modifiers
        self.isRepeat = isRepeat
    }

    /// The digit typed with no Command, Option or Control held; a held digit counts once.
    public var digit: Int? {
        guard !isRepeat, modifiers.isDisjoint(with: [.command, .option, .control]), characters.count == 1,
              let value = characters.first?.wholeNumberValue, characters.first?.isASCII == true else { return nil }
        return value
    }

    var isSpace: Bool { !isRepeat && characters == " " && modifiers.isDisjoint(with: [.command, .option, .control]) }

    /// The arrow or Return pressed with no Command, Option or Control held; a held Return counts once.
    var menuKey: MenuKey? {
        guard modifiers.isDisjoint(with: [.command, .option, .control]), characters.unicodeScalars.count == 1,
              let scalar = characters.unicodeScalars.first else { return nil }
        switch Int(scalar.value) {
        case NSUpArrowFunctionKey: return .up
        case NSDownArrowFunctionKey: return .down
        case NSLeftArrowFunctionKey: return .left
        case NSRightArrowFunctionKey: return .right
        case NSCarriageReturnCharacter, NSEnterCharacter: return isRepeat ? nil : .confirm
        default: return nil
        }
    }
}
