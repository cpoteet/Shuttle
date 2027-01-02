import Foundation
import Observation

public struct Project: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let folder: URL
    public var name: String
    // See docs/notes/implementation-notes.md#folder-threads
    public var thread: FolderThread?
    /// The repository's main folder, when `folder` is a worktree of it. Kept once the worktree is gone.
    public var mainFolder: URL?
    /// Set where the chosen name is the folder's own, which a worktree's label otherwise adds to.
    private var choseOwnName: Bool?

    public init(id: UUID = UUID(), folder: URL, name: String, thread: FolderThread? = nil, mainFolder: URL? = nil) {
        self.id = id
        self.folder = folder
        self.name = name
        self.thread = thread
        self.mainFolder = mainFolder
    }

    /// What the sidebar calls it; a worktree says whose it is.
    public var label: String { chosenName ?? ownLabel }

    /// nil while it has the folder's own name.
    public var chosenName: String? { choseOwnName == true || name != folder.lastPathComponent ? name : nil }

    private var ownLabel: String {
        let own = folder.lastPathComponent
        return mainFolder.map { "\($0.lastPathComponent) · \(own)" } ?? own
    }

    mutating func rename(to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let own = folder.lastPathComponent
        let isChosen = !trimmed.isEmpty && trimmed != ownLabel
        self.name = isChosen ? trimmed : own
        choseOwnName = isChosen && trimmed == own ? true : nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        folder = try container.decode(URL.self, forKey: .folder)
        name = try container.decode(String.self, forKey: .name)
        thread = try? container.decodeIfPresent(FolderThread.self, forKey: .thread)
        mainFolder = try? container.decodeIfPresent(URL.self, forKey: .mainFolder)
        choseOwnName = try? container.decodeIfPresent(Bool.self, forKey: .choseOwnName)
    }
}

extension Project {
    public static let noFolderID = UUID(uuidString: "00000000-0000-4000-8000-4E6F466F6C64")!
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
    /// The session it is shown under: always one of the same list that has no parent itself.
    public let parent: SessionRef?

    public init(ref: SessionRef, title: String, updatedAt: Date, parent: SessionRef? = nil) {
        self.ref = ref
        self.title = title
        self.updatedAt = updatedAt
        self.parent = parent
    }
}

/// A message to open a session at.
public struct ThreadTarget: Equatable, Sendable {
    public let ref: SessionRef
    /// A `ThreadItem`'s id.
    public let itemID: String
    /// Tells one request from the next for the same message.
    public let request: Int

    public init(ref: SessionRef, itemID: String, request: Int) {
        self.ref = ref
        self.itemID = itemID
        self.request = request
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
    /// The built-in section for sessions without a project folder; `folder` is only where they run.
    public let noFolder: Project
    /// How many projects are above it in the sidebar.
    private var noFolderIndex: Int
    /// By project id, newest first.
    public private(set) var sessions: [UUID: [SidebarSession]] = [:]
    public var selection: SessionRef? {
        didSet {
            guard selection != oldValue else { return }
            if selection != nil { notifiedSelection = nil }
            threadTarget = nil
            noteSelectedForNews()
            save()
            dropUnstartedControllers()
            noteViewed(keepingManual: false)
        }
    }
    /// Whether the user has the main window in front of them.
    @ObservationIgnored public var isInFront = false {
        didSet {
            if isInFront && !oldValue { noteViewed(keepingManual: true) }
            if noteLook() { save() }
        }
    }
    @ObservationIgnored var news: SessionNews
    // See docs/notes/implementation-notes.md#session-status
    var marks: [String: SessionMark]
    // See docs/notes/implementation-notes.md#who-started-a-session
    /// By session id, the sub-sessions Shuttle started. A change rebuilds the lists; `save()` keeps it.
    public internal(set) var links: [String: SessionLink] {
        didSet { if links != oldValue { rebuildSessions() } }
    }
    @ObservationIgnored var records: [EngineID: CompanionRecords] = [:] { didSet { companionRecordsChanged() } }
    @ObservationIgnored var recordReadings: [EngineID: Task<Void, Never>] = [:]
    @ObservationIgnored var recordsAskedAgain: Set<EngineID> = []
    /// How often `open(_:)` ran, since the session it opens may be selected already.
    public internal(set) var openCount = 0
    /// Where the selected session opens, until anything else is opened.
    public internal(set) var threadTarget: ThreadTarget?
    public internal(set) var trustQuestion: TrustQuestion?
    /// How often the selected session got another controller by itself.
    public internal(set) var controllerChanges = 0
    @ObservationIgnored private(set) var isTerminating = false
    // See docs/notes/implementation-notes.md#sub-sessions
    /// By parent, reports its agent hasn't been given.
    @ObservationIgnored var waitingReports: [String: [SessionReport]] = [:]
    /// Sub-sessions that owe their parent a report.
    @ObservationIgnored var owedReports: Set<String> = []
    /// By the family's top session: the brake holds these.
    public internal(set) var pausedFamilies: Set<String> = []
    @ObservationIgnored let familyWork = FamilyWork()
    /// By session id, for the thread that opens next.
    @ObservationIgnored var errorsToShow: [String: String] = [:]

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
        /// The controller's open that may run a CLI older than the installed one.
        var outdatedOpen: Int?

        var isOutdated: Bool { outdatedOpen == controller.openCount }
        var isLive: Bool { !fromHistory || !controller.isIdle }
        var hasFinished: Bool { !controller.isIdle && !controller.mayHaveProcess }
        var isUnused: Bool {
            fromHistory && (controller.isIdle && !controller.hasUnsentMessages || controller.isAhead)
        }
        /// Nothing the agent could have saved. A history load that failed also shows no message, so it doesn't count.
        var isBlank: Bool {
            !fromHistory && !wasListed && (controller.model.items.isEmpty || controller.isUnsentCopy)
        }
        /// Gone once the app quits.
        var isUnsaved: Bool { !fromHistory && !wasListed && controller.hasNothingSaved }
    }

    /// Models app-wide; bundled until a session reports some. Commands here are the bundled ones.
    public private(set) var catalogs: [EngineID: EngineCatalog] = [:]
    /// Newest first.
    public private(set) var recentFolders: [URL]
    // See docs/notes/implementation-notes.md#plan-usage
    public private(set) var planUsage: [EngineID: PlanUsage] = [:]
    /// One sentence per agent the user should know about its installed CLI.
    public internal(set) var advisories: [EngineID: String] = [:]
    public internal(set) var installations: [EngineID: EngineInstallation] = [:]
    /// What each agent uses for a new session where Settings has no choice; no entry when it couldn't be asked.
    public private(set) var defaultsInEffect: [EngineID: SessionDefaults] = [:]
    public private(set) var driftEntries: [DriftEntry] = []
    private let drift: DriftRecorder?
    @ObservationIgnored public var onNotice: ((SessionNoticeEvent) -> Void)?
    @ObservationIgnored public var onDeleted: ((SessionRef) -> Void)?

    /// The app moves the draft along.
    @ObservationIgnored public var onMoved: ((_ old: SessionRef, _ new: SessionRef) -> Void)?

    // See docs/notes/implementation-notes.md#agent-states-and-setup
    /// As shown: one the user wants to use anyway counts as unknown.
    public internal(set) var agentStates: [EngineID: AgentState] = [:]
    @ObservationIgnored var agentsUsedAnyway: Set<EngineID> = []
    /// Agents that aren't installed for Shuttle but have a copy it doesn't use.
    public internal(set) var copiesElsewhere: Set<EngineID> = []
    /// The checklist is up, until `finishSetup()`.
    public internal(set) var isSettingUp = false
    public internal(set) var setupsFinished = 0
    public internal(set) var agentSignIns: [EngineID: AgentSignInState] = [:]
    @ObservationIgnored var agentSignInTasks: [EngineID: Task<Void, Never>] = [:]
    /// Until the command and what it started are gone.
    @ObservationIgnored var agentSignInRuns: [EngineID: AgentSignInRun] = [:]
    @ObservationIgnored var agentSignInStops: [EngineID: Task<Void, Never>] = [:]
    /// Changed only by tests.
    @ObservationIgnored var agentSignInLimit: Duration = .seconds(600)
    /// The launch waits for the first answers, since no agent worked at the last one.
    var isAwaitingAgents = false
    @ObservationIgnored var hasLaunched = false
    @ObservationIgnored var isCheckingLaunch = false
    @ObservationIgnored var launchWaiters: [CheckedContinuation<Void, Never>] = []
    /// By number, so an older answer never replaces a newer one.
    @ObservationIgnored var stateChecks: [EngineID: (started: Int, shown: Int)] = [:]
    @ObservationIgnored var secondLooks: [EngineID: Task<Void, Never>] = [:]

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
    @ObservationIgnored private var savedState: WorkspaceState?
    /// By engine, then folder key.
    private var folderCommands: [EngineID: [String: [SlashCommand]]] = [:]
    @ObservationIgnored private var sessionSettings: [String: SessionSettings]
    /// By raw engine id, those of engines this build does not have included.
    private var sessionDefaults: [String: SessionDefaults]
    /// By raw engine id.
    var newSessionServers: [String: ToolServerChoices]
    @ObservationIgnored let toolServerStore: ToolServerStore
    /// Read from its file when first asked for, never at launch.
    @ObservationIgnored lazy var serverReadings = ToolServerReadings(known: toolServerStore.load())
    /// Goes up with each change of `serverReadings`, which the interface can't observe itself.
    var serverListVersion = 0
    var unreadServerLists: Set<ToolServerReadings.Place> = []
    var signIns: [EngineID: [String: ServerSignIn]] = [:]
    @ObservationIgnored var signInTasks: [ToolServerReadings.Place: Task<Void, Never>] = [:]
    @ObservationIgnored private var defaultsReadings: [EngineID: Task<Void, Never>] = [:]
    @ObservationIgnored var catalogReadings: [EngineID: Task<Void, Never>] = [:]
    @ObservationIgnored var catalogsAskedAt: [EngineID: Date] = [:]
    /// By number, so an older reading never replaces a newer one.
    @ObservationIgnored var installationReadings = (started: 0, shown: 0)
    /// The last version each CLI gave; nil until the first reading.
    @ObservationIgnored var cliVersions: [EngineID: CLIVersion]?
    // See docs/notes/implementation-notes.md#update-notice
    @ObservationIgnored let releases: HomebrewReleases?
    /// By Homebrew package name.
    var latestVersions: [String: String]
    @ObservationIgnored var updatesCheckedAt: Date?
    @ObservationIgnored var updateCheck: Task<Void, Never>?
    // See docs/notes/implementation-notes.md#shuttles-own-updates
    @ObservationIgnored let shuttleReleases: ShuttleReleases?
    var latestRelease: String?
    var releaseHiddenUntil: Date?
    @ObservationIgnored var releaseCheckedAt: Date?
    @ObservationIgnored var releaseCheck: Task<Void, Never>?
    @ObservationIgnored let now: @Sendable () -> Date
    var titles: [String: String]
    // See docs/notes/implementation-notes.md#session-titles
    @ObservationIgnored var generatedTitles: [String: String]
    @ObservationIgnored var titlesGivenUp: Set<String>
    /// No entry until the engine has listed the project; see docs/notes/implementation-notes.md#workspace
    var summaries: [ListingKey: [SessionSummary]] = [:]
    private var controllers: [SessionKey: Hosted] = [:]
    private var deletingSessionIDs: Set<String> = []
    /// Dropped controllers whose close has not finished, still reached by `terminateAllNow()`.
    /// By session, since a controller goes while its session is idle; kept until the app quits.
    @ObservationIgnored private var sideChats: [SessionKey: SideChat] = [:]
    @ObservationIgnored private var closing: [ObjectIdentifier: SessionController] = [:]
    @ObservationIgnored var refreshGenerations: [ListingKey: Int] = [:]
    /// Waits for its engine's first listing of its project; see docs/notes/implementation-notes.md#notifications
    @ObservationIgnored var notifiedSelection: SessionRef?
    /// Session ids; see docs/notes/implementation-notes.md#the-start-page
    var folderless: Set<String> = []
    @ObservationIgnored var starts: Set<String> = []
    /// The project a message was last sent in, also once it is removed.
    @ObservationIgnored private(set) var lastUsedProject: UUID?
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored var isWatchingHistory = false
    @ObservationIgnored var historyWatcher: HistoryWatcher?
    /// Canonical paths.
    @ObservationIgnored var historyDirectories: [ListingKey: [String]] = [:]
    @ObservationIgnored var watchedHistoryDirectories: [String] = []
    @ObservationIgnored var historyDirectoryUpdate: Task<Void, Never>?
    @ObservationIgnored var scheduledHistoryRefreshes: [EngineID: ScheduledRefresh] = [:]
    @ObservationIgnored private let activityStore: ActivityStore
    @ObservationIgnored private let shownPictures: ShownPictures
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
                drift: DriftRecorder? = nil, releases: HomebrewReleases? = nil,
                shuttleReleases: ShuttleReleases? = nil) {
        self.drift = drift
        self.releases = releases
        self.shuttleReleases = shuttleReleases
        var byID: [EngineID: any AgentEngine] = [:]
        var order: [EngineID] = []
        for engine in engines where byID[engine.descriptor.id] == nil {
            byID[engine.descriptor.id] = engine
            order.append(engine.descriptor.id)
        }
        self.engines = byID
        engineOrder = order
        // The real path, as the agents file history by; see docs/notes/implementation-notes.md#workspace
        let unresolved = storage.appending(path: "No Folder")
        let ownFolder = HistoryWatcher.canonicalPath(unresolved)
        noFolder = Project(id: Project.noFolderID, folder: URL(fileURLWithPath: ownFolder, isDirectory: true),
                           name: "No folder", thread: .navy)
        self.store = WorkspaceStore(storage: storage)
        self.catalogStore = CatalogStore(storage: storage)
        self.activityStore = ActivityStore(storage: storage)
        shownPictures = ShownPictures(storage: storage)
        shownPictures.removeUnopened(since: Date(timeIntervalSinceNow: -ShownPictures.longestUnopened))
        toolServerStore = ToolServerStore(storage: storage)
        self.now = now
        self.sleep = sleep
        let state = store.load()
        // As text: resolving could wait for a network volume at every launch.
        let own = [noFolder.folder, unresolved]
        let kept = state.projects.filter { project in !own.contains { Self.sameText($0, project.folder) } }
        projects = Self.givingThreads(to: kept)
        noFolderIndex = min(max(state.noFolderIndex, 0), kept.count)
        titles = state.titles
        generatedTitles = state.generatedTitles
        titlesGivenUp = state.titlesGivenUp
        marks = state.marks
        news = SessionNews(state, now: now())
        links = state.links
        sessionSettings = state.sessionSettings
        sessionDefaults = state.defaults
        newSessionServers = state.serverDefaults
        recentFolders = state.recentFolders.filter { folder in !own.contains { Self.sameText($0, folder) } }
        aliases = state.aliases
        shuttleIDs = Self.reversed(state.aliases)
        lastUsedEngine = state.lastUsedEngine
        lastUsedProject = state.lastUsedProject
        latestVersions = state.latestVersions
        updatesCheckedAt = state.updatesCheckedAt
        latestRelease = state.latestRelease
        releaseCheckedAt = state.releaseCheckedAt
        releaseHiddenUntil = state.releaseHiddenUntil
        for id in order { agentStates[id] = state.agentStates[id.rawValue] }
        agentsUsedAnyway = Set(order.filter { state.agentsUsedAnyway.contains($0.rawValue) })
        loadCatalogs()
        var usage = activityStore.loadUsage()
        for id in byID.keys { planUsage[id] = usage.removeValue(forKey: id.rawValue) }
        otherEnginesUsage = usage
        restoreReports(from: state)
        rebuildSessions()
        if projects != kept || state.newSince == nil { save() }
    }

    // MARK: - Projects

    private static func givingThreads(to projects: [Project]) -> [Project] {
        var projects = projects
        for index in projects.indices where projects[index].thread == nil {
            projects[index].thread = .leastUsed(in: projects.compactMap(\.thread))
        }
        return projects
    }

    /// What the sidebar lists, in its order.
    public var sections: [Project] { projects[..<noFolderIndex] + [noFolder] + projects[noFolderIndex...] }

    /// Without a `next`, to the end.
    public func moveSection(_ id: UUID, before next: UUID?) {
        guard id != next, let moved = sections.first(where: { $0.id == id }) else { return }
        var order = sections.filter { $0.id != id }
        if let next {
            guard let index = order.firstIndex(where: { $0.id == next }) else { return }
            order.insert(moved, at: index)
        } else {
            order.append(moved)
        }
        guard order != sections else { return }
        noFolderIndex = order.firstIndex { $0.id == Project.noFolderID } ?? 0
        projects = order.filter { $0.id != Project.noFolderID }
        save()
    }

    // See docs/notes/implementation-notes.md#folder-names
    public func renameProject(_ id: UUID, to name: String) {
        changeProject(id) { $0.rename(to: name) }
    }

    public func setThread(_ thread: FolderThread, of id: UUID) {
        changeProject(id) { $0.thread = thread }
    }

    private func changeProject(_ id: UUID, _ change: (inout Project) -> Void) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        var project = projects[index]
        change(&project)
        guard project != projects[index] else { return }
        projects[index] = project
        save()
    }

    public func isNoFolder(_ ref: SessionRef) -> Bool { ref.projectID == Project.noFolderID }

    public func addProject(_ folder: URL) -> Project {
        let folder = folder.standardizedFileURL
        let real = URL(fileURLWithPath: HistoryWatcher.canonicalPath(folder))
        if Self.sameText(real, noFolder.folder) { return noFolder }
        if let existing = projects.first(where: { Self.samePath($0.folder, folder) }) { return existing }
        let project = Project(folder: folder, name: folder.lastPathComponent,
                              thread: .leastUsed(in: projects.compactMap(\.thread)),
                              mainFolder: Self.mainFolder(of: folder))
        projects.append(project)
        save()
        rebuildSessions()
        resolveHistoryDirectories(of: [project.id], engines: engineOrder)
        return project
    }

    private nonisolated static func mainFolder(of folder: URL) -> URL? {
        GitCheckout(containing: folder).flatMap { $0.isWorktree && $0.isAt(folder) ? $0.main : nil }
    }

    // See docs/notes/implementation-notes.md#worktrees
    func noteWorktrees() async {
        let found = await Self.mainFolders(of: projects.map(\.folder))
        var changed = projects
        for index in changed.indices {
            if let main = found[changed[index].folder] { changed[index].mainFolder = main }
        }
        guard changed != projects else { return }
        projects = changed
        save()
    }

    /// No entry for a folder that is gone.
    @concurrent
    private nonisolated static func mainFolders(of folders: [URL]) async -> [URL: URL?] {
        folders.reduce(into: [:]) { found, folder in
            guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return }
            found[folder] = .some(mainFolder(of: folder))
        }
    }

    public func canRemoveProject(_ id: UUID) -> Bool {
        id != Project.noFolderID && !controllers.values.contains { $0.ref.projectID == id && $0.controller.isBusy }
    }

    public func removeProject(_ id: UUID) async throws {
        guard projects.contains(where: { $0.id == id }) else { return }
        guard canRemoveProject(id) else { throw SessionIsRunning() }
        let matching = controllers.filter { $0.value.ref.projectID == id }
        for key in matching.keys {
            saveTasksNow(key)
            controllers[key] = nil
            sideChats[key] = nil
        }
        let closes = beginClosing(matching.values.map(\.controller))
        let elsewhere = sessions.filter { $0.key != id }.values.joined().map(\.ref.sessionID)
        for sessionID in Set((sessions[id] ?? []).map(\.ref.sessionID)).subtracting(elsewhere) {
            marks[sessionID] = nil
        }
        if let index = projects.firstIndex(where: { $0.id == id }) {
            if index < noFolderIndex { noFolderIndex -= 1 }
            projects.remove(at: index)
        }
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
        guard isShown(ref.engine) || !isShown(newSessionEngine) else {
            return newSession(in: ref.projectID, engine: newSessionEngine)
        }
        let new = startSession(in: ref.projectID, engine: ref.engine,
                               settings: settingsForFreshStart(from: ref))
        if needsFolder(ref) { folderless.insert(new.sessionID) }
        return new
    }

    /// A session of its own that starts with everything said in `ref`, in the same folder and settings.
    // See docs/notes/implementation-notes.md#side-chat
    public func copySession(_ ref: SessionRef, title: String) -> SessionRef {
        let new = makeCopy(of: ref)
        rename(new, to: title)
        show(copy: new, of: ref)
        return new
    }

    func show(copy new: SessionRef, of ref: SessionRef) {
        if needsFolder(ref) { folderless.insert(new.sessionID) }
        selection = new
    }

    /// `loaded` runs once the copied part is in the thread, before the copy opens.
    func makeCopy(of ref: SessionRef, endingBefore cut: UUID? = nil, isEmpty: Bool = false,
                  loaded: @escaping (SessionRef, SessionController) -> Void = { _, _ in }) -> SessionRef {
        let settings = settingsInForce(of: ref)
        let new = SessionRef(engine: ref.engine, sessionID: UUID().uuidString.lowercased(), projectID: ref.projectID)
        let (agent, folder) = resolve(new)
        var request = landed(settings.request(folder: folder, newSessionID: new.sessionID), as: new)
        request.copiedSessionID = agentSessionID(of: ref)
        request.copyEndsBefore = cut
        var copyEnd: UUID?
        // The agent has saved nothing of an unsent copy to copy from.
        if cut != nil || links[ref.sessionID]?.fork != nil, let source = controllers[SessionKey(ref)]?.controller,
           source.isUnsentCopy {
            request.copiedSessionID = source.request.copiedSessionID
            request.copyEndsBefore = cut ?? source.request.copyEndsBefore
            if cut == nil { copyEnd = source.copyEnd }
        }
        if isEmpty { request.copiedSessionID = nil }
        let controller = SessionController(engine: agent, request: request, now: now)
        controller.copyEnd = copyEnd
        observe(controller, ref: new)
        let historyLoaded = Task {
            await controller.loadHistory()
            loaded(new, controller)
            if self.opensProcesses(of: new.engine) { controller.beginStart() } else { self.settleBlankSessions() }
        }
        controllers[SessionKey(new)] = Hosted(controller: controller, ref: new, createdAt: now(), fromHistory: false,
                                              historyLoaded: historyLoaded)
        return new
    }

    func listedSummary(of ref: SessionRef) -> SessionSummary? {
        let agentID = agentSessionID(of: ref)
        return summaries[ListingKey(ref)]?.first { $0.id == agentID }
    }

    private func settingsInForce(of ref: SessionRef) -> SessionSettings {
        var settings = settingsToCopy(of: ref)
        if let source = controllers[SessionKey(ref)]?.controller {
            settings.model = settings.model ?? source.model.model
            settings.effort = settings.effort ?? source.model.effort
            settings.permissionMode = source.permissionMode ?? settings.permissionMode
        }
        return settings
    }

    /// In `parent`'s folder and settings, linked and named before it opens. The selection stays.
    func startSubSession(of parent: SessionRef, title: String, model: String?) -> SessionRef {
        var settings = settingsInForce(of: parent)
        if let model {
            let folder = sections.first { $0.id == parent.projectID }?.folder
            let option = catalog(for: parent.engine, folder: folder).model(named: model)
            settings.model = option?.id ?? model
            if let effort = settings.effort, option?.effortLevels.contains(effort) != true { settings.effort = nil }
            if settings.fastMode == true, option?.supportsFast != true { settings.fastMode = nil }
        }
        return startSession(in: parent.projectID, engine: parent.engine, settings: settings) { new in
            titles[new.sessionID] = title
            owedReports.insert(new.sessionID)
            links[new.sessionID] = SessionLink(parentID: agentSessionID(of: parent))
            save()
        }
    }

    // See docs/notes/implementation-notes.md#workspace
    public func changeFolder(of ref: SessionRef, to folder: URL) -> SessionSwitch {
        let projectCount = projects.count
        let project = addProject(folder)
        if projects.count > projectCount { Task { await refresh(projects: [project.id]) } }
        noteFolderUsed(project.folder)
        guard project.id != ref.projectID else {
            if folderless.remove(ref.sessionID) != nil { return .switched(ref) }
            return .refused(isNoFolder(ref) ? "This session already has no folder."
                : "This session is already in \(project.chosenName ?? project.folder.lastPathComponent).")
        }
        var settings = settingsForFreshStart(from: ref)
        let replaced = controllers[SessionKey(ref)].map {
            !$0.fromHistory && !hasSavedHistory(ref) && !$0.controller.isBusy
        } == true
        if replaced { settings.usesMacApps = self.settings(of: ref).usesMacApps }
        settings.extraFolders.removeAll { FolderPath.key($0) == FolderPath.key(project.folder) }
        let new = startSession(in: project.id, engine: ref.engine, settings: settings)
        if isUnusedStart(ref) { starts.insert(new.sessionID) }
        if replaced { forgetUnsaved(ref) }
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
        if isUnusedStart(ref) { starts.insert(new.sessionID) }
        if needsFolder(ref) { folderless.insert(new.sessionID) }
        forgetUnsaved(ref)
        selection = new
        noteEngineUsed(engine)
        return .switched(new)
    }

    public func noteFolderUsed(_ folder: URL) {
        guard !Self.samePath(folder, noFolder.folder) else { return }
        let folder = folder.standardizedFileURL
        var folders = recentFolders.filter { FolderPath.key($0) != FolderPath.key(folder) }
        folders.insert(folder, at: 0)
        recentFolders = Array(folders.prefix(Self.recentFolderLimit))
        save()
    }

    /// What to call the folder the session works in, where that isn't the folder's own name.
    public func folderLabel(of ref: SessionRef) -> String? {
        guard let project = projects.first(where: { $0.id == ref.projectID }) else { return nil }
        let model = controllers[SessionKey(ref)]?.controller.model
        if let worktree = model?.worktree {
            let name = project.chosenName ?? (project.mainFolder ?? project.folder).lastPathComponent
            return "\(name) · \(worktree.lastPathComponent)"
        }
        guard model?.standInFolder == nil else { return nil }
        return project.mainFolder != nil ? project.label : project.chosenName
    }

    /// The color of the project at `folder`; nil when there is none.
    public func thread(of folder: URL) -> FolderThread? { project(at: folder)?.thread }

    /// What the user calls the project at `folder`; nil when that is the folder's own name.
    public func chosenName(of folder: URL) -> String? { project(at: folder)?.chosenName }

    private func project(at folder: URL) -> Project? { projects.first { Self.samePath($0.folder, folder) } }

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
                _ = beginClosing([hosted.controller])
                controllers[SessionKey(ref)] = nil
            } else if !inFolder {
                return await openElsewhere(ref, agent: agent, folder: folder, hostedIn: hosted.ref.projectID)
            } else {
                await hosted.historyLoaded?.value
                showError(of: ref, in: hosted.controller)
                showPause(of: ref, in: hosted.controller)
                return hosted.controller
            }
        }
        let request = (sessionSettings[ref.sessionID] ?? SessionSettings())
            .request(folder: folder, resumeSessionID: agentSessionID(of: ref))
        let controller = SessionController(engine: agent, request: landed(request, as: ref), now: now)
        if deletingSessionIDs.contains(ref.sessionID) {
            controller.beginClose()
            return controller
        }
        observe(controller, ref: ref)
        restoringTasks.insert(SessionKey(ref))
        let store = activityStore
        let historyLoaded = Task {
            await controller.loadHistory()
            self.keepPictures(controller.model.items, of: ref, in: controller)
            controller.model.restoreTasks(await store.tasks(of: ref.sessionID))
            self.tasksRestored(controller, ref: ref)
        }
        controllers[SessionKey(ref)] = Hosted(controller: controller, ref: ref, createdAt: now(), fromHistory: true,
                                              historyLoaded: historyLoaded)
        await historyLoaded.value
        showError(of: ref, in: controller)
        showPause(of: ref, in: controller)
        return controller
    }

    /// See docs/notes/implementation-notes.md#notifications
    public func selectNotified(_ ref: SessionRef) {
        guard sections.contains(where: { $0.id == ref.projectID }) else { return }
        if isHostedOrListed(ref) {
            open(ref)
        } else if summaries[ListingKey(ref)] == nil {
            notifiedSelection = ref
        }
    }

    public func isRunning(_ ref: SessionRef) -> Bool {
        guard let model = controllers[SessionKey(ref)]?.controller.model else { return false }
        return model.isTurnRunning || model.tasks.contains { $0.status == .running }
    }

    public func isActive(_ ref: SessionRef) -> Bool {
        isRunning(ref) || controllers[SessionKey(ref)]?.controller.model.pendingApprovals.isEmpty == false
    }

    public func rename(_ ref: SessionRef, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        titles[ref.sessionID] = trimmed.isEmpty ? nil : trimmed
        save()
        rebuildSessions()
    }

    /// False for a session the engine does not list and whose controller holds no message yet.
    public func hasSavedHistory(_ ref: SessionRef) -> Bool {
        controllers[SessionKey(ref)]?.controller.model.hasItems == true || isListed(ref)
    }

    public func isDeleting(_ ref: SessionRef) -> Bool {
        deletingSessionIDs.contains(ref.sessionID)
    }

    public func canDelete(_ ref: SessionRef) -> Bool {
        !deletingSessionIDs.contains(ref.sessionID)
            && !controllers.contains { $0.key.sessionID == ref.sessionID && $0.value.controller.isBusy }
    }

    // MARK: - Companion app

    /// nil when the engine has no such app or has not listed the session, which then may have nothing saved.
    public func companionLink(to ref: SessionRef) -> (app: CompanionApp, url: URL)? {
        guard isListed(ref), let app = engines[ref.engine]?.descriptor.companionApp,
              let url = app.link(to: agentSessionID(of: ref)) else { return nil }
        return (app, url)
    }

    // See docs/notes/implementation-notes.md#opening-a-session-in-the-companion-app
    public func releaseForCompanion(_ ref: SessionRef) async throws {
        await suspendSessions(reopening: false) { $0.ref.sessionID == ref.sessionID }
        guard !hasProcess(ref.sessionID) else { throw SessionIsRunning() }
        for (key, hosted) in controllers
        where key.sessionID == ref.sessionID && !hosted.controller.hasUnsentMessages {
            saveTasksNow(key)
            hosted.controller.beginClose()
            controllers[key] = nil
        }
        if selection?.sessionID == ref.sessionID { selection = nil }
        rebuildSessions()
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
        forgetFamilyWork(of: ref)
        titles[ref.sessionID] = nil
        generatedTitles[ref.sessionID] = nil
        titlesGivenUp.remove(ref.sessionID)
        marks[ref.sessionID] = nil
        sessionSettings[ref.sessionID] = nil
        forgetLinks(of: ref)
        aliases[ref.sessionID] = nil
        activityStore.removeTasks(of: ref.sessionID)
        shownPictures.remove(ref.sessionID)
        sideChats[SessionKey(ref)] = nil
        onDeleted?(ref)
        for key in summaries.keys where key.engine == ref.engine {
            summaries[key]?.removeAll { $0.id == agentID }
        }
        if selection?.sessionID == ref.sessionID { selection = nil }
        news.seenAt[ref.sessionID] = nil
        save()
        rebuildSessions()
        await refresh()
    }

    // See docs/notes/implementation-notes.md#quitting-the-app
    public func terminateAllNow() {
        isTerminating = true
        if endLook() { save() }
        stopIdleShutdown()
        for key in Array(taskSaves.keys) { saveTasksNow(key, dropping: false) }
        for hosted in controllers.values { hosted.controller.terminateNow() }
        for controller in closing.values { controller.terminateNow() }
        for run in agentSignInRuns.values { run.terminateNow() }
        activityStore.writtenNow()
        shownPictures.writtenNow()
        catalogStore.writtenNow()
    }

    public var runningWorkCount: Int {
        controllers.values.reduce(0) { $0 + $1.controller.model.runningWorkCount }
    }

    public var scheduledRunCount: Int {
        controllers.values.reduce(0) { $0 + $1.controller.pendingRuns.count }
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

    /// The engine of the session a message was last sent in, else one that works.
    public var newSessionEngine: EngineID {
        if let lastUsedEngine, engines[lastUsedEngine] != nil, isShown(lastUsedEngine) { return lastUsedEngine }
        return engineOrder.first { agentStates[$0] == .ready } ?? engineOrder.first(where: isShown)
            ?? engineOrder.first ?? lastUsedEngine ?? EngineID(rawValue: "")
    }

    /// The id the agent knows the session by.
    func agentSessionID(of ref: SessionRef) -> String {
        aliases[ref.sessionID] ?? ref.sessionID
    }

    /// Reads the drift record as it is now; the engines write to it as they go.
    public func refreshDrift() {
        driftEntries = drift?.entries() ?? []
    }

    /// Returns once read. A caller that is cancelled leaves the reading going.
    public func refreshDefaultsInEffect(of engine: EngineID? = nil) async {
        let readings = (engine.map { [$0] } ?? engineOrder).compactMap(readDefaultsInEffect)
        for reading in readings { await reading.value }
    }

    // See docs/notes/implementation-notes.md#settings
    @discardableResult
    private func readDefaultsInEffect(of id: EngineID) -> Task<Void, Never>? {
        guard let engine = engines[id], isShown(id) else { return nil }
        defaultsReadings[id]?.cancel()
        let model = offeredDefaultModel(for: id, in: catalog(for: id, folder: nil))
        let reading = Task { [weak self] in
            let defaults = await Self.defaultsInEffect(of: engine, chosen: model)
            guard !Task.isCancelled else { return }
            self?.defaultsInEffect[id] = defaults
        }
        defaultsReadings[id] = reading
        return reading
    }

    /// The agent's own model, mode and speed, with the effort it uses for the chosen model.
    private nonisolated static func defaultsInEffect(of engine: any AgentEngine, chosen model: String?) async
        -> SessionDefaults? {
        async let general = engine.defaultsInEffect(model: nil)
        guard let model else { return await general }
        async let own = engine.defaultsInEffect(model: model)
        guard var defaults = await general else { return nil }
        defaults.effort = await own?.effort
        return defaults
    }

    public func modeOption(for id: String, engine: EngineID) -> PermissionModeOption? {
        guard let agent = engines[engine] else { return nil }
        let modes = catalog(for: engine, folder: nil).modes(fallback: agent.descriptor.capabilities.permissionModes)
        return modes.first { $0.id == id } ?? agent.modeOption(for: id)
    }

    // See docs/notes/implementation-notes.md#session-defaults
    public func defaults(for engine: EngineID) -> SessionDefaults {
        sessionDefaults[engine.rawValue] ?? SessionDefaults()
    }

    public func setDefaults(_ defaults: SessionDefaults, for engine: EngineID) {
        guard defaults != self.defaults(for: engine) else { return }
        let changesModel = defaults.model != self.defaults(for: engine).model
        sessionDefaults[engine.rawValue] = defaults == SessionDefaults() ? nil : defaults
        save()
        guard changesModel else { return }
        defaultsInEffect[engine]?.effort = nil
        readDefaultsInEffect(of: engine)
    }

    /// nil when new sessions wouldn't be sent it: the agent no longer lists it.
    private func offeredDefaultModel(for engine: EngineID, in catalog: EngineCatalog) -> String? {
        defaults(for: engine).model.flatMap { !catalog.hasModels || catalog.lists(model: $0) ? $0 : nil }
    }

    /// `model` is the one the user picked, nil when none was.
    private func startingSettings(for engine: EngineID, in projectID: UUID, model picked: String? = nil)
        -> SessionSettings {
        let defaults = defaults(for: engine)
        let catalog = catalog(for: engine, folder: sections.first { $0.id == projectID }?.folder)
        let model = picked ?? offeredDefaultModel(for: engine, in: catalog)
        let effort = defaults.effort.flatMap { catalog.effortLevels(forModel: model).contains($0) ? $0 : nil }
        let lacksFast = catalog.model(matching: model)?.supportsFast == false
        return SessionSettings(model: model, effort: effort,
                               permissionMode: defaults.permissionMode,
                               fastMode: defaults.fastMode == true && lacksFast ? nil : defaults.fastMode,
                               toolServers: serverDefaults(for: engine))
    }

    private func noteEngineUsed(_ engine: EngineID) {
        guard lastUsedEngine != engine else { return }
        lastUsedEngine = engine
        save()
    }

    private func noteProjectUsed(_ id: UUID) {
        guard id != Project.noFolderID, lastUsedProject != id else { return }
        lastUsedProject = id
        save()
    }

    private func noteSessionStarted(_ agentID: String, of ref: SessionRef) {
        let alias = agentID == ref.sessionID ? nil : agentID
        guard aliases[ref.sessionID] != alias else { return }
        aliases[ref.sessionID] = alias
        save()
        rebuildSessions()
    }

    func shuttleSessionID(for agentID: String) -> String { shuttleIDs[agentID] ?? agentID }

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
        sendOverdueReports()
        await suspendSessions {
            if self.awaitsReports($0.ref) { return false }
            let allowed = $0.controller.hasUnusedProcess ? min(seconds, Self.unusedProcessLimit) : seconds
            return Self.canMoveToInstalledCLI($0, at: now) || $0.controller.pendingRuns.isEmpty
                && now.timeIntervalSince($0.controller.lastActivityAt) >= allowed
        }
        dropUnstartedControllers()
    }

    /// Its process was opened for another role; the next one gets the right one.
    func noteRoleChanged(of sessionID: String) {
        for (key, hosted) in controllers where key.sessionID == sessionID && hosted.controller.mayHaveProcess {
            controllers[key]?.outdatedOpen = hosted.controller.openCount
        }
    }

    func noteOutdatedSessions(of engine: EngineID) {
        for (key, hosted) in controllers where key.engine == engine && hosted.controller.mayHaveProcess {
            controllers[key]?.outdatedOpen = hosted.controller.openCount
        }
    }

    func suspendOutdatedSessions() async {
        let now = now()
        await suspendSessions { Self.canMoveToInstalledCLI($0, at: now) && !self.awaitsReports($0.ref) }
    }

    // See docs/notes/implementation-notes.md#idle-shutdown
    private static func canMoveToInstalledCLI(_ hosted: Hosted, at now: Date) -> Bool {
        guard hosted.isOutdated || hosted.controller.model.waitsToRestart else { return false }
        guard hosted.controller.pendingRuns.allSatisfy(\.survivesRestart) else { return false }
        let isQuiet = now.timeIntervalSince(hosted.controller.lastActivityAt) >= followUpWait
        return isQuiet || !mayGetFollowUp(hosted.controller.model)
    }

    /// A background task ended since shortly before the user's latest turn, so the agent may still answer it.
    private static func mayGetFollowUp(_ model: SessionModel) -> Bool {
        let userTurn = model.turns.last { $0.origin == .user }?.startedAt ?? .distantPast
        let earliest = userTurn.addingTimeInterval(-followUpWait)
        return model.tasks.contains { $0.isBackground && $0.endedAt.map { $0 >= earliest } ?? false }
    }

    private func suspendSessions(reopening forRuns: Bool = true, where matches: (Hosted) -> Bool) async {
        let idle = controllers.values.filter { $0.controller.canSuspend && matches($0) }
        let suspends = idle.map { hosted in
            saveTasksNow(SessionKey(hosted.ref), dropping: false)
            let restarts = hosted.controller.model.waitsToRestart
            let ahead = hosted.controller.isAhead
            return Task {
                if await hosted.controller.suspend(reopening: forRuns), restarts { hosted.controller.openAgain(ahead: ahead) }
            }
        }
        for suspend in suspends { _ = await suspend.value }
    }

    // MARK: - Private

    private func resolve(_ ref: SessionRef) -> (any AgentEngine, URL) {
        guard let engine = engines[ref.engine], let project = sections.first(where: { $0.id == ref.projectID }) else {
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

    func isListed(_ ref: SessionRef) -> Bool { listedSummary(of: ref) != nil }

    /// `prepare` runs before the session opens.
    private func startSession(in projectID: UUID, engine: EngineID, settings: SessionSettings,
                              prepare: (SessionRef) -> Void = { _ in }) -> SessionRef {
        let ref = SessionRef(engine: engine, sessionID: UUID().uuidString.lowercased(), projectID: projectID)
        prepare(ref)
        let (agent, folder) = resolve(ref)
        let request = settings.request(folder: folder, newSessionID: ref.sessionID)
        let controller = SessionController(engine: agent, request: landed(request, as: ref), now: now)
        observe(controller, ref: ref)
        controllers[SessionKey(ref)] = Hosted(controller: controller, ref: ref, createdAt: now(), fromHistory: false,
                                              historyLoaded: nil)
        if opensProcesses(of: engine) { controller.beginStart() }
        rebuildSessions()
        return ref
    }

    private func opensProcesses(of engine: EngineID) -> Bool { !isAwaitingAgents && isShown(engine) }

    // See docs/notes/implementation-notes.md#agent-states-and-setup
    /// A session without a message moves to an agent that works, or opens once its own does.
    func settleBlankSessions(nowShown: EngineID? = nil) {
        guard !isAwaitingAgents else { return }
        let working = newSessionEngine
        for hosted in controllers.values where !hosted.fromHistory && !hosted.wasListed {
            let (ref, controller) = (hosted.ref, hosted.controller)
            // A copy shows its conversation only once that has loaded.
            let isEmpty = !hasSavedHistory(ref) && !controller.isBusy && controller.request.copiedSessionID == nil
            if !isShown(ref.engine) {
                if isEmpty, isShown(working) { move(ref, to: working) }
            } else if isEmpty, hosted.hasFinished, ref.engine == nowShown {
                move(ref, to: ref.engine)
            } else if controller.isIdle, !controller.hasUnsentMessages,
                      controller.openCount == 0 || ref.engine == nowShown && controller.model.lastError != nil {
                Task {
                    await hosted.historyLoaded?.value
                    if opensProcesses(of: ref.engine) { controller.beginStart() }
                }
            }
        }
    }

    private func move(_ ref: SessionRef, to engine: EngineID) {
        var settings = settings(of: ref)
        if engine != ref.engine {
            let extraFolders = settings.extraFolders
            settings = startingSettings(for: engine, in: ref.projectID)
            settings.extraFolders = extraFolders
        }
        let wasSelected = selection == ref
        let new = startSession(in: ref.projectID, engine: engine, settings: settings)
        if isUnusedStart(ref) { starts.insert(new.sessionID) }
        if needsFolder(ref) { folderless.insert(new.sessionID) }
        onMoved?(ref, new)
        forgetUnsaved(ref)
        if wasSelected { selection = new }
    }

    /// What every session opens with in its section: without a folder, no extra ones either.
    private func landed(_ request: SessionRequest, as ref: SessionRef) -> SessionRequest {
        guard isNoFolder(ref) else { return request }
        var landed = request
        landed.hasNoFolder = true
        landed.extraFolders = []
        landed.droppedFolders = []
        return landed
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
        settings.usesMacApps = false
        return settings
    }

    /// A conversation that starts over takes the servers new sessions start with, unless `ref` never had a message.
    private func settingsForFreshStart(from ref: SessionRef) -> SessionSettings {
        var settings = settingsToCopy(of: ref)
        if controllers[SessionKey(ref)]?.isUnsaved != true { settings.toolServers = serverDefaults(for: ref.engine) }
        return settings
    }

    /// A session that never saved a message leaves the sidebar with its metadata; its process is closed.
    func forgetUnsaved(_ ref: SessionRef) {
        forgetFamilyWork(of: ref)
        folderless.remove(ref.sessionID)
        starts.remove(ref.sessionID)
        taskSaves.removeValue(forKey: SessionKey(ref))?.cooldown?.cancel()
        if let hosted = controllers.removeValue(forKey: SessionKey(ref)) {
            _ = beginClosing([hosted.controller])
        }
        activityStore.removeTasks(of: ref.sessionID)
        shownPictures.remove(ref.sessionID)
        sideChats[SessionKey(ref)] = nil
        titles[ref.sessionID] = nil
        generatedTitles[ref.sessionID] = nil
        titlesGivenUp.remove(ref.sessionID)
        marks[ref.sessionID] = nil
        sessionSettings[ref.sessionID] = nil
        forgetLinks(of: ref)
        aliases[ref.sessionID] = nil
        if selection?.sessionID == ref.sessionID { selection = nil }
        news.seenAt[ref.sessionID] = nil
        save()
        rebuildSessions()
    }

    private func observe(_ controller: SessionController, ref: SessionRef) {
        let sessionID = ref.sessionID
        if let chat = sideChats[SessionKey(ref)] {
            controller.takeOver(chat)
        } else {
            sideChats[SessionKey(ref)] = controller.sideChat
        }
        controller.model.catalog = catalog(for: ref.engine, folder: controller.request.folder)
        controller.pictures.use(shownPictures, of: [sessionID] + [originalID(of: controller)].compactMap(\.self))
        observeFamily(controller, ref: ref)
        controller.offToolServers = { [weak self] in self?.offToolServers(for: ref.engine, $0) ?? [] }
        controller.mainFolder = { [weak self] in self?.projects.first { $0.id == ref.projectID }?.mainFolder }
        controller.onOpened = { [weak self, weak controller] in
            if controller?.model.waitsToRestart == true { Task { await self?.suspendOutdatedSessions() } }
        }
        controller.onWentBack = { [weak self, weak controller] in
            if let controller { self?.noteForkEnd(of: ref, in: controller) }
        }
        controller.onTurnEnded = { [weak self, weak controller] in
            Task { await self?.refresh(engine: ref.engine) }
            Task { await self?.suspendOutdatedSessions() }
            if let controller {
                self?.keepNewPictures(of: ref, in: controller)
                self?.replyEnded(in: controller, of: ref)
                self?.familyTurnEnded(in: controller, of: ref)
            }
        }
        controller.onReplyStarted = { [weak self, weak controller] in
            if let controller { self?.replyStarted(in: controller, of: ref) }
        }
        controller.onRequestChanged = { [weak self, weak controller] request in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            storeSettings(of: sessionID, from: request)
        }
        controller.onFirstSend = { [weak self, weak controller] in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            if starts.remove(sessionID) != nil { save() }
            storeSettings(of: sessionID, from: controller.request)
            noteFolderUsed(controller.request.folder)
        }
        controller.onSend = { [weak self, weak controller] in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            noteEngineUsed(ref.engine)
            noteProjectUsed(ref.projectID)
            noteAnswered(ref, in: controller)
        }
        controller.onSessionStarted = { [weak self, weak controller] agentID in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            noteSessionStarted(agentID, of: ref)
            if controller.request.copiedSessionID != nil,
               engines[ref.engine]?.descriptor.capabilities.savesCopiesAtOpen == true {
                storeSettings(of: sessionID, from: controller.request)
                keepNewPictures(of: ref, in: controller)
            }
            passNamesOn()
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
            if controller.model.waitsToRestart { Task { await self.suspendOutdatedSessions() } }
        }
        controller.onTurnStarted = { [weak self, weak controller] in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            errorsToShow[ref.sessionID] = nil
            setMark(nil, of: ref)
            familyTurnStarted(in: controller, of: ref)
        }
        controller.onNotice = { [weak self, weak controller] notice in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            switch notice {
            case .replyFinished(let failed, _): noteReplyFinished(in: ref, failed: failed)
            case .taskFinished: noteTaskFinished(in: ref)
            case .waiting: break
            }
            let event = SessionNoticeEvent(ref: ref, sessionTitle: title(of: ref), agentName: controller.agentName,
                                           notice: notice)
            if !holdsNotice(event) { onNotice?(event) }
        }
    }

    public func title(of ref: SessionRef) -> String {
        sessions[ref.projectID]?.first { $0.ref == ref }?.title ?? name(of: ref.sessionID, listedAs: nil)
    }

    /// False once the controller was dropped, so a late change never brings back a forgotten session's settings.
    func hosts(_ controller: SessionController, as ref: SessionRef) -> Bool {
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

    private func keepPictures(_ items: [ThreadItem], of ref: SessionRef, in controller: SessionController) {
        guard hosts(controller, as: ref) else { return }
        shownPictures.keep(items, of: ref.sessionID, original: originalID(of: controller),
                           outside: controller.model.folders)
    }

    /// A fork has copies of its own only once the agent saves it, at its first turn or as it opens.
    private func keepNewPictures(of ref: SessionRef, in controller: SessionController) {
        let model = controller.model
        let isFork = originalID(of: controller) != nil
        keepPictures(isFork ? model.items : model.turns.last.map(model.items(of:)) ?? [], of: ref, in: controller)
    }

    private func originalID(of controller: SessionController) -> String? {
        controller.request.copiedSessionID.map(shuttleSessionID(for:))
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

    var hostedRefs: [SessionRef] { controllers.values.map(\.ref) }

    func hasFinished(_ ref: SessionRef) -> Bool { controllers[SessionKey(ref)]?.hasFinished ?? false }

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
        await shownPictures.written()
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

    func noteCatalog(_ catalog: EngineCatalog, engine: EngineID, folder: URL) {
        let bundled = engines[engine]?.descriptor.bundledCatalog ?? .empty
        let reported = catalog.filled(from: catalogs[engine] ?? bundled)
        let models = EngineCatalog(current: reported.current, more: reported.more, commands: bundled.commands,
                                   permissionModes: reported.permissionModes)
        let key = FolderPath.key(folder)
        guard catalogs[engine] != models || folderCommands[engine]?[key] != catalog.commands else { return }
        catalogs[engine] = models
        folderCommands[engine, default: [:]][key] = catalog.commands
        for hosted in controllers.values where hosted.ref.engine == engine {
            showCatalog(of: engine, in: hosted.controller)
        }
        saveCatalogs()
    }

    /// An open session keeps the commands and modes it reported itself.
    private func showCatalog(of engine: EngineID, in controller: SessionController) {
        var shown = catalog(for: engine, folder: controller.request.folder)
        if !controller.isIdle, let own = controller.model.catalog {
            shown = EngineCatalog(current: shown.current, more: shown.more, commands: own.commands,
                                  permissionModes: own.modes(fallback: shown.permissionModes))
        }
        if controller.model.catalog != shown { controller.model.catalog = shown }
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

    static func isEmpty(_ catalog: EngineCatalog) -> Bool {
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
        let controller = SessionController(engine: agent, request: landed(request, as: ref), now: now)
        controller.pictures.use(shownPictures, of: [ref.sessionID])
        await controller.loadHistory()
        controller.beginClose()
        let name = sections.first { $0.id == projectID }?.name ?? "another project"
        controller.model.apply(.failure(message: "This session is open in \(name). Continue it there."))
        return controller
    }

    func selectNotifiedOnceListed() {
        guard let notified = notifiedSelection, summaries[ListingKey(notified)] != nil else { return }
        notifiedSelection = nil
        if isHostedOrListed(notified) { open(notified) }
    }

    /// Holds nothing the agent could have saved.
    func isBlank(_ ref: SessionRef) -> Bool { controllers[SessionKey(ref)]?.isBlank ?? false }

    func unsavedSession(_ sessionID: String) -> SessionRef? {
        controllers.values.first { $0.ref.sessionID == sessionID && $0.isUnsaved }?.ref
    }

    func isHostedOrListed(_ ref: SessionRef) -> Bool {
        controllers[SessionKey(ref)] != nil || isListed(ref)
    }

    private func dropUnstartedControllers() {
        let selected = selection.map(SessionKey.init)
        for (key, hosted) in controllers where hosted.isUnused && key != selected {
            saveTasksNow(key)
            _ = beginClosing([hosted.controller])
            controllers[key] = nil
        }
    }

    func rebuildSessions() {
        var rebuilt: [UUID: [SidebarSession]] = [:]
        for project in sections {
            var listed: [SessionRef: SidebarSession] = [:]
            for engine in engineOrder {
                for summary in summaries[ListingKey(project: project.id, engine: engine)] ?? [] {
                    let sessionID = shuttleIDs[summary.id] ?? summary.id
                    let ref = SessionRef(engine: engine, sessionID: sessionID, projectID: project.id)
                    listed[ref] = SidebarSession(ref: ref, title: name(of: sessionID, listedAs: summary),
                                                 updatedAt: summary.updatedAt)
                }
            }
            for (key, hosted) in controllers where !hosted.wasListed && listed[hosted.ref] != nil {
                controllers[key]?.wasListed = true
            }
            for hosted in controllers.values
            where hosted.ref.projectID == project.id && hosted.isLive && listed[hosted.ref] == nil {
                let title = name(of: hosted.ref.sessionID, listedAs: nil)
                listed[hosted.ref] = SidebarSession(ref: hosted.ref, title: title, updatedAt: hosted.createdAt)
            }
            let refs = Set(listed.keys)
            for (ref, session) in listed {
                guard let top = ancestors(of: ref, among: refs).last else { continue }
                listed[ref] = SidebarSession(ref: ref, title: session.title, updatedAt: session.updatedAt, parent: top)
            }
            rebuilt[project.id] = listed.values.sorted {
                ($0.updatedAt, $0.ref.sessionID) > ($1.updatedAt, $1.ref.sessionID)
            }
        }
        if rebuilt != sessions { sessions = rebuilt }
        passNamesOn()
    }

    func save() {
        var state = WorkspaceState()
        state.projects = projects
        state.noFolderIndex = noFolderIndex
        state.titles = titles
        state.generatedTitles = generatedTitles
        state.titlesGivenUp = titlesGivenUp
        state.marks = marks
        state.seenAt = news.seenAt
        state.newSince = news.since
        state.links = links
        state.waitingReports = waitingReports
        state.owedReports = owedReports
        state.sessionSettings = sessionSettings
        state.defaults = sessionDefaults
        state.serverDefaults = newSessionServers
        state.recentFolders = recentFolders
        state.aliases = aliases.filter { !starts.contains($0.key) }
        state.lastUsedEngine = lastUsedEngine
        state.lastUsedProject = lastUsedProject
        state.latestVersions = latestVersions
        state.updatesCheckedAt = updatesCheckedAt
        state.latestRelease = latestRelease
        state.releaseCheckedAt = releaseCheckedAt
        state.releaseHiddenUntil = releaseHiddenUntil
        state.agentStates = Dictionary(uniqueKeysWithValues: agentStates.map { ($0.key.rawValue, $0.value) })
        state.agentsUsedAnyway = Set(agentsUsedAnyway.map(\.rawValue))
        guard state != savedState, store.save(state) else { return }
        savedState = state
    }

    private static let recentFolderLimit = 8
    private static let followUpWait: TimeInterval = 60
    /// For a process that got no message.
    private static let unusedProcessLimit: TimeInterval = 300

    /// The same path but for case.
    private static func sameText(_ a: URL, _ b: URL) -> Bool {
        FolderPath.key(a).caseInsensitiveCompare(FolderPath.key(b)) == .orderedSame
    }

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
                                             permissionModes: [], supportsFastMode: false,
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
