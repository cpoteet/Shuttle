import Foundation

// See docs/notes/implementation-notes.md#cli-in-use
extension Workspace {
    static let catalogMaxAge: TimeInterval = 3600
    static let updateCheckInterval: TimeInterval = 21600
    static let releaseHiddenFor: TimeInterval = 7 * 24 * 3600

    public func appBecameActive() async {
        showHiddenRelease()
        let releaseCheck = checkForRelease()
        async let states: Void = checkUnreadyAgents()
        await refreshInstallations()
        let check = checkForUpdates()
        let old = engineOrder.filter(hasOldCatalog)
        let oldReady = old.filter { agentStates[$0] == .ready }
        async let oldStates: Void = checkAgents(oldReady)
        await readCatalogs(of: old)
        await states
        await oldStates
        await check?.value
        await releaseCheck?.value
    }

    // MARK: - Catalogs

    // See docs/notes/implementation-notes.md#catalog
    public func refreshCatalogs(of engines: [EngineID]? = nil) async {
        beginLaunch()
        async let installations: Void = refreshInstallations()
        await launchWaitEnded()
        await readCatalogs(of: engines ?? engineOrder)
        await installations
    }

    /// False for an engine never asked: the launch asks each one itself.
    private func hasOldCatalog(_ id: EngineID) -> Bool {
        catalogsAskedAt[id].map { now().timeIntervalSince($0) >= Self.catalogMaxAge } ?? false
    }

    private func readCatalogs(of ids: [EngineID]) async {
        let readings = ids.compactMap(readCatalog)
        for reading in readings { await reading.value }
    }

    private func readCatalog(of id: EngineID) -> Task<Void, Never>? {
        guard let engine = engines[id], isShown(id) else { return nil }
        catalogReadings[id]?.cancel()
        catalogsAskedAt[id] = now()
        let selected = selection.flatMap { ref in sections.first { $0.id == ref.projectID } }
        let section = selected ?? projects.first { $0.id == startProject } ?? projects.first ?? noFolder
        let folder = section.folder
        let reading = Task { [weak self] in
            if section.id == Project.noFolderID {
                guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
                else { return }
            }
            guard let catalog = try? await engine.catalog(in: folder), !Self.isEmpty(catalog),
                  !Task.isCancelled else { return }
            self?.noteCatalog(catalog, engine: id, folder: folder)
        }
        catalogReadings[id] = reading
        return reading
    }

    // MARK: - Installed versions

    /// The CLI readings: cheap enough to take whenever the app or Settings is looked at. A new version is acted on.
    public func refreshInstallations() async {
        installationReadings.started += 1
        let number = installationReadings.started
        let asked = engineOrder.compactMap { engines[$0] }
        async let advisories = Self.advisories(of: asked)
        async let installations = Self.installations(of: asked)
        let answers = await (advisories: advisories, installations: installations)
        // A cancelled `--version` reads as no version.
        guard !Task.isCancelled, number > installationReadings.shown else { return }
        installationReadings.shown = number
        self.advisories = answers.advisories
        self.installations = answers.installations
        let missing = asked.map(\.descriptor.id).filter { agentStates[$0] == .ready && answers.installations[$0] == nil }
        if !missing.isEmpty { Task { await checkAgents(missing) } }
        let moves = noteVersions(in: answers.installations).map { id in Task { await moveToInstalledCLI(id) } }
        for move in moves { await move.value }
    }

    /// The engines whose version changed; a CLI that is missing or doesn't say its version keeps the one last read.
    private func noteVersions(in installations: [EngineID: EngineInstallation]) -> [EngineID] {
        let isFirst = cliVersions == nil
        let known = cliVersions ?? [:]
        let read = installations.compactMapValues(\.version)
        cliVersions = known.merging(read) { $1 }
        return isFirst ? [] : engineOrder.filter { read[$0] != nil && read[$0] != known[$0] }
    }

    private func moveToInstalledCLI(_ id: EngineID) async {
        noteOutdatedSessions(of: id)
        await finishMoveToInstalledCLI(id)
    }

    func finishMoveToInstalledCLI(_ id: EngineID) async {
        await suspendOutdatedSessions()
        await engines[id]?.cliChanged()
        await readCatalogs(of: [id])
    }

    // MARK: - Update notice

    // See docs/notes/implementation-notes.md#update-notice
    public var updates: [CLIUpdate] {
        engineOrder.filter(isShown).compactMap { id in
            installations[id].flatMap { CLIUpdate(id: id, installation: $0, latestVersions: latestVersions) }
        }
    }

    /// nil when no check is due or one is under way.
    private func checkForUpdates() -> Task<Void, Never>? {
        guard let releases, updateCheck == nil, isUpdateCheckDue else { return nil }
        let installs = engineOrder.compactMap { installations[$0]?.homebrew }
        guard !installs.isEmpty else { return nil }
        let askedAt = now()
        let check = Task { [weak self] in
            let answers = await Self.latestVersions(of: installs, from: releases)
            self?.noteLatestVersions(answers, askedAt: askedAt)
        }
        updateCheck = check
        return check
    }

    private var isUpdateCheckDue: Bool { isCheckDue(since: updatesCheckedAt) }

    private func isCheckDue(since last: Date?) -> Bool {
        guard let age = last.map({ now().timeIntervalSince($0) }) else { return true }
        return age < 0 || age >= Self.updateCheckInterval
    }

    private func noteLatestVersions(_ answers: [String: HomebrewReleases.Answer], askedAt: Date) {
        updateCheck = nil
        guard answers.values.contains(where: { $0 != .unreachable }) else { return }
        for case (let package, .version(let version)) in answers { latestVersions[package] = version.description }
        updatesCheckedAt = askedAt
        save()
    }

    // MARK: - Shuttle's own updates

    // See docs/notes/implementation-notes.md#shuttles-own-updates
    public var shuttleRelease: ShuttleRelease? {
        guard releaseHiddenUntil == nil, let installed = shuttleReleases?.installed,
              let latest = latestRelease.flatMap({ CLIVersion($0) }), latest > installed else { return nil }
        return ShuttleRelease(installed: installed, latest: latest)
    }

    public func hideShuttleRelease() {
        releaseHiddenUntil = now().addingTimeInterval(Self.releaseHiddenFor)
        save()
    }

    private func showHiddenRelease() {
        guard let left = releaseHiddenUntil.map({ $0.timeIntervalSince(now()) }),
              left <= 0 || left > Self.releaseHiddenFor else { return }
        releaseHiddenUntil = nil
        save()
    }

    /// nil when no check is due or one is under way.
    private func checkForRelease() -> Task<Void, Never>? {
        guard let shuttleReleases, releaseCheck == nil, isCheckDue(since: releaseCheckedAt) else { return nil }
        let askedAt = now()
        let check = Task { [weak self] in
            let answer = await shuttleReleases.latest()
            self?.noteRelease(answer, askedAt: askedAt)
        }
        releaseCheck = check
        return check
    }

    private func noteRelease(_ answer: HomebrewReleases.Answer, askedAt: Date) {
        releaseCheck = nil
        guard answer != .unreachable else { return }
        if case .version(let version) = answer { latestRelease = version.description }
        releaseCheckedAt = askedAt
        save()
    }

    // MARK: - Asking side by side

    private nonisolated static func latestVersions(of installs: [HomebrewInstall],
                                                   from releases: HomebrewReleases) async
        -> [String: HomebrewReleases.Answer] {
        await withTaskGroup(of: (String, HomebrewReleases.Answer).self) { group in
            for install in installs { group.addTask { (install.name, await releases.latest(of: install)) } }
            var answers: [String: HomebrewReleases.Answer] = [:]
            for await (package, answer) in group { answers[package] = answer }
            return answers
        }
    }

    private nonisolated static func installations(of engines: [any AgentEngine]) async
        -> [EngineID: EngineInstallation] {
        await withTaskGroup(of: (EngineID, EngineInstallation?).self) { group in
            for engine in engines { group.addTask { (engine.descriptor.id, await engine.installation()) } }
            var installations: [EngineID: EngineInstallation] = [:]
            for await (id, installation) in group { installations[id] = installation }
            return installations
        }
    }

    private nonisolated static func advisories(of engines: [any AgentEngine]) async -> [EngineID: String] {
        await withTaskGroup(of: (EngineID, String?).self) { group in
            for engine in engines { group.addTask { (engine.descriptor.id, await engine.advisory()) } }
            var advisories: [EngineID: String] = [:]
            for await (id, advisory) in group { advisories[id] = advisory }
            return advisories
        }
    }
}
