import Foundation

// See docs/notes/implementation-notes.md#refreshing-the-sidebar
extension Workspace {
    // MARK: - Listing

    public func refresh() async {
        await refresh(projects: Set(sections.map(\.id)))
    }

    /// One engine's sessions in every section.
    func refresh(engine: EngineID) async {
        await refresh(projects: Set(sections.map(\.id)), engines: [engine])
    }

    /// Returns when every engine has answered; each one's rows show as soon as it has.
    public func refresh(projects ids: Set<UUID>) async {
        await refresh(projects: ids, engines: engineOrder)
    }

    /// What each engine answered, also when a newer refresh made it stale; no entry for one that couldn't list.
    @discardableResult
    func refresh(projects ids: Set<UUID>, engines asked: [EngineID]) async -> [EngineID: [SessionSummary]] {
        let targets = sections.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return [:] }
        let keys = asked.flatMap { engine in targets.map { ListingKey(project: $0.id, engine: engine) } }
        for key in keys { refreshGenerations[key, default: 0] += 1 }
        let generations = refreshGenerations
        let agents = asked.compactMap { engines[$0] }
        let folders = targets.map(\.folder)
        agents.forEach(readCompanionRecords)
        return await withTaskGroup(of: (EngineID, [SessionSummary]?).self) { group in
            for agent in agents {
                group.addTask { (agent.descriptor.id, try? await agent.sessions(in: folders)) }
            }
            var answers: [EngineID: [SessionSummary]] = [:]
            for await (engine, listed) in group {
                answers[engine] = listed
                if let listed { publish(listed, of: engine, in: targets, askedAt: generations) }
                resolveHistoryDirectories(of: ids, engines: [engine])
            }
            return answers
        }
    }

    private func publish(_ listed: [SessionSummary], of engine: EngineID, in targets: [Project],
                         askedAt generations: [ListingKey: Int]) {
        let byFolder = Dictionary(grouping: listed) { FolderPath.key($0.folder) }
        for project in targets where sections.contains(where: { $0.id == project.id }) {
            let key = ListingKey(project: project.id, engine: engine)
            guard refreshGenerations[key] == generations[key] else { continue }
            let found = byFolder[FolderPath.key(project.folder)] ?? []
            if summaries[key] != found { summaries[key] = found }
        }
        rebuildSessions()
        selectNotifiedOnceListed()
    }

    // MARK: - History watching

    public func startWatchingHistory() {
        startWatchingHistory(streamingEvents: true)
    }

    func startWatchingHistory(streamingEvents: Bool) {
        guard !isWatchingHistory else { return }
        isWatchingHistory = true
        Task { await noteWorktrees() }
        if streamingEvents {
            historyWatcher = HistoryWatcher(latency: Self.historyEventLatency) { [weak self] paths in
                Task { @MainActor in await self?.historyChanged(paths: paths) }
            }
        }
        resolveHistoryDirectories(of: Set(sections.map(\.id)), engines: engineOrder)
    }

    public func stopWatchingHistory() {
        isWatchingHistory = false
        historyWatcher?.stop()
        historyWatcher = nil
        for refresh in scheduledHistoryRefreshes.values { refresh.wait.cancel() }
        scheduledHistoryRefreshes = [:]
        historyDirectories = [:]
        watchedHistoryDirectories = []
    }

    /// `paths` are canonical, as `HistoryWatcher` reports them.
    func historyChanged(paths: [String]) async {
        await historyDirectoriesResolved()
        guard isWatchingHistory else { return }
        for engine in engineOrder {
            let directories = historyDirectories.filter { $0.key.engine == engine }
            let telling = engines[engine].map { agent in paths.filter(agent.canChangeSessions) } ?? []
            let affected = Self.projects(affectedBy: telling, directories: directories)
            if !affected.isEmpty { scheduleRefresh(of: affected, engine: engine) }
        }
    }

    private func scheduleRefresh(of ids: Set<UUID>, engine: EngineID) {
        guard scheduledHistoryRefreshes[engine] == nil else {
            scheduledHistoryRefreshes[engine]?.projects.formUnion(ids)
            return
        }
        let wait = Task { [weak self, sleep] in
            try? await sleep(Self.historyRefreshInterval)
            guard !Task.isCancelled, let self,
                  let scheduled = scheduledHistoryRefreshes.removeValue(forKey: engine) else { return }
            await refresh(projects: scheduled.projects, engines: [engine])
        }
        scheduledHistoryRefreshes[engine] = ScheduledRefresh(projects: ids, wait: wait)
    }

    func historyDirectoriesResolved() async {
        while let update = historyDirectoryUpdate {
            await update.value
            if historyDirectoryUpdate == update { return }
        }
    }

    var pendingHistoryRefreshes: [Task<Void, Never>] { scheduledHistoryRefreshes.values.map(\.wait) }

    /// Serial, so the latest resolution of a project wins.
    func resolveHistoryDirectories(of ids: Set<UUID>, engines asked: [EngineID]) {
        guard isWatchingHistory else { return }
        let targets = sections.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        let agents = asked.compactMap { engines[$0] }
        let previous = historyDirectoryUpdate
        historyDirectoryUpdate = Task { [weak self] in
            await previous?.value
            let resolved = await Self.historyDirectories(of: targets, engines: agents)
            guard let self, isWatchingHistory else { return }
            for (key, directories) in resolved where sections.contains(where: { $0.id == key.project }) {
                historyDirectories[key] = directories
            }
            watchHistoryDirectories()
        }
    }

    func forgetHistoryDirectories(of id: UUID) {
        for engine in Array(scheduledHistoryRefreshes.keys) {
            scheduledHistoryRefreshes[engine]?.projects.remove(id)
            if scheduledHistoryRefreshes[engine]?.projects.isEmpty == true {
                scheduledHistoryRefreshes.removeValue(forKey: engine)?.wait.cancel()
            }
        }
        historyDirectories = historyDirectories.filter { $0.key.project != id }
        watchHistoryDirectories()
    }

    private func watchHistoryDirectories() {
        let watched = Array(Set(historyDirectories.values.joined())).sorted()
        guard watched != watchedHistoryDirectories else { return }
        watchedHistoryDirectories = watched
        historyWatcher?.watch(watched.map { URL(fileURLWithPath: $0, isDirectory: true) })
    }

    @concurrent
    private nonisolated static func historyDirectories(of targets: [Project], engines: [any AgentEngine]) async
        -> [ListingKey: [String]] {
        var resolved: [ListingKey: [String]] = [:]
        for engine in engines {
            for project in targets {
                let directories = engine.historyDirectories(for: project.folder).map(HistoryWatcher.canonicalPath)
                resolved[ListingKey(project: project.id, engine: engine.descriptor.id)] =
                    Array(Set(directories)).sorted()
            }
        }
        return resolved
    }

    /// Each path belongs to the projects with the deepest directory holding it.
    private nonisolated static func projects(affectedBy paths: [String],
                                             directories: [ListingKey: [String]]) -> Set<UUID> {
        var affected: Set<UUID> = []
        for path in paths {
            var deepest = 0
            var owners: Set<UUID> = []
            for (key, list) in directories {
                for directory in list where path == directory || path.hasPrefix(directory + "/") {
                    if directory.count > deepest {
                        deepest = directory.count
                        owners = [key.project]
                    } else if directory.count == deepest {
                        owners.insert(key.project)
                    }
                }
            }
            affected.formUnion(owners)
        }
        return affected
    }

    private static let historyRefreshInterval: Duration = .seconds(2)
    private static let historyEventLatency: Duration = .milliseconds(500)
}
