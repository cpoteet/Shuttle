import ShuttleCore

extension AgentDefaults {
    public nonisolated init(_ defaults: SessionDefaults) {
        self.init(model: defaults.model, effort: defaults.effort, permissionMode: defaults.permissionMode,
                  fastMode: defaults.fastMode)
    }
}

extension SessionDefaults {
    public nonisolated init(_ defaults: AgentDefaults) {
        self.init(model: defaults.model, effort: defaults.effort, permissionMode: defaults.permissionMode,
                  fastMode: defaults.fastMode)
    }
}

extension AgentSettings {
    /// One per registered engine, read from the workspace as it is now.
    public static func all(in workspace: Workspace) -> [AgentSettings] {
        workspace.engineDescriptors.map { engine in
            let catalog = workspace.catalog(for: engine.id, folder: nil)
            let modes = catalog.modes(fallback: engine.capabilities.permissionModes)
                .filter { !$0.isReportedOnly }
            let items = AgentDefaultsItems(name: engine.displayName, catalog: catalog, modes: modes,
                                           supportsFast: engine.capabilities.supportsFastMode,
                                           defaults: AgentDefaults(workspace.defaults(for: engine.id)))
            return AgentSettings(id: engine.id, items: items, advisory: workspace.advisories[engine.id]) {
                workspace.setDefaults(SessionDefaults($0), for: engine.id)
            }
        }
    }
}
