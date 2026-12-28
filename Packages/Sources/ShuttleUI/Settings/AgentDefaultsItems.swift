import ShuttleCore

/// What the user chose for an agent's new sessions; nil leaves it to the agent.
public nonisolated struct AgentDefaults: Sendable, Equatable {
    public var model: String?
    public var effort: String?
    public var permissionMode: String?
    public var fastMode: Bool?

    public init(model: String? = nil, effort: String? = nil, permissionMode: String? = nil, fastMode: Bool? = nil) {
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.fastMode = fastMode
    }
}

// See docs/notes/implementation-notes.md#settings
public nonisolated struct AgentDefaultsItems: Sendable, Equatable {
    public struct Option<Value: Hashable & Sendable>: Sendable, Equatable, Identifiable {
        public let value: Value?
        public let title: String

        public var id: Value? { value }
    }

    public typealias Choice = Option<String>

    public let name: String
    public let defaults: AgentDefaults
    public let models: [Choice]
    public let moreModels: [Choice]
    public let efforts: [Choice]
    public let fastChoices: [Option<Bool>]
    public let permissionModes: [Choice]
    public let showsFast: Bool
    public let modeSummary: String?
    /// The row the model picker checks: the listed model the saved id names, else the saved id.
    public let selectedModel: String?
    private let catalog: EngineCatalog

    /// `modes` are the ones to offer, which can lack `modeInEffect`; `supportsFast` is about the agent, not a model.
    public init(name: String, catalog: EngineCatalog, modes: [PermissionModeOption], supportsFast: Bool,
                defaults: AgentDefaults, inEffect: SessionDefaults? = nil,
                modeInEffect: PermissionModeOption? = nil) {
        self.name = name
        self.defaults = defaults
        self.catalog = catalog
        let model = catalog.model(matching: defaults.model)
        selectedModel = model?.id ?? defaults.model
        let isKnown = Self.hasModels(catalog)

        func unset(_ valueInEffect: String?) -> String {
            valueInEffect.map { "Default (\($0))" } ?? "Default"
        }
        func choices(_ listed: [Choice], inEffect: String?, saved: String?,
                     savedTitle: (String) -> String = { $0 }) -> [Choice] {
            var rows = [Choice(value: nil, title: unset(inEffect))] + listed
            if let saved, !listed.contains(where: { $0.value == saved }) {
                rows.append(Choice(value: saved, title: isKnown ? "\(saved) (not available)" : savedTitle(saved)))
            }
            return rows
        }
        func choice(_ model: ModelOption) -> Choice { Choice(value: model.id, title: model.displayName) }

        models = choices(catalog.current.map(choice),
                         inEffect: inEffect?.model.map { catalog.model(matching: $0)?.displayName ?? $0 },
                         saved: model == nil ? defaults.model : nil)
        moreModels = catalog.more.map(choice)
        efforts = choices(catalog.effortLevels(forModel: model?.id)
            .map { Choice(value: $0, title: ModelMenuItems.levelName($0)) },
                          inEffect: inEffect?.effort.map(ModelMenuItems.levelName),
                          saved: defaults.effort, savedTitle: ModelMenuItems.levelName)
        fastChoices = [Option(value: nil, title: unset(inEffect?.fastMode.map { $0 ? "On" : "Off" })),
                       Option(value: true, title: "On"), Option(value: false, title: "Off")]
        permissionModes = choices(modes.map { Choice(value: $0.id, title: $0.name) },
                                  inEffect: modeInEffect?.name ?? inEffect?.permissionMode,
                                  saved: defaults.permissionMode)
        showsFast = supportsFast && model?.supportsFast != false
        modeSummary = modes.first { $0.id == defaults.permissionMode }?.summary
    }

    /// The defaults with another model; an effort that model doesn't list goes back to unset.
    public func choosing(model id: String?) -> AgentDefaults {
        var changed = defaults
        changed.model = id
        if Self.hasModels(catalog), let effort = defaults.effort,
           !catalog.effortLevels(forModel: catalog.model(matching: id)?.id).contains(effort) {
            changed.effort = nil
        }
        return changed
    }

    public static func title<Value>(of value: Value?, in choices: [Option<Value>]) -> String {
        choices.first { $0.value == value }?.title ?? ""
    }

    private static func hasModels(_ catalog: EngineCatalog) -> Bool {
        !catalog.current.isEmpty || !catalog.more.isEmpty
    }
}
