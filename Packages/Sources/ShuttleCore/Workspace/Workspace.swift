import Foundation
import Observation

public struct Project: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let folder: URL
    public var name: String

    public init(id: UUID = UUID(), folder: URL, name: String) {
        self.id = id
        self.folder = folder
        self.name = name
    }
}

public struct SessionRef: Hashable, Codable, Sendable {
    public let engine: EngineID
    public let sessionID: String
    public let projectID: UUID

    public init(engine: EngineID, sessionID: String, projectID: UUID) {
        self.engine = engine
        self.sessionID = sessionID
        self.projectID = projectID
    }
}

public struct SidebarSession: Identifiable, Equatable, Sendable {
    /// The whole ref: one session file can be listed under two projects that share a history directory.
    public var id: SessionRef { ref }
    public let ref: SessionRef
    public let title: String
    public let updatedAt: Date

    public init(ref: SessionRef, title: String, updatedAt: Date) {
        self.ref = ref
        self.title = title
        self.updatedAt = updatedAt
    }
}

public struct SessionIsRunning: Error, Equatable {
    public init() {}
}

public enum SessionSwitch: Equatable, Sendable {
    case switched(SessionRef)
    /// Why not, for the user.
    case refused(String)
}

public struct SessionNoticeEvent: Sendable, Equatable {
    public let ref: SessionRef
    public let sessionTitle: String
    public let agentName: String
    public let notice: SessionNotice

    public init(ref: SessionRef, sessionTitle: String, agentName: String, notice: SessionNotice) {
        self.ref = ref
        self.sessionTitle = sessionTitle
        self.agentName = agentName
        self.notice = notice
    }
}

// See docs/notes/implementation-notes.md#workspace
@MainActor @Observable
public final class Workspace {
    public private(set) var projects: [Project]
    /// By project id, newest first.
    public private(set) var sessions: [UUID: [SidebarSession]] = [:]
    public var selection: SessionRef? {
        didSet {
            guard selection != oldValue else { return }
            if selection != nil { notifiedSelection = nil }
            save()
            dropUnstartedControllers()
        }
    }

    private struct SessionKey: Hashable {
        let engine: EngineID
        let sessionID: String

        init(_ ref: SessionRef) {
            engine = ref.engine
            sessionID = ref.sessionID
        }
    }

    @MainActor private struct Hosted {
        let controller: SessionController
        let ref: SessionRef
        let createdAt: Date
        let fromHistory: Bool
        let historyLoaded: Task<Void, Never>?
        /// Its engine has listed it since the controller was made.
        var wasListed = false

        var isLive: Bool { !fromHistory || !controller.isIdle }
        var hasFinished: Bool { !controller.isIdle && !controller.mayHaveProcess }
        var isUnused: Bool { fromHistory && controller.isIdle && !controller.hasUnsentMessages }
        /// Nothing the agent could have saved. A history load that failed also shows no message, so it doesn't count.
        var isBlank: Bool { !fromHistory && !wasListed && controller.model.items.isEmpty }
    }

    /// Models app-wide; bundled until a session reports some. Commands here are the bundled ones.
    public private(set) var catalogs: [EngineID: EngineCatalog] = [:]
    /// Newest first.
    public private(set) var recentFolders: [URL]
    // See docs/notes/implementation-notes.md#plan-usage
    public private(set) var planUsage: [EngineID: PlanUsage] = [:]
    /// One sentence per agent the user should know about its installed CLI.
    public private(set) var advisories: [EngineID: String] = [:]
    public private(set) var installations: [EngineID: EngineInstallation] = [:]
    public private(set) var driftEntries: [DriftEntry] = []
    private let drift: DriftRecorder?
    @ObservationIgnored public var onNotice: ((SessionNoticeEvent) -> Void)?

    @ObservationIgnored let engines: [EngineID: any AgentEngine]
    @ObservationIgnored let engineOrder: [EngineID]
    /// The engine of the session a message was last sent in; kept even when that engine is not registered.
    private var lastUsedEngine: EngineID?
    // See docs/notes/implementation-notes.md#agent-assigned-session-ids
    @ObservationIgnored private var aliases: [String: String] {
        didSet { shuttleIDs = Self.reversed(aliases) }
    }
    @ObservationIgnored private var shuttleIDs: [String: String]
    @ObservationIgnored private let store: WorkspaceStore
    @ObservationIgnored private let catalogStore: CatalogStore
    /// By engine, then folder key.
    private var folderCommands: [EngineID: [String: [SlashCommand]]] = [:]
    @ObservationIgnored private var sessionSettings: [String: SessionSettings]
    /// By raw engine id, those of engines this build does not have included.
    private var sessionDefaults: [String: SessionDefaults]
    @ObservationIgnored private let now: @Sendable () -> Date
    private var titles: [String: String]
    @ObservationIgnored private var undone: [String: Set<UUID>]
    /// No entry until the engine has listed the project; see docs/notes/implementation-notes.md#workspace
    var summaries: [ListingKey: [SessionSummary]] = [:]
    private var controllers: [SessionKey: Hosted] = [:]
    private var deletingSessionIDs: Set<String> = []
    /// Dropped controllers whose close has not finished, still reached by `terminateAllNow()`.
    @ObservationIgnored private var closing: [ObjectIdentifier: SessionController] = [:]
    @ObservationIgnored var refreshGenerations: [ListingKey: Int] = [:]
    /// Checked against its engine's first listing of its project; see docs/notes/implementation-notes.md#workspace
    @ObservationIgnored private var restoredSelection: SessionRef?
    /// Waits for its engine's first listing of its project; see docs/notes/implementation-notes.md#notifications
    @ObservationIgnored private var notifiedSelection: SessionRef?
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored var isWatchingHistory = false
    @ObservationIgnored var historyWatcher: HistoryWatcher?
    /// Canonical paths.
    @ObservationIgnored var historyDirectories: [ListingKey: [String]] = [:]
    @ObservationIgnored var watchedHistoryDirectories: [String] = []
    @ObservationIgnored var historyDirectoryUpdate: Task<Void, Never>?
    @ObservationIgnored var scheduledHistoryRefreshes: [EngineID: ScheduledRefresh] = [:]
    @ObservationIgnored private let activityStore: ActivityStore
    /// Readings for engines this build does not have, kept so a save does not erase them.
    @ObservationIgnored private var otherEnginesUsage: [String: PlanUsage] = [:]
    /// Catalogs of engines this build does not have, kept so a save does not erase them.
    @ObservationIgnored private var otherEnginesCatalogs: [String: StoredCatalog] = [:]
    @ObservationIgnored private var taskSaves: [SessionKey: TaskSave] = [:]
    /// History controllers whose saved list is not merged yet; their lists are not written until it is.
    @ObservationIgnored private var restoringTasks: Set<SessionKey> = []
    /// For tests.
    @ObservationIgnored var taskSaveSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    @ObservationIgnored private var idleShutdown: Task<Void, Never>?

    /// One engine's listing of one project.
    struct ListingKey: Hashable {
        let project: UUID
        let engine: EngineID
    }

    struct ScheduledRefresh {
        var projects: Set<UUID>
        let wait: Task<Void, Never>
    }

    private struct TaskSave {
        var isDirty = false
        var cooldown: Task<Void, Never>?
    }

    public init(engines: [any AgentEngine], storage: URL, now: @escaping @Sendable () -> Date = Date.init,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                drift: DriftRecorder? = nil) {
        self.drift = drift
        var byID: [EngineID: any AgentEngine] = [:]
        var order: [EngineID] = []
        for engine in engines where byID[engine.descriptor.id] == nil {
            byID[engine.descriptor.id] = engine
            order.append(engine.descriptor.id)
        }
        self.engines = byID
        engineOrder = order
        self.store = WorkspaceStore(storage: storage)
        self.catalogStore = CatalogStore(storage: storage)
        self.activityStore = ActivityStore(storage: storage)
        self.now = now
        self.sleep = sleep
        let state = store.load()
        projects = state.projects
        titles = state.titles
        undone = state.undone.mapValues(Set.init)
        sessionSettings = state.sessionSettings
        sessionDefaults = state.defaults
        recentFolders = state.recentFolders
        aliases = state.aliases
        shuttleIDs = Self.reversed(state.aliases)
        lastUsedEngine = state.lastUsedEngine
        loadCatalogs()
        var usage = activityStore.loadUsage()
        for id in byID.keys { planUsage[id] = usage.removeValue(forKey: id.rawValue) }
        otherEnginesUsage = usage
        if let selection = state.selection, state.projects.contains(where: { $0.id == selection.projectID }),
           byID[selection.engine] != nil {
            self.selection = selection
            restoredSelection = selection
        }
        rebuildSessions()
    }

    // MARK: - Projects

    public func addProject(_ folder: URL) -> Project {
        let folder = folder.standardizedFileURL
        if let existing = projects.first(where: { Self.samePath($0.folder, folder) }) { return existing }
        let project = Project(folder: folder, name: folder.lastPathComponent)
        projects.append(project)
        save()
        rebuildSessions()
        resolveHistoryDirectories(of: [project.id], engines: engineOrder)
        return project
    }

    public func canRemoveProject(_ id: UUID) -> Bool {
        !controllers.values.contains { $0.ref.projectID == id && $0.controller.isBusy }
    }

    public func removeProject(_ id: UUID) async throws {
        guard projects.contains(where: { $0.id == id }) else { return }
        guard canRemoveProject(id) else { throw SessionIsRunning() }
        let matching = controllers.filter { $0.value.ref.projectID == id }
        for key in matching.keys {
            saveTasksNow(key)
            controllers[key] = nil
        }
        let closes = beginClosing(matching.values.map(\.controller))
        projects.removeAll { $0.id == id }
        summaries = summaries.filter { $0.key.project != id }
        refreshGenerations = refreshGenerations.filter { $0.key.project != id }
        forgetHistoryDirectories(of: id)
        if selection?.projectID == id { selection = nil }
        dropUnstartedControllers()
        save()
        rebuildSessions()
        await closes.value
    }

    // MARK: - Sessions

    // See docs/notes/implementation-notes.md#session-defaults
    public func newSession(in projectID: UUID, engine: EngineID) -> SessionRef {
        startSession(in: projectID, engine: engine, settings: startingSettings(for: engine, in: projectID))
    }

    /// Same folder and settings, for a fresh conversation.
    public func newSession(like ref: SessionRef) -> SessionRef {
        startSession(in: ref.projectID, engine: ref.engine, settings: settingsToCopy(of: ref))
    }

    // See docs/notes/implementation-notes.md#workspace
    public func changeFolder(of ref: SessionRef, to folder: URL) -> SessionSwitch {
        let isNewProject = !projects.contains { Self.samePath($0.folder, folder.standardizedFileURL) }
        let project = addProject(folder)
        if isNewProject { Task { await refresh(projects: [project.id]) } }
        noteFolderUsed(project.folder)
        guard project.id != ref.projectID else {
            return .refused("This session is already in \(project.folder.lastPathComponent).")
        }
        var settings = settingsToCopy(of: ref)
        settings.extraFolders.removeAll { FolderPath.key($0) == FolderPath.key(project.folder) }
        let new = startSession(in: project.id, engine: ref.engine, settings: settings)
        if let hosted = controllers[SessionKey(ref)], !hosted.fromHistory, !hasSavedHistory(ref),
           !hosted.controller.isBusy {
            forgetUnsaved(ref)
        }
        selection = new
        return .switched(new)
    }

    // See docs/notes/implementation-notes.md#one-agent-per-session
    public func changeEngine(of ref: SessionRef, to engine: EngineID, model: String) -> SessionSwitch {
        guard engine != ref.engine else { return .switched(ref) }
        guard engines[engine] != nil else { return .refused("That agent is not available.") }
        guard let hosted = controllers[SessionKey(ref)], !hosted.fromHistory, !hasSavedHistory(ref) else {
            return .refused("This session already has messages. Start a new session to use another agent.")
        }
        guard !hosted.controller.isBusy else {
            return .refused("Wait for the session to finish, then switch.")
        }
        var settings = startingSettings(for: engine, in: ref.projectID, model: model)
        settings.extraFolders = self.settings(of: ref).extraFolders
        let new = startSession(in: ref.projectID, engine: engine, settings: settings)
        forgetUnsaved(ref)
        selection = new
        noteEngineUsed(engine)
        return .switched(new)
    }

    public func noteFolderUsed(_ folder: URL) {
        let folder = folder.standardizedFileURL
        var folders = recentFolders.filter { FolderPath.key($0) != FolderPath.key(folder) }
        folders.insert(folder, at: 0)
        recentFolders = Array(folders.prefix(Self.recentFolderLimit))
        save()
    }

    /// Per-folder commands when a session in that folder has reported them.
    public func catalog(for engine: EngineID, folder: URL?) -> EngineCatalog {
        let base = catalogs[engine] ?? engines[engine]?.descriptor.bundledCatalog ?? .empty
        guard let folder, let commands = folderCommands[engine]?[FolderPath.key(folder)] else { return base }
        return EngineCatalog(current: base.current, more: base.more, commands: commands,
                             permissionModes: base.permissionModes)
    }

    public func controller(for ref: SessionRef) async -> SessionController {
        let (agent, folder) = resolve(ref)
        if let hosted = controllers[SessionKey(ref)] {
            let inFolder = Self.samePath(hosted.controller.request.folder, folder)
            if (hosted.hasFinished && isListed(ref)) || (hosted.isUnused && !inFolder) {
                saveTasksNow(SessionKey(ref))
                hosted.controller.beginClose()
                controllers[SessionKey(ref)] = nil
            } else if !inFolder {
                return await openElsewhere(ref, agent: agent, folder: folder, hostedIn: hosted.ref.projectID)
            } else {
                await hosted.historyLoaded?.value
                return hosted.controller
            }
        }
        let request = (sessionSettings[ref.sessionID] ?? SessionSettings())
            .request(folder: folder, resumeSessionID: agentSessionID(of: ref))
        let controller = SessionController(engine: agent, request: request, now: now)
        if deletingSessionIDs.contains(ref.sessionID) {
            controller.beginClose()
            return controller
        }
        observe(controller, ref: ref)
        let undoneMessages = undone[ref.sessionID] ?? []
        restoringTasks.insert(SessionKey(ref))
        let store = activityStore
        let historyLoaded = Task {
            await controller.loadHistory(undone: undoneMessages)
            controller.model.restoreTasks(await store.tasks(of: ref.sessionID))
            self.tasksRestored(controller, ref: ref)
        }
        controllers[SessionKey(ref)] = Hosted(controller: controller, ref: ref, createdAt: now(), fromHistory: true,
                                              historyLoaded: historyLoaded)
        await historyLoaded.value
        return controller
    }

    /// See docs/notes/implementation-notes.md#notifications
    public func selectNotified(_ ref: SessionRef) {
        guard projects.contains(where: { $0.id == ref.projectID }) else { return }
        if isHostedOrListed(ref) {
            selection = ref
        } else if summaries[ListingKey(ref)] == nil {
            notifiedSelection = ref
        }
    }

    public func isRunning(_ ref: SessionRef) -> Bool {
        guard let model = controllers[SessionKey(ref)]?.controller.model else { return false }
        return model.isTurnRunning || model.tasks.contains { $0.status == .running }
    }

    public func rename(_ ref: SessionRef, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        titles[ref.sessionID] = trimmed.isEmpty ? nil : trimmed
        save()
        rebuildSessions()
    }

    /// False for a session the engine does not list and whose controller holds no message yet.
    public func hasSavedHistory(_ ref: SessionRef) -> Bool {
        isListed(ref) || controllers[SessionKey(ref)]?.controller.model.items.isEmpty == false
    }

    public func isDeleting(_ ref: SessionRef) -> Bool {
        deletingSessionIDs.contains(ref.sessionID)
    }

    public func canDelete(_ ref: SessionRef) -> Bool {
        !deletingSessionIDs.contains(ref.sessionID)
            && !controllers.contains { $0.key.sessionID == ref.sessionID && $0.value.controller.isBusy }
    }

    // See docs/notes/implementation-notes.md#workspace
    public func delete(_ ref: SessionRef) async throws {
        guard canDelete(ref) else { throw SessionIsRunning() }
        deletingSessionIDs.insert(ref.sessionID)
        defer { deletingSessionIDs.remove(ref.sessionID) }
        let (agent, folder) = resolve(ref)
        let agentID = agentSessionID(of: ref)
        let itemsBefore = hostedItemCount(ref.sessionID)
        let isBlank = controllers[SessionKey(ref)]?.isBlank ?? false
        let isListed = isBlank ? false : try await agent.sessions(in: folder).contains { $0.id == agentID }

        let matching = controllers.filter { $0.key.sessionID == ref.sessionID }
        guard !matching.values.contains(where: { $0.controller.isBusy }),
              isListed || hostedItemCount(ref.sessionID) == itemsBefore else { throw SessionIsRunning() }
        for key in matching.keys {
            saveTasksNow(key)
            controllers[key] = nil
        }
        await beginClosing(matching.values.map(\.controller)).value

        do {
            if isListed {
                if hasProcess(ref.sessionID) { throw SessionIsRunning() }
                try await agent.deleteSession(agentID, in: folder)
            }
        } catch {
            rebuildSessions()
            throw error
        }
        titles[ref.sessionID] = nil
        undone[ref.sessionID] = nil
        sessionSettings[ref.sessionID] = nil
        aliases[ref.sessionID] = nil
        activityStore.removeTasks(of: ref.sessionID)
        for key in summaries.keys where key.engine == ref.engine {
            summaries[key]?.removeAll { $0.id == agentID }
        }
        if selection?.sessionID == ref.sessionID { selection = nil }
        save()
        rebuildSessions()
        await refresh()
    }

    public func filtered(_ query: String) -> [UUID: [SidebarSession]] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return sessions }
        var found: [UUID: [SidebarSession]] = [:]
        for (projectID, list) in sessions {
            let matches = list.filter { session in terms.allSatisfy { session.title.localizedStandardContains($0) } }
            if !matches.isEmpty { found[projectID] = matches }
        }
        return found
    }

    // See docs/notes/implementation-notes.md#quitting-the-app
    public func terminateAllNow() {
        stopIdleShutdown()
        for key in Array(taskSaves.keys) { saveTasksNow(key, dropping: false) }
        for hosted in controllers.values { hosted.controller.terminateNow() }
        for controller in closing.values { controller.terminateNow() }
        activityStore.writtenNow()
    }

    public var runningWorkCount: Int {
        controllers.values.reduce(0) { $0 + $1.controller.model.runningWorkCount }
    }

    /// A closed controller showing the transcript; nil when the engine can't read it.
    public func transcriptController(for output: TaskOutput, of ref: SessionRef) async -> SessionController? {
        let (agent, folder) = resolve(ref)
        guard let entries = try? await agent.transcript(output) else { return nil }
        return SessionController.readOnly(engine: agent, folder: folder, entries: entries)
    }

    // MARK: - Engines

    /// In registration order.
    public var engineDescriptors: [EngineDescriptor] {
        engineOrder.compactMap { engines[$0]?.descriptor }
    }

    /// The engine of the session a message was last sent in, else the first registered.
    public var newSessionEngine: EngineID {
        if let lastUsedEngine, engines[lastUsedEngine] != nil { return lastUsedEngine }
        return engineOrder.first ?? lastUsedEngine ?? EngineID(rawValue: "")
    }

    /// The id the agent knows the session by.
    func agentSessionID(of ref: SessionRef) -> String {
        aliases[ref.sessionID] ?? ref.sessionID
    }

    // See docs/notes/implementation-notes.md#catalog
    public func refreshCatalogs() async {
        let selected = selection.flatMap { ref in projects.first { $0.id == ref.projectID } }
        let folder = selected?.folder ?? projects.first?.folder ?? FileManager.default.homeDirectoryForCurrentUser
        let asked = engineOrder.compactMap { engines[$0] }
        async let advisories = Self.advisories(of: asked)
        async let installations = Self.installations(of: asked)
        let reported = await withTaskGroup(of: (EngineID, EngineCatalog?).self) { group in
            for engine in asked {
                group.addTask { (engine.descriptor.id, try? await engine.catalog(in: folder)) }
            }
            var reported: [EngineID: EngineCatalog] = [:]
            for await (id, catalog) in group { reported[id] = catalog }
            return reported
        }
        for id in engineOrder {
            guard let catalog = reported[id], !Self.isEmpty(catalog) else { continue }
            noteCatalog(catalog, engine: id, folder: folder)
        }
        self.advisories = await advisories
        self.installations = await installations
    }

    /// The CLI readings alone: cheap enough to take whenever Settings is looked at, so an upgrade shows at once.
    public func refreshInstallations() async {
        let asked = engineOrder.compactMap { engines[$0] }
        async let advisories = Self.advisories(of: asked)
        async let installations = Self.installations(of: asked)
        self.advisories = await advisories
        self.installations = await installations
    }

    /// Reads the drift record as it is now; the engines write to it as they go.
    public func refreshDrift() {
        driftEntries = drift?.entries() ?? []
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

    // See docs/notes/implementation-notes.md#session-defaults
    public func defaults(for engine: EngineID) -> SessionDefaults {
        sessionDefaults[engine.rawValue] ?? SessionDefaults()
    }

    public func setDefaults(_ defaults: SessionDefaults, for engine: EngineID) {
        guard defaults != self.defaults(for: engine) else { return }
        sessionDefaults[engine.rawValue] = defaults == SessionDefaults() ? nil : defaults
        save()
    }

    /// `model` is the one the user picked, nil when none was.
    private func startingSettings(for engine: EngineID, in projectID: UUID, model picked: String? = nil)
        -> SessionSettings {
        let defaults = defaults(for: engine)
        let catalog = catalog(for: engine, folder: projects.first { $0.id == projectID }?.folder)
        let offered = defaults.model.flatMap { !catalog.hasModels || catalog.lists(model: $0) ? $0 : nil }
        let model = picked ?? offered
        let effort = defaults.effort.flatMap { catalog.effortLevels(forModel: model).contains($0) ? $0 : nil }
        let lacksFast = catalog.model(matching: model)?.supportsFast == false
        return SessionSettings(model: model, effort: effort, permissionMode: defaults.permissionMode,
                               fastMode: defaults.fastMode == true && lacksFast ? nil : defaults.fastMode)
    }

    private func noteEngineUsed(_ engine: EngineID) {
        guard lastUsedEngine != engine else { return }
        lastUsedEngine = engine
        save()
    }

    private func noteSessionStarted(_ agentID: String, of ref: SessionRef) {
        let alias = agentID == ref.sessionID ? nil : agentID
        guard aliases[ref.sessionID] != alias else { return }
        aliases[ref.sessionID] = alias
        save()
        rebuildSessions()
    }

    /// Agent id to Shuttle id; of two ids aliased to one agent id, the first in sorted order wins.
    private static func reversed(_ aliases: [String: String]) -> [String: String] {
        var reversed: [String: String] = [:]
        for (sessionID, agentID) in aliases.sorted(by: { $0.key < $1.key }) where reversed[agentID] == nil {
            reversed[agentID] = sessionID
        }
        return reversed
    }

    // MARK: - Idle shutdown

    // See docs/notes/implementation-notes.md#idle-shutdown
    public func startIdleShutdown(after limit: Duration, checkEvery interval: Duration) {
        idleShutdown?.cancel()
        let sleep = sleep
        idleShutdown = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                await suspendIdleSessions(idleFor: limit)
            }
        }
    }

    public func stopIdleShutdown() {
        idleShutdown?.cancel()
        idleShutdown = nil
    }

    private func suspendIdleSessions(idleFor limit: Duration) async {
        let now = now()
        let seconds = Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
        let idle = controllers.filter { _, hosted in
            hosted.controller.canSuspend && now.timeIntervalSince(hosted.controller.lastActivityAt) >= seconds
        }
        let suspends = idle.map { key, hosted in
            saveTasksNow(key, dropping: false)
            return Task { await hosted.controller.suspend() }
        }
        for suspend in suspends { _ = await suspend.value }
    }

    // MARK: - Private

    private func resolve(_ ref: SessionRef) -> (any AgentEngine, URL) {
        guard let engine = engines[ref.engine], let project = projects.first(where: { $0.id == ref.projectID }) else {
            return (UnavailableEngine(id: ref.engine), FileManager.default.homeDirectoryForCurrentUser)
        }
        return (engine, project.folder)
    }

    /// Closes start before this returns; the task finishes when they all have.
    private func beginClosing(_ dropped: [SessionController]) -> Task<Void, Never> {
        let closes = dropped.map { $0.beginClose() }
        for controller in dropped { closing[ObjectIdentifier(controller)] = controller }
        return Task {
            for close in closes { await close.value }
            for controller in dropped { self.closing[ObjectIdentifier(controller)] = nil }
        }
    }

    private func hostedItemCount(_ sessionID: String) -> Int {
        controllers.reduce(0) { $0 + ($1.key.sessionID == sessionID ? $1.value.controller.model.items.count : 0) }
    }

    private func hasProcess(_ sessionID: String) -> Bool {
        controllers.contains { $0.key.sessionID == sessionID && $0.value.controller.mayHaveProcess }
    }

    private func isListed(_ ref: SessionRef) -> Bool {
        let agentID = agentSessionID(of: ref)
        return summaries[ListingKey(ref)]?.contains { $0.id == agentID } ?? false
    }

    private func startSession(in projectID: UUID, engine: EngineID, settings: SessionSettings) -> SessionRef {
        let ref = SessionRef(engine: engine, sessionID: UUID().uuidString.lowercased(), projectID: projectID)
        let (agent, folder) = resolve(ref)
        let request = settings.request(folder: folder, newSessionID: ref.sessionID)
        let controller = SessionController(engine: agent, request: request, now: now)
        observe(controller, ref: ref)
        controllers[SessionKey(ref)] = Hosted(controller: controller, ref: ref, createdAt: now(), fromHistory: false,
                                              historyLoaded: nil)
        controller.beginStart()
        rebuildSessions()
        return ref
    }

    private func settings(of ref: SessionRef) -> SessionSettings {
        if let hosted = controllers[SessionKey(ref)] {
            return SessionSettings(hosted.controller.requestWithQueuedSettings)
        }
        return sessionSettings[ref.sessionID] ?? SessionSettings()
    }

    // See docs/notes/implementation-notes.md#session-defaults
    private func settingsToCopy(of ref: SessionRef) -> SessionSettings {
        var settings = settings(of: ref)
        if settings.permissionMode == nil, let answer = controllers[SessionKey(ref)]?.controller.resumeAnswer {
            settings.permissionMode = answer.permissionMode
            settings.previousPermissionMode = answer.previousPermissionMode
        }
        settings.permissionMode = settings.permissionMode ?? defaults(for: ref.engine).permissionMode
        settings.droppedFolders = []
        return settings
    }

    /// A session that never saved a message leaves the sidebar with its metadata; its process is closed.
    private func forgetUnsaved(_ ref: SessionRef) {
        taskSaves.removeValue(forKey: SessionKey(ref))?.cooldown?.cancel()
        if let hosted = controllers.removeValue(forKey: SessionKey(ref)) {
            _ = beginClosing([hosted.controller])
        }
        activityStore.removeTasks(of: ref.sessionID)
        titles[ref.sessionID] = nil
        undone[ref.sessionID] = nil
        sessionSettings[ref.sessionID] = nil
        aliases[ref.sessionID] = nil
        if selection?.sessionID == ref.sessionID { selection = nil }
        save()
        rebuildSessions()
    }

    private func observe(_ controller: SessionController, ref: SessionRef) {
        let sessionID = ref.sessionID
        controller.model.catalog = catalog(for: ref.engine, folder: controller.request.folder)
        controller.onUndone = { [weak self] messageIDs in
            guard let self else { return }
            undone[sessionID, default: []].formUnion(messageIDs)
            save()
        }
        controller.onTurnEnded = { [weak self] in
            Task { await self?.refresh() }
        }
        controller.onRequestChanged = { [weak self, weak controller] request in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            storeSettings(of: sessionID, from: request)
        }
        controller.onFirstSend = { [weak self, weak controller] in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            storeSettings(of: sessionID, from: controller.request)
            noteFolderUsed(controller.request.folder)
        }
        controller.onSend = { [weak self, weak controller] in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            noteEngineUsed(ref.engine)
        }
        controller.onSessionStarted = { [weak self, weak controller] agentID in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            noteSessionStarted(agentID, of: ref)
        }
        controller.onCatalog = { [weak self, weak controller] catalog in
            guard let self, let controller else { return }
            noteCatalog(catalog, engine: ref.engine, folder: controller.request.folder)
        }
        controller.onPlanUsage = { [weak self] usage in
            self?.notePlanUsage(usage, engine: ref.engine)
        }
        controller.onTasksChanged = { [weak self, weak controller] in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            tasksChanged(SessionKey(ref))
        }
        controller.onNotice = { [weak self, weak controller] notice in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            onNotice?(SessionNoticeEvent(ref: ref, sessionTitle: title(of: ref), agentName: controller.agentName,
                                         notice: notice))
        }
    }

    private func title(of ref: SessionRef) -> String {
        sessions[ref.projectID]?.first { $0.ref == ref }?.title ?? titles[ref.sessionID] ?? "New session"
    }

    /// False once the controller was dropped, so a late change never brings back a forgotten session's settings.
    private func hosts(_ controller: SessionController, as ref: SessionRef) -> Bool {
        controllers[SessionKey(ref)]?.controller === controller
    }

    private func storeSettings(of sessionID: String, from request: SessionRequest) {
        let settings = SessionSettings(request)
        let stored = settings == SessionSettings() ? nil : settings
        guard sessionSettings[sessionID] != stored else { return }
        sessionSettings[sessionID] = stored
        save()
    }

    // MARK: - Plan usage and saved task lists

    private func notePlanUsage(_ usage: PlanUsage, engine: EngineID) {
        let merged = usage.merged(onto: planUsage[engine])
        guard merged != planUsage[engine] else { return }
        planUsage[engine] = merged
        var stored = otherEnginesUsage
        for (id, usage) in planUsage { stored[id.rawValue] = usage }
        activityStore.saveUsage(stored)
    }

    // See docs/notes/implementation-notes.md#saved-task-lists
    private func tasksChanged(_ key: SessionKey) {
        var save = taskSaves[key] ?? TaskSave()
        if restoringTasks.contains(key) || save.cooldown != nil {
            save.isDirty = true
        } else {
            writeTasks(key)
            save.cooldown = coolDown(key)
        }
        taskSaves[key] = save
    }

    private func coolDown(_ key: SessionKey) -> Task<Void, Never> {
        let sleep = taskSaveSleep
        return Task { [weak self] in
            try? await sleep(Self.taskSaveInterval)
            guard !Task.isCancelled, let self else { return }
            coolDownEnded(key)
        }
    }

    private func coolDownEnded(_ key: SessionKey) {
        guard var save = taskSaves[key] else { return }
        guard save.isDirty, controllers[key] != nil else {
            taskSaves[key] = nil
            return
        }
        writeTasks(key)
        save.isDirty = false
        save.cooldown = coolDown(key)
        taskSaves[key] = save
    }

    private func tasksRestored(_ controller: SessionController, ref: SessionRef) {
        let key = SessionKey(ref)
        guard hosts(controller, as: ref), restoringTasks.remove(key) != nil,
              var save = taskSaves[key], save.isDirty, save.cooldown == nil else { return }
        writeTasks(key)
        save.isDirty = false
        save.cooldown = coolDown(key)
        taskSaves[key] = save
    }

    /// Before a controller is suspended or dropped, and at quit: writes what its timer still holds.
    private func saveTasksNow(_ key: SessionKey, dropping: Bool = true) {
        let restoring = dropping ? restoringTasks.remove(key) != nil : restoringTasks.contains(key)
        guard let save = taskSaves.removeValue(forKey: key) else { return }
        save.cooldown?.cancel()
        guard save.isDirty else { return }
        writeTasks(key, mergingSaved: restoring)
    }

    /// `mergingSaved`: the saved rows are not in the model yet; see docs/notes/implementation-notes.md#saved-task-lists
    private func writeTasks(_ key: SessionKey, mergingSaved: Bool = false) {
        guard let hosted = controllers[key] else { return }
        var tasks = hosted.controller.model.tasks
        if mergingSaved {
            let present = Set(tasks.map(\.id))
            tasks += activityStore.tasksNow(of: key.sessionID).filter { !present.contains($0.id) }
        }
        activityStore.saveTasks(ActivityStore.kept(tasks), of: key.sessionID)
    }

    /// For tests.
    func hostedController(for ref: SessionRef) -> SessionController? {
        controllers[SessionKey(ref)]?.controller
    }

    /// For tests: `flushingPending` first writes the lists still waiting for their timer.
    func activityWritten(flushingPending: Bool = true) async {
        if flushingPending {
            for (key, save) in taskSaves where save.isDirty && !restoringTasks.contains(key) {
                writeTasks(key)
                taskSaves[key]?.isDirty = false
            }
        }
        await activityStore.written()
    }

    private static let taskSaveInterval: Duration = .seconds(1)

    // MARK: - Catalog

    private func loadCatalogs() {
        var stored = catalogStore.load()
        for (id, engine) in engines {
            let bundled = engine.descriptor.bundledCatalog
            let saved = stored.removeValue(forKey: id.rawValue)
            let models = saved.map(\.models).flatMap { $0.hasModels ? $0 : nil } ?? bundled
            let modes = saved.map(\.models.permissionModes).flatMap { $0.isEmpty ? nil : $0 } ?? bundled.permissionModes
            catalogs[id] = EngineCatalog(current: models.current, more: models.more, commands: bundled.commands,
                                         permissionModes: modes)
            folderCommands[id] = saved?.commands.mapValues { $0.map { Self.command($0, over: bundled) } } ?? [:]
        }
        otherEnginesCatalogs = stored
    }

    private func noteCatalog(_ catalog: EngineCatalog, engine: EngineID, folder: URL) {
        let bundled = engines[engine]?.descriptor.bundledCatalog ?? .empty
        let reported = catalog.filled(from: catalogs[engine] ?? bundled)
        let models = EngineCatalog(current: reported.current, more: reported.more, commands: bundled.commands,
                                   permissionModes: reported.permissionModes)
        let key = FolderPath.key(folder)
        guard catalogs[engine] != models || folderCommands[engine]?[key] != catalog.commands else { return }
        catalogs[engine] = models
        folderCommands[engine, default: [:]][key] = catalog.commands
        for hosted in controllers.values where hosted.ref.engine == engine && hosted.controller.isIdle {
            hosted.controller.model.catalog = self.catalog(for: engine, folder: hosted.controller.request.folder)
        }
        saveCatalogs()
    }

    // See docs/notes/implementation-notes.md#catalog
    private static func command(_ stored: StoredCommand, over bundled: EngineCatalog) -> SlashCommand {
        let command = stored.command
        guard command.action == nil,
              let action = bundled.commands.first(where: { $0.name == command.name })?.action else { return command }
        return SlashCommand(name: command.name, summary: command.summary, argumentHint: command.argumentHint,
                            aliases: command.aliases, isAvailable: command.isAvailable, action: action,
                            group: command.group)
    }

    private static func isEmpty(_ catalog: EngineCatalog) -> Bool {
        !catalog.hasModels && catalog.commands.isEmpty && catalog.permissionModes.isEmpty
    }

    private func saveCatalogs() {
        var stored = otherEnginesCatalogs
        for (id, catalog) in catalogs {
            var entry = StoredCatalog(models: catalog)
            entry.commands = (folderCommands[id] ?? [:]).mapValues { $0.map(StoredCommand.init) }
            stored[id.rawValue] = entry
        }
        catalogStore.save(stored)
    }

    /// Read-only: the session's process belongs to a controller made for another project's folder.
    private func openElsewhere(_ ref: SessionRef, agent: any AgentEngine, folder: URL,
                               hostedIn projectID: UUID) async -> SessionController {
        let request = SessionRequest(folder: folder, resumeSessionID: agentSessionID(of: ref))
        let controller = SessionController(engine: agent, request: request, now: now)
        await controller.loadHistory(undone: undone[ref.sessionID] ?? [])
        controller.beginClose()
        let name = projects.first { $0.id == projectID }?.name ?? "another project"
        controller.model.apply(.failure(message: "This session is open in \(name). Continue it there."))
        return controller
    }

    func dropRestoredSelectionIfGone() {
        guard let restored = restoredSelection, summaries[ListingKey(restored)] != nil else { return }
        restoredSelection = nil
        guard selection == restored, !isListed(restored), controllers[SessionKey(restored)]?.isLive != true else {
            return
        }
        selection = nil
    }

    func selectNotifiedOnceListed() {
        guard let notified = notifiedSelection, summaries[ListingKey(notified)] != nil else { return }
        notifiedSelection = nil
        if isHostedOrListed(notified) { selection = notified }
    }

    private func isHostedOrListed(_ ref: SessionRef) -> Bool {
        controllers[SessionKey(ref)] != nil || isListed(ref)
    }

    private func dropUnstartedControllers() {
        let selected = selection.map(SessionKey.init)
        for (key, hosted) in controllers where hosted.isUnused && key != selected {
            saveTasksNow(key)
            hosted.controller.beginClose()
            controllers[key] = nil
        }
    }

    func rebuildSessions() {
        var rebuilt: [UUID: [SidebarSession]] = [:]
        for project in projects {
            var listed: [SessionRef: SidebarSession] = [:]
            for engine in engineOrder {
                for summary in summaries[ListingKey(project: project.id, engine: engine)] ?? [] {
                    let sessionID = shuttleIDs[summary.id] ?? summary.id
                    let ref = SessionRef(engine: engine, sessionID: sessionID, projectID: project.id)
                    listed[ref] = SidebarSession(ref: ref, title: titles[sessionID] ?? summary.title,
                                                 updatedAt: summary.updatedAt)
                }
            }
            for (key, hosted) in controllers where !hosted.wasListed && listed[hosted.ref] != nil {
                controllers[key]?.wasListed = true
            }
            for hosted in controllers.values
            where hosted.ref.projectID == project.id && hosted.isLive && listed[hosted.ref] == nil {
                let title = titles[hosted.ref.sessionID] ?? "New session"
                listed[hosted.ref] = SidebarSession(ref: hosted.ref, title: title, updatedAt: hosted.createdAt)
            }
            rebuilt[project.id] = listed.values.sorted {
                ($0.updatedAt, $0.ref.sessionID) > ($1.updatedAt, $1.ref.sessionID)
            }
        }
        if rebuilt != sessions { sessions = rebuilt }
    }

    private func save() {
        var state = WorkspaceState()
        state.projects = projects
        state.titles = titles
        state.selection = selection
        state.undone = undone.mapValues { $0.sorted { $0.uuidString < $1.uuidString } }
        state.sessionSettings = sessionSettings
        state.defaults = sessionDefaults
        state.recentFolders = recentFolders
        state.aliases = aliases
        state.lastUsedEngine = lastUsedEngine
        store.save(state)
    }

    private static let recentFolderLimit = 8

    private static func samePath(_ a: URL, _ b: URL) -> Bool {
        FolderPath.key(a) == FolderPath.key(b)
    }
}

private extension Workspace.ListingKey {
    init(_ ref: SessionRef) {
        self.init(project: ref.projectID, engine: ref.engine)
    }
}

private extension EngineCatalog {
    /// By the exact id, as Settings offers it.
    func lists(model id: String) -> Bool {
        (current + more).contains { $0.id == id }
    }
}

/// Stands in for a session whose project or agent is no longer in the workspace.
private struct UnavailableEngine: AgentEngine {
    struct Unavailable: LocalizedError {
        var errorDescription: String? { "This session's project or agent is not available." }
    }

    let descriptor: EngineDescriptor

    init(id: EngineID) {
        descriptor = EngineDescriptor(
            id: id, displayName: id.rawValue, cliName: id.rawValue,
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             canUndoFiles: false, permissionModes: [], supportsFastMode: false,
                                             attachmentKinds: [], addsFoldersInPlace: false),
            bundledCatalog: .empty)
    }

    func availability() async -> EngineAvailability { .missing(cliName: descriptor.cliName) }
    func open(_ request: SessionRequest) async throws -> any LiveSession { throw Unavailable() }
    func sessions(in folders: [URL]) async throws -> [SessionSummary] { throw Unavailable() }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { throw Unavailable() }
    func deleteSession(_ sessionID: String, in folder: URL) async throws { throw Unavailable() }
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { throw Unavailable() }
    func catalog(in folder: URL) async throws -> EngineCatalog { throw Unavailable() }
}

enum FolderPath {
    /// Standardized, without a trailing slash, so a folder matches however its URL was made.
    static func key(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
