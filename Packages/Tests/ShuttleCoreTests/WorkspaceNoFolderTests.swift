import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceNoFolderTests {
    private let root = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceNoFolderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folderA = URL(fileURLWithPath: "/tmp/shuttle-no-folder/a", isDirectory: true)
    private let folderB = URL(fileURLWithPath: "/tmp/shuttle-no-folder/b", isDirectory: true)
    private let engine = AgentsFakeEngine(id: .fake, displayName: "A", assignsSessionIDs: false,
                                          bundledCatalog: catalog(modes: ["bypass", "plan-a", "ask-a"]),
                                          noFolderModes: ["ask-a", "plan-a"])
    private let other = AgentsFakeEngine(id: .otherFake, displayName: "B", assignsSessionIDs: false,
                                         bundledCatalog: catalog(modes: ["full", "read-b", "plan-b"]),
                                         noFolderModes: ["read-b", "plan-b"])

    /// As in Application Support, with a space.
    private var storage: URL { root.appending(path: "Application Support", directoryHint: .isDirectory) }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private nonisolated static func catalog(modes: [String]) -> EngineCatalog {
        EngineCatalog(current: [ModelOption(id: "big", displayName: "Big", summary: nil, resolvedID: nil,
                                            effortLevels: ["low", "high"], supportsFast: true, isRecommended: true)],
                      more: [], commands: [],
                      permissionModes: modes.map { PermissionModeOption(id: $0, name: $0, summary: "") })
    }

    private func makeWorkspace(storage: URL? = nil) -> Workspace {
        Workspace(engines: [engine, other], storage: storage ?? self.storage, sleep: { _ in })
    }

    private func save(_ state: WorkspaceState) { WorkspaceStore(storage: storage).save(state) }

    private var saved: WorkspaceState { WorkspaceStore(storage: storage).load() }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func path(_ url: URL) -> String { url.path(percentEncoded: false) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: path(url)) }

    private func ref(_ id: String, _ engine: EngineID = .fake) -> SessionRef {
        SessionRef(engine: engine, sessionID: id, projectID: Project.noFolderID)
    }

    private func start(in projectID: UUID = Project.noFolderID, _ workspace: Workspace) async
        -> (ref: SessionRef, controller: SessionController) {
        let ref = workspace.newSession(in: projectID, engine: .fake)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        return (ref, controller)
    }

    /// Sent and answered, and listed by its engine.
    private func answered(_ ref: SessionRef, _ controller: SessionController, in workspace: Workspace) async throws {
        await controller.send("hi")
        let live = try #require(engine.opened.last)
        live.emit(.turnStarted(.user))
        live.emit(.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
                                          cacheReadTokens: 0, durationMs: nil, outcome: .completed)))
        await waitUntil { controller.canSuspend }
        engine.list(ref.sessionID, in: controller.request.folder)
        await workspace.refresh()
        #expect(workspace.hasSavedHistory(ref))
    }

    private func expectAsking(_ request: SessionRequest?, _ mode: String = "ask-a", in workspace: Workspace,
                              sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(request?.permissionMode == mode, sourceLocation: sourceLocation)
        #expect(request?.previousPermissionMode == nil, sourceLocation: sourceLocation)
        #expect(request?.shownPermissionMode == nil, sourceLocation: sourceLocation)
        #expect(request?.extraFolders == [], sourceLocation: sourceLocation)
        #expect(request?.hasNoFolder == true, sourceLocation: sourceLocation)
        #expect(request?.folder == workspace.noFolder.folder, sourceLocation: sourceLocation)
    }

    // MARK: - The section

    @Test func theSectionIsFirstAndAlwaysThere() {
        let workspace = makeWorkspace()
        #expect(workspace.sections == [workspace.noFolder])
        #expect(workspace.projects.isEmpty)
        #expect(workspace.noFolder.id == Project.noFolderID)
        #expect(workspace.noFolder.name == "No folder")
        #expect(workspace.noFolder.folder.lastPathComponent == "No Folder")
        #expect(workspace.sessions[Project.noFolderID] == [])

        let project = workspace.addProject(folderA)
        #expect(workspace.sections == [workspace.noFolder, project])
        #expect(workspace.projects == [project])
        #expect(workspace.isNoFolder(ref("s1")))
        #expect(!workspace.isNoFolder(SessionRef(engine: .fake, sessionID: "s1", projectID: project.id)))
    }

    @Test func itCannotBeRemoved() async throws {
        engine.list("s1", in: makeWorkspace().noFolder.folder)
        let workspace = makeWorkspace()
        await workspace.refresh()
        workspace.selection = ref("s1")
        #expect(!workspace.canRemoveProject(Project.noFolderID))
        try await workspace.removeProject(Project.noFolderID)
        #expect(workspace.sections == [workspace.noFolder])
        #expect(workspace.sessions[Project.noFolderID]?.map(\.ref) == [ref("s1")])
        #expect(workspace.selection == ref("s1"))
    }

    @Test func stateFromBeforeLoads() throws {
        let id = UUID()
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let json = #"""
        {"projects": [{"id": "\#(id)", "folder": "\#(folderA.absoluteString)", "name": "a"}], "titles": {"s1": "Kept"},
         "selection": {"engine": "fake", "sessionID": "s1", "projectID": "\#(id)"}}
        """#
        try Data(json.utf8).write(to: storage.appending(path: "workspace.json"))
        let workspace = makeWorkspace()
        let project = Project(id: id, folder: folderA, name: "a", thread: .teal)
        #expect(workspace.sections == [workspace.noFolder, project])
        #expect(workspace.selection == SessionRef(engine: .fake, sessionID: "s1", projectID: id))
        #expect(workspace.titles == ["s1": "Kept"])
    }

    enum SavedPath: CaseIterable { case real, throughTheStorage, otherCase }

    /// An older Shuttle could add the folder like any other.
    @Test(arguments: SavedPath.allCases)
    func aSavedProjectAtItsFolderBecomesTheSection(_ path: SavedPath) async throws {
        let own = storage.appending(path: "No Folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let link = root.appending(path: "Linked Support", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "Linked Support"),
                                                   withDestinationURL: storage)
        let folder = switch path {
        case .real: URL(fileURLWithPath: HistoryWatcher.canonicalPath(own), isDirectory: true)
        case .throughTheStorage: link.appending(path: "No Folder", directoryHint: .isDirectory)
        case .otherCase: link.appending(path: "no folder", directoryHint: .isDirectory)
        }
        let old = Project(folder: folder, name: "No Folder")
        let project = Project(folder: folderA, name: "a", thread: .teal)
        var state = WorkspaceState()
        state.projects = [old, project]
        state.recentFolders = [folder, folderA]
        state.selection = SessionRef(engine: .fake, sessionID: "s1", projectID: old.id)
        state.sessionSettings["s1"] = SessionSettings(permissionMode: "bypass")
        state.defaults["fake"] = SessionDefaults(permissionMode: "bypass")
        save(state)
        engine.list("s1", in: own)

        let workspace = makeWorkspace(storage: link)
        #expect(workspace.sections == [workspace.noFolder, project])
        #expect(workspace.recentFolders == [folderA])
        #expect(workspace.selection == ref("s1"))
        await workspace.refresh()
        #expect(workspace.sessions.mapValues { $0.map(\.ref) } == [Project.noFolderID: [ref("s1")], project.id: []])
        #expect(workspace.selection == ref("s1"))
        await workspace.controller(for: ref("s1")).send("hi")
        expectAsking(engine.requests.last, in: workspace)

        let (unsent, _) = await start(in: project.id, workspace)
        let moved = try #require(workspace.changeFolder(of: unsent, to: folder).ref)
        #expect(workspace.isNoFolder(moved))
        await waitUntil { engine.requests.count == 3 }
        expectAsking(engine.requests.last, in: workspace)
        #expect(saved.projects == [project])
        workspace.terminateAllNow()
    }

    /// Resolving saved folders could wait for a network volume at every launch.
    @Test func savedFoldersAreNotResolvedOnLoad() throws {
        let own = storage.appending(path: "No Folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let link = root.appending(path: "link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: own)
        let linked = Project(folder: link, name: "link", thread: .teal)
        var state = WorkspaceState()
        state.projects = [linked]
        state.recentFolders = [link]
        save(state)
        let workspace = makeWorkspace()
        #expect(workspace.projects == [linked])
        #expect(workspace.recentFolders == [link])
        #expect(workspace.addProject(link) == workspace.noFolder)
    }

    @Test func aSelectionInItIsRestored() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        engine.list("s1", in: workspace.noFolder.folder)
        workspace.selection = ref("s1")
        #expect(saved.projects == [project])
        #expect(saved.selection == ref("s1"))

        let reloaded = makeWorkspace()
        #expect(reloaded.selection == ref("s1"))
        await reloaded.refresh()
        #expect(reloaded.selection == ref("s1"))

        engine.unlistAll()
        let emptied = makeWorkspace()
        await emptied.refresh()
        #expect(emptied.selection == nil)
    }

    // MARK: - Its folder and listing

    @Test func itsSessionsAreListed() async throws {
        engine.setHistoryDirectories([root.appending(path: "history")])
        let workspace = makeWorkspace()
        engine.list("s1", in: workspace.noFolder.folder)
        await workspace.refresh()
        #expect(workspace.sessions[Project.noFolderID]?.map(\.ref) == [ref("s1")])
        #expect(workspace.filtered("listed")[Project.noFolderID]?.count == 1)

        workspace.startWatchingHistory(streamingEvents: false)
        await workspace.historyDirectoriesResolved()
        engine.list("s2", in: workspace.noFolder.folder)
        let history = HistoryWatcher.canonicalPath(root.appending(path: "history/x.jsonl"))
        await workspace.historyChanged(paths: [history])
        for refresh in workspace.pendingHistoryRefreshes { await refresh.value }
        #expect(Set(workspace.sessions[Project.noFolderID]?.map(\.ref) ?? []) == [ref("s1"), ref("s2")])

        let new = workspace.newSession(in: Project.noFolderID, engine: .otherFake)
        #expect(workspace.sessions[Project.noFolderID]?.contains { $0.ref == new } == true)
        workspace.stopWatchingHistory()
        workspace.terminateAllNow()
    }

    @Test func aNotificationOpensASessionInIt() async {
        let workspace = makeWorkspace()
        engine.list("s1", in: workspace.noFolder.folder)
        workspace.selectNotified(ref("s1"))
        await workspace.refresh()
        #expect(workspace.selection == ref("s1"))
    }

    /// Both agents file a session under the folder's real path.
    @Test func itsFolderIsTheRealPath() async throws {
        let real = root.appending(path: "Real Support", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = root.appending(path: "Linked Support")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let resolved = try #require(realpath(path(real), nil))
        defer { free(resolved) }
        let expected = String(cString: resolved) + "/No Folder"

        for storage in [real, link] {
            let workspace = makeWorkspace(storage: storage)
            #expect(FolderPath.key(workspace.noFolder.folder) == FolderPath.key(URL(fileURLWithPath: expected)))
            #expect(workspace.noFolder.folder.path(percentEncoded: false).hasPrefix(String(cString: resolved)))
            let opened = engine.requests.count
            _ = await start(workspace)
            #expect(engine.requests.count == opened + 1)
            #expect(engine.requests.last?.folder == workspace.noFolder.folder)
            await workspace.refresh()
            #expect(engine.listingCalls.last == [workspace.noFolder.folder])
            workspace.terminateAllNow()
        }
        #expect(engine.missingFolders.isEmpty)
    }

    @Test func theFolderExistsBeforeAProcessStartsInIt() async throws {
        let workspace = makeWorkspace()
        let folder = workspace.noFolder.folder
        #expect(!exists(folder))
        let (new, controller) = await start(workspace)
        #expect(engine.requests.count == 1)

        try await answered(new, controller, in: workspace)
        #expect(await controller.suspend())
        try FileManager.default.removeItem(at: folder)
        await controller.send("again")
        #expect(engine.requests.count == 2)

        try FileManager.default.removeItem(at: folder)
        engine.list("old", in: folder)
        await workspace.refresh()
        workspace.selection = ref("old")
        await workspace.controller(for: ref("old")).send("hi")
        #expect(engine.requests.count == 3)

        try FileManager.default.removeItem(at: folder)
        await workspace.refreshCatalogs()
        #expect(engine.catalogFolders == [folder])
        #expect(engine.missingFolders.isEmpty)
        #expect(other.missingFolders.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aProjectsFolderIsNeverMade() async {
        let workspace = makeWorkspace()
        let missing = root.appending(path: "gone", directoryHint: .isDirectory)
        _ = await start(in: workspace.addProject(missing).id, workspace)
        await workspace.refreshCatalogs()
        #expect(!exists(missing))
        #expect(!exists(workspace.noFolder.folder))
        workspace.terminateAllNow()
    }

    @Test func aFolderThatCannotBeMadeSaysSo() async throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let workspace = makeWorkspace()
        try Data().write(to: workspace.noFolder.folder)
        let (_, controller) = await start(workspace)
        #expect(engine.requests.isEmpty)
        let message = try #require(controller.model.lastError)
        let prefix = "Shuttle couldn’t make its folder for sessions without a project folder: "
        #expect(message.hasPrefix(prefix) && message.count > prefix.count, "\(message)")
        #expect(!message.contains("Error Domain"))
    }

    @Test func catalogsAreReadWhereSessionsStart() async {
        let workspace = makeWorkspace()
        await workspace.refreshCatalogs()
        #expect(engine.catalogFolders == [workspace.noFolder.folder])
        let project = workspace.addProject(folderA)
        await workspace.refreshCatalogs()
        #expect(engine.catalogFolders.last == project.folder)
        engine.list("s1", in: workspace.noFolder.folder)
        await workspace.refresh()
        workspace.selection = ref("s1")
        await workspace.refreshCatalogs()
        #expect(engine.catalogFolders.last == workspace.noFolder.folder)
    }

    @Test func itsFolderIsNeverRecent() async throws {
        let workspace = makeWorkspace()
        let own = workspace.noFolder.folder
        let (_, controller) = await start(workspace)
        await controller.send("hi")
        workspace.noteFolderUsed(own)
        #expect(workspace.recentFolders.isEmpty)

        let link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: own)
        let unresolved = storage.appending(path: "No Folder")
        for folder in [own, unresolved, storage.appending(path: "x/../No Folder/"), link] {
            #expect(workspace.addProject(folder) == workspace.noFolder)
        }
        #expect(workspace.projects.isEmpty)

        let project = workspace.addProject(folderA)
        let unsent = workspace.newSession(in: project.id, engine: .fake)
        let moved = try #require(workspace.changeFolder(of: unsent, to: link).ref)
        #expect(workspace.isNoFolder(moved))
        #expect(workspace.projects == [project])
        #expect(workspace.recentFolders.isEmpty)
        #expect(workspace.changeFolder(of: moved, to: own) == .refused("This session already has no folder."))
        workspace.terminateAllNow()
    }

    // MARK: - Modes

    @Test func itStartsInTheAskingMode() async throws {
        let workspace = makeWorkspace()
        workspace.setDefaults(SessionDefaults(model: "big", effort: "high", permissionMode: "bypass", fastMode: true),
                              for: .fake)
        workspace.setDefaults(SessionDefaults(permissionMode: "plan-b"), for: .otherFake)
        for (engine, mode) in [(engine, "ask-a"), (other, "read-b")] {
            let ref = workspace.newSession(in: Project.noFolderID, engine: engine.descriptor.id)
            let controller = await workspace.controller(for: ref)
            await controller.startOrWaitForOpen()
            expectAsking(engine.requests.last, mode, in: workspace)
            #expect(controller.model.permissionMode == mode)
        }
        #expect(engine.requests.last?.model == "big")
        #expect(engine.requests.last?.effort == "high")
        #expect(engine.requests.last?.fastMode == true)
        workspace.terminateAllNow()
    }

    @Test(arguments: ["bypass", nil] as [String?])
    func aSavedLooserModeIsNotUsed(_ stored: String?) async throws {
        var state = WorkspaceState()
        state.sessionSettings["s1"] = SessionSettings(model: "big", permissionMode: stored,
                                                      previousPermissionMode: "bypass", extraFolders: [folderA],
                                                      droppedFolders: [folderB])
        state.sessionSettings["s2"] = SessionSettings(permissionMode: "plan-a", previousPermissionMode: "bypass")
        save(state)
        engine.setResumeMode("bypass", beneath: "bypass")
        let workspace = makeWorkspace()
        for id in ["s1", "s2"] { engine.list(id, in: workspace.noFolder.folder) }
        await workspace.refresh()

        workspace.selection = ref("s1")
        let controller = await workspace.controller(for: ref("s1"))
        #expect(controller.permissionMode == "ask-a")
        await controller.send("hi")
        expectAsking(engine.requests.last, in: workspace)
        #expect(engine.requests.last?.resumeSessionID == "s1")
        #expect(engine.requests.last?.model == "big")
        #expect(engine.requests.last?.droppedFolders == [])

        workspace.selection = ref("s2")
        await workspace.controller(for: ref("s2")).send("hi")
        #expect(engine.requests.last?.permissionMode == "plan-a")
        #expect(engine.requests.last?.previousPermissionMode == "ask-a")
        workspace.terminateAllNow()
    }

    @Test func onlyItsModesAreOffered() async throws {
        let workspace = makeWorkspace()
        let ref = workspace.newSession(in: Project.noFolderID, engine: .fake)
        let controller = await workspace.controller(for: ref)
        let catalog = workspace.catalog(for: .fake, folder: workspace.noFolder.folder)
        #expect(controller.permissionModes(in: catalog).map(\.id) == ["plan-a", "ask-a"])

        await controller.setPermissionMode("bypass")
        await controller.startOrWaitForOpen()
        await controller.setPermissionMode("bypass")
        let live = try #require(engine.opened.last)
        #expect(live.controls.isEmpty)
        #expect(controller.request.permissionMode == "ask-a")
        #expect(controller.model.permissionMode == "ask-a")

        await controller.setPermissionMode("plan-a")
        #expect(live.controls == [.setPermissionMode("plan-a")])
        #expect(controller.request.permissionMode == "plan-a")
        #expect(controller.request.previousPermissionMode == "ask-a")

        try await answered(ref, controller, in: workspace)
        #expect(await controller.suspend())
        await controller.setPermissionMode("bypass")
        await controller.send("again")
        #expect(engine.requests.last?.permissionMode == "plan-a")

        let folderSession = await start(in: workspace.addProject(folderA).id, workspace)
        #expect(folderSession.controller.permissionModes(in: catalog).map(\.id) == ["bypass", "plan-a", "ask-a"])
        workspace.terminateAllNow()
    }

    /// The agent can leave its mode by itself; the next process still asks.
    @Test func aReportedLooserModeIsShownButNotKept() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = await start(workspace)
        let live = try #require(engine.opened.last)
        live.emit(.permissionModeChanged("ask-a"))
        live.emit(.permissionModeChanged("bypass"))
        await waitUntil { controller.model.permissionMode == "bypass" }
        #expect(controller.permissionMode == "bypass")
        #expect(controller.request.permissionMode == "ask-a")

        try await answered(ref, controller, in: workspace)
        #expect(await controller.suspend())
        await controller.send("again")
        #expect(engine.requests.count == 2)
        expectAsking(engine.requests.last, in: workspace)
        #expect(saved.sessionSettings[ref.sessionID]?.permissionMode == "ask-a")
        workspace.terminateAllNow()
    }

    // MARK: - Extra folders

    @Test func noFolderCanBeAdded() async throws {
        let workspace = makeWorkspace()
        engine.openGate.hold()
        let ref = workspace.newSession(in: Project.noFolderID, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.addExtraFolder(folderA)
        engine.openGate.release()
        await controller.startOrWaitForOpen()
        await controller.addExtraFolder(folderB)
        try await answered(ref, controller, in: workspace)
        #expect(engine.opened.last?.controls == [])

        #expect(await controller.suspend())
        await controller.addExtraFolder(folderA)
        #expect(controller.model.extraFolders.isEmpty)
        await controller.send("again")
        #expect(engine.requests.count == 2)
        expectAsking(engine.requests.last, in: workspace)
        workspace.terminateAllNow()
    }

    @Test func aReportedExtraFolderIsNotKept() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = await start(workspace)
        let live = try #require(engine.opened.last)
        live.emit(.extraFoldersChanged([]))
        live.emit(.extraFoldersChanged([folderA]))
        await waitUntil { controller.model.extraFolders == [folderA] }
        #expect(controller.model.extraFolders == [folderA])
        #expect(controller.request.extraFolders.isEmpty)
        try await answered(ref, controller, in: workspace)
        #expect(saved.sessionSettings[ref.sessionID]?.extraFolders == [])
        workspace.terminateAllNow()
    }

    // MARK: - Moving

    @Test(arguments: ["bypass", nil] as [String?], [false, true])
    func movingToAFolderTakesTheModeFromSettings(_ inSettings: String?, isStarted: Bool) async throws {
        engine.setResumeMode("ask-a", beneath: "plan-a")
        let workspace = makeWorkspace()
        workspace.setDefaults(SessionDefaults(permissionMode: inSettings), for: .fake)
        let (old, controller) = await start(workspace)
        await controller.setPermissionMode("plan-a")
        await controller.setModel("big")
        if isStarted { try await answered(old, controller, in: workspace) }

        let opened = engine.requests.count
        let new = try #require(workspace.changeFolder(of: old, to: folderA).ref)
        #expect(!workspace.isNoFolder(new))
        await waitUntil { engine.requests.count > opened }
        let request = try #require(engine.requests.last)
        #expect(request.permissionMode == inSettings)
        #expect(request.previousPermissionMode == nil)
        #expect(request.shownPermissionMode == nil)
        #expect(!request.hasNoFolder)
        #expect(request.model == "big")
        #expect(FolderPath.key(request.folder) == FolderPath.key(folderA))
        #expect(workspace.sessions[Project.noFolderID]?.contains { $0.ref == old } == isStarted)
        workspace.terminateAllNow()
    }

    @Test func aSavedSessionMovedOutTakesTheModeFromSettings() async throws {
        engine.setResumeMode("ask-a")
        let workspace = makeWorkspace()
        engine.list("s1", in: workspace.noFolder.folder)
        await workspace.refresh()
        workspace.selection = ref("s1")
        _ = await workspace.controller(for: ref("s1"))
        _ = try #require(workspace.changeFolder(of: ref("s1"), to: folderA).ref)
        await waitUntil { !engine.requests.isEmpty }
        #expect(engine.requests.last?.permissionMode == nil)
        #expect(engine.requests.last?.hasNoFolder == false)
        workspace.terminateAllNow()
    }

    @Test(arguments: ["bypass", "plan-a"])
    func movingIntoItForcesAskingAndDropsExtraFolders(_ mode: String) async throws {
        let workspace = makeWorkspace()
        workspace.setDefaults(SessionDefaults(permissionMode: mode), for: .fake)
        let (old, controller) = await start(in: workspace.addProject(folderA).id, workspace)
        await controller.addExtraFolder(folderB)
        #expect(controller.request.extraFolders.count == 1)
        let new = try #require(workspace.changeFolder(of: old, to: workspace.noFolder.folder).ref)
        #expect(workspace.isNoFolder(new))
        #expect(workspace.selection == new)
        await waitUntil { engine.requests.count == 2 }
        expectAsking(engine.requests.last, in: workspace)
        #expect(await workspace.controller(for: new).model.extraFolders.isEmpty)
        workspace.terminateAllNow()
    }

    @Test(arguments: [("ask-a", nil), ("plan-a", "ask-a")] as [(String, String?)])
    func clearStaysInIt(_ mode: String, beneath: String?) async throws {
        let workspace = makeWorkspace()
        workspace.setDefaults(SessionDefaults(permissionMode: "bypass"), for: .fake)
        let (old, controller) = await start(workspace)
        await controller.setPermissionMode(mode)
        let new = workspace.newSession(like: old)
        #expect(workspace.isNoFolder(new))
        await waitUntil { engine.requests.count == 2 }
        let request = try #require(engine.requests.last)
        #expect(request.hasNoFolder)
        #expect(request.permissionMode == mode)
        #expect(request.previousPermissionMode == beneath)
        workspace.terminateAllNow()
    }

    @Test func switchingAgentsKeepsAsking() async throws {
        let workspace = makeWorkspace()
        workspace.setDefaults(SessionDefaults(effort: "low", permissionMode: "full"), for: .otherFake)
        let (old, controller) = await start(workspace)
        await controller.setPermissionMode("plan-a")
        let new = try #require(workspace.changeEngine(of: old, to: .otherFake, model: "big").ref)
        #expect(workspace.isNoFolder(new))
        await waitUntil { !other.requests.isEmpty }
        expectAsking(other.requests.last, "read-b", in: workspace)
        #expect(other.requests.last?.effort == "low")
        workspace.terminateAllNow()
    }

    /// One session file can be listed under two sections.
    @Test func aSessionOpenInAProjectIsReadOnlyHere() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let (hosted, _) = await start(in: project.id, workspace)
        let copy = await workspace.controller(for: ref(hosted.sessionID))
        expectAsking(copy.request, in: workspace)
        await copy.send("hi")
        await copy.start()
        #expect(engine.requests.count == 1)
        #expect(!copy.canSend)

        let (own, _) = await start(workspace)
        let elsewhere = SessionRef(engine: .fake, sessionID: own.sessionID, projectID: project.id)
        #expect(await workspace.controller(for: elsewhere).model.lastError
            == "This session is open in No folder. Continue it there.")
        workspace.terminateAllNow()
    }

    // MARK: - Titles

    @Test(arguments: [false, true]) func aSessionInItGetsATitleUnlessItHasOne(_ isNamed: Bool) async throws {
        engine.titles.answer(.success("Packing for Chicago"))
        let workspace = makeWorkspace()
        let (ref, controller) = await start(workspace)
        await controller.send("What should I pack?")
        engine.list(ref.sessionID, title: "What should I pack?", hasTitle: isNamed, in: workspace.noFolder.folder)
        let live = try #require(engine.opened.last)
        live.emit(.turnStarted(.user))
        live.emit(.assistantText(messageID: "m1", text: "Layers"))
        await waitUntil { controller.titleTask != nil }
        await controller.titleTask?.value
        #expect(engine.titles.asked == (isNamed ? [] : ["What should I pack?"]))
        #expect(workspace.sessions[Project.noFolderID]?.map(\.title)
            == [isNamed ? "What should I pack?" : "Packing for Chicago"])
        #expect(engine.missingFolders.isEmpty)
        workspace.terminateAllNow()
    }
}
