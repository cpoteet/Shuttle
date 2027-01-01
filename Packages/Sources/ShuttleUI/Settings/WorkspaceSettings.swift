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

extension SetupActions {
    /// Without the folder step, which only the start page has.
    public static func of(_ workspace: Workspace, chooseFolder: @escaping () -> Void = {},
                          noFolder: @escaping () -> Void = {}) -> SetupActions {
        SetupActions(signIn: { workspace.signIn(toAgent: $0) }, cancel: { workspace.cancelSignIn(toAgent: $0) },
                     useAnyway: { workspace.useAnyway($0) }, chooseFolder: chooseFolder, noFolder: noFolder)
    }
}

extension AgentSettings {
    /// One per registered engine, read from the workspace as it is now.
    public static func all(in workspace: Workspace) -> [AgentSettings] {
        let updates = workspace.updates
        return workspace.engineDescriptors.map { engine in
            let catalog = workspace.catalog(for: engine.id, folder: nil)
            let modes = catalog.modes(fallback: engine.capabilities.permissionModes)
                .filter { !$0.isReportedOnly }
            let inEffect = workspace.defaultsInEffect[engine.id]
            let items = AgentDefaultsItems(name: engine.displayName, catalog: catalog, modes: modes,
                                           supportsFast: engine.capabilities.supportsFastMode,
                                           defaults: AgentDefaults(workspace.defaults(for: engine.id)),
                                           inEffect: inEffect, modeInEffect: inEffect?.permissionMode.flatMap {
                                               workspace.modeOption(for: $0, engine: engine.id)
                                           })
            let installation = workspace.installations[engine.id]
            let drift = workspace.driftEntries.filter { $0.engine == engine.id.rawValue }
            return AgentSettings(id: engine.id, items: items, logo: engine.logo,
                                 advisory: workspace.advisories[engine.id],
                                 installation: installation?.summary, installationPath: installation?.path,
                                 update: updates.first { $0.id == engine.id },
                                 drift: DriftEntry.summary(drift),
                                 driftReport: drift.isEmpty ? nil : DriftEntry.report(drift),
                                 setup: workspace.isShown(engine.id) ? nil : SetupAgent(engine, in: workspace)?.step,
                                 setupActions: .of(workspace)) {
                workspace.setDefaults(SessionDefaults($0), for: engine.id)
            }
        }
    }
}
