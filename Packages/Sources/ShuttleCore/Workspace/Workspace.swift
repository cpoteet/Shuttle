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

// See docs/notes/implementation-notes.md#workspace
@MainActor @Observable
public final class Workspace {
    public private(set) var projects: [Project]
    /// By project id, newest first.
    public private(set) var sessions: [UUID: [SidebarSession]] = [:]
    public var selection: SessionRef? {
        didSet {
            guard selection != oldValue else { return }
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

        var isLive: Bool { !fromHistory || !controller.isIdle }
        var hasFinished: Bool { !controller.isIdle && !controller.mayHaveProcess }
        var isUnused: Bool { fromHistory && controller.isIdle && !controller.hasUnsentMessages }
    }

    @ObservationIgnored private let engines: [EngineID: any AgentEngine]
    @ObservationIgnored private let store: WorkspaceStore
    @ObservationIgnored private let now: @Sendable () -> Date
    private var titles: [String: String]
    @ObservationIgnored private var undone: [String: Set<UUID>]
    private var summaries: [UUID: [SessionSummary]] = [:]
    private var controllers: [SessionKey: Hosted] = [:]
    private var deletingSessionIDs: Set<String> = []
    /// Dropped controllers whose close has not finished, still reached by `terminateAllNow()`.
    @ObservationIgnored private var closing: [ObjectIdentifier: SessionController] = [:]
    @ObservationIgnored private var refreshGenerations: [UUID: Int] = [:]
    /// Checked against the first listing of its project; see docs/notes/implementation-notes.md#workspace
    @ObservationIgnored private var restoredSelection: SessionRef?

    public init(engines: [any AgentEngine], storage: URL, now: @escaping @Sendable () -> Date = Date.init) {
        var byID: [EngineID: any AgentEngine] = [:]
        for engine in engines where byID[engine.descriptor.id] == nil {
            byID[engine.descriptor.id] = engine
        }
        self.engines = byID
        self.store = WorkspaceStore(storage: storage)
        self.now = now
        let state = store.load()
        projects = state.projects
        titles = state.titles
        undone = state.undone.mapValues(Set.init)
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
        return project
    }

    public func canRemoveProject(_ id: UUID) -> Bool {
        !controllers.values.contains { $0.ref.projectID == id && $0.controller.isBusy }
    }

    public func removeProject(_ id: UUID) async throws {
        guard projects.contains(where: { $0.id == id }) else { return }
        guard canRemoveProject(id) else { throw SessionIsRunning() }
        let matching = controllers.filter { $0.value.ref.projectID == id }
        for key in matching.keys { controllers[key] = nil }
        let closes = beginClosing(matching.values.map(\.controller))
        projects.removeAll { $0.id == id }
        summaries[id] = nil
        if selection?.projectID == id { selection = nil }
        dropUnstartedControllers()
        save()
        rebuildSessions()
        await closes.value
    }

    // MARK: - Sessions

    public func refresh() async {
        for project in projects {
            let generation = (refreshGenerations[project.id] ?? 0) + 1
            refreshGenerations[project.id] = generation
            var found: [SessionSummary] = []
            for engine in engines.values {
                found += await engine.sessions(in: project.folder)
            }
            guard refreshGenerations[project.id] == generation,
                  projects.contains(where: { $0.id == project.id }) else { continue }
            summaries[project.id] = found
        }
        rebuildSessions()
        dropRestoredSelectionIfGone()
    }

    public func newSession(in projectID: UUID, engine: EngineID, permissionMode: String? = nil) -> SessionRef {
        let ref = SessionRef(engine: engine, sessionID: UUID().uuidString.lowercased(), projectID: projectID)
        let (agent, folder) = resolve(ref)
        let request = SessionRequest(folder: folder, newSessionID: ref.sessionID, permissionMode: permissionMode)
        let controller = SessionController(engine: agent, request: request, now: now)
        observe(controller, sessionID: ref.sessionID)
        controllers[SessionKey(ref)] = Hosted(controller: controller, ref: ref, createdAt: now(), fromHistory: false,
                                              historyLoaded: nil)
        controller.beginStart()
        rebuildSessions()
        return ref
    }

    public func controller(for ref: SessionRef) async -> SessionController {
        let (agent, folder) = resolve(ref)
        if let hosted = controllers[SessionKey(ref)] {
            let inFolder = Self.samePath(hosted.controller.request.folder, folder)
            if (hosted.hasFinished && isListed(ref)) || (hosted.isUnused && !inFolder) {
                hosted.controller.beginClose()
                controllers[SessionKey(ref)] = nil
            } else if !inFolder {
                return await openElsewhere(ref, agent: agent, folder: folder, hostedIn: hosted.ref.projectID)
            } else {
                await hosted.historyLoaded?.value
                return hosted.controller
            }
        }
        let request = SessionRequest(folder: folder, resumeSessionID: ref.sessionID)
        let controller = SessionController(engine: agent, request: request, now: now)
        if deletingSessionIDs.contains(ref.sessionID) {
            controller.beginClose()
            return controller
        }
        observe(controller, sessionID: ref.sessionID)
        let undoneMessages = undone[ref.sessionID] ?? []
        let historyLoaded = Task { await controller.loadHistory(undone: undoneMessages) }
        controllers[SessionKey(ref)] = Hosted(controller: controller, ref: ref, createdAt: now(), fromHistory: true,
                                              historyLoaded: historyLoaded)
        await historyLoaded.value
        return controller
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

    public func delete(_ ref: SessionRef) async throws {
        guard canDelete(ref) else { throw SessionIsRunning() }
        deletingSessionIDs.insert(ref.sessionID)
        defer { deletingSessionIDs.remove(ref.sessionID) }
        let matching = controllers.filter { $0.key.sessionID == ref.sessionID }
        for key in matching.keys { controllers[key] = nil }
        await beginClosing(matching.values.map(\.controller)).value

        let (agent, folder) = resolve(ref)
        do {
            if await agent.sessions(in: folder).contains(where: { $0.id == ref.sessionID }) {
                if hasProcess(ref.sessionID) { throw SessionIsRunning() }
                try await agent.deleteSession(ref.sessionID, in: folder)
            }
        } catch {
            rebuildSessions()
            throw error
        }
        titles[ref.sessionID] = nil
        undone[ref.sessionID] = nil
        if selection?.sessionID == ref.sessionID { selection = nil }
        save()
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
        for hosted in controllers.values { hosted.controller.terminateNow() }
        for controller in closing.values { controller.terminateNow() }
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

    private func hasProcess(_ sessionID: String) -> Bool {
        controllers.contains { $0.key.sessionID == sessionID && $0.value.controller.mayHaveProcess }
    }

    private func isListed(_ ref: SessionRef) -> Bool {
        summaries[ref.projectID]?.contains { $0.id == ref.sessionID && $0.engine == ref.engine } ?? false
    }

    private func observe(_ controller: SessionController, sessionID: String) {
        controller.onUndone = { [weak self] messageIDs in
            guard let self else { return }
            undone[sessionID, default: []].formUnion(messageIDs)
            save()
        }
        controller.onTurnEnded = { [weak self] in
            Task { await self?.refresh() }
        }
    }

    /// Read-only: the session's process belongs to a controller made for another project's folder.
    private func openElsewhere(_ ref: SessionRef, agent: any AgentEngine, folder: URL,
                               hostedIn projectID: UUID) async -> SessionController {
        let request = SessionRequest(folder: folder, resumeSessionID: ref.sessionID)
        let controller = SessionController(engine: agent, request: request, now: now)
        await controller.loadHistory(undone: undone[ref.sessionID] ?? [])
        controller.beginClose()
        let name = projects.first { $0.id == projectID }?.name ?? "another project"
        controller.model.apply(.failure(message: "This session is open in \(name). Continue it there."))
        return controller
    }

    private func dropRestoredSelectionIfGone() {
        guard let restored = restoredSelection, summaries[restored.projectID] != nil else { return }
        restoredSelection = nil
        guard selection == restored, !isListed(restored), controllers[SessionKey(restored)]?.isLive != true else {
            return
        }
        selection = nil
    }

    private func dropUnstartedControllers() {
        let selected = selection.map(SessionKey.init)
        for (key, hosted) in controllers where hosted.isUnused && key != selected {
            hosted.controller.beginClose()
            controllers[key] = nil
        }
    }

    private func rebuildSessions() {
        var rebuilt: [UUID: [SidebarSession]] = [:]
        for project in projects {
            var listed: [String: SidebarSession] = [:]
            for summary in summaries[project.id] ?? [] {
                let ref = SessionRef(engine: summary.engine, sessionID: summary.id, projectID: project.id)
                listed[summary.id] = SidebarSession(ref: ref, title: titles[summary.id] ?? summary.title,
                                                    updatedAt: summary.updatedAt)
            }
            for hosted in controllers.values
            where hosted.ref.projectID == project.id && hosted.isLive && listed[hosted.ref.sessionID] == nil {
                listed[hosted.ref.sessionID] = SidebarSession(ref: hosted.ref,
                                                              title: titles[hosted.ref.sessionID] ?? "New session",
                                                              updatedAt: hosted.createdAt)
            }
            rebuilt[project.id] = listed.values.sorted {
                ($0.updatedAt, $0.ref.sessionID) > ($1.updatedAt, $1.ref.sessionID)
            }
        }
        sessions = rebuilt
    }

    private func save() {
        var state = WorkspaceState()
        state.projects = projects
        state.titles = titles
        state.selection = selection
        state.undone = undone.mapValues { $0.sorted { $0.uuidString < $1.uuidString } }
        store.save(state)
    }

    private static func samePath(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path(percentEncoded: false) == b.standardizedFileURL.path(percentEncoded: false)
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
                                             canUndoFiles: false, permissionModes: []))
    }

    func availability() async -> EngineAvailability { .missing(cliName: descriptor.cliName) }
    func open(_ request: SessionRequest) async throws -> any LiveSession { throw Unavailable() }
    func sessions(in folder: URL) async -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { throw Unavailable() }
    func deleteSession(_ sessionID: String, in folder: URL) async throws { throw Unavailable() }
}
