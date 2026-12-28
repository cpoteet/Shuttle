import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceStartTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceStartTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folderA = URL(fileURLWithPath: "/tmp/shuttle-start/a", isDirectory: true)
    private let folderB = URL(fileURLWithPath: "/tmp/shuttle-start/b", isDirectory: true)
    private let folderC = URL(fileURLWithPath: "/tmp/shuttle-start/c", isDirectory: true)
    private let engine = AgentsFakeEngine(id: .fake, displayName: "A", assignsSessionIDs: false,
                                          bundledCatalog: .empty, noFolderModes: ["ask"])
    private let other = AgentsFakeEngine(id: .otherFake, displayName: "B", assignsSessionIDs: false,
                                         bundledCatalog: .empty, noFolderModes: ["ask"])

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace() -> Workspace {
        Workspace(engines: [engine, other], storage: storage, sleep: { _ in })
    }

    private var saved: WorkspaceState { WorkspaceStore(storage: storage).load() }

    private func save(_ change: (inout WorkspaceState) -> Void) {
        var state = saved
        change(&state)
        WorkspaceStore(storage: storage).save(state)
    }

    @discardableResult
    private func send(in projectID: UUID, _ workspace: Workspace, engine: EngineID = .fake) async -> SessionRef {
        let ref = workspace.newSession(in: projectID, engine: engine)
        await workspace.controller(for: ref).send("hi")
        return ref
    }

    private func openedStart(_ workspace: Workspace, in projectID: UUID? = nil) throws -> SessionRef {
        workspace.openStart(in: projectID)
        return try #require(workspace.selection)
    }

    // MARK: - Where it starts

    @Test func aLaunchSelectsNothingByItself() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        workspace.selection = await send(in: project.id, workspace)
        #expect(makeWorkspace().selection == nil)
    }

    @Test func itStartsWhereAMessageWasLastSentWithThatAgent() async throws {
        let workspace = makeWorkspace()
        let (a, b) = (workspace.addProject(folderA), workspace.addProject(folderB))
        let inA = await send(in: a.id, workspace)
        await send(in: b.id, workspace)
        #expect(workspace.startProject == b.id)
        await workspace.controller(for: inA).send("again")
        #expect(workspace.startProject == a.id)
        await send(in: Project.noFolderID, workspace, engine: .otherFake)

        let relaunched = makeWorkspace()
        let start = try openedStart(relaunched)
        #expect(start.projectID == a.id)
        #expect(start.engine == .otherFake)
        #expect(!relaunched.needsFolder(start))
        #expect(!relaunched.hasSavedHistory(start))
        workspace.terminateAllNow()
        relaunched.terminateAllNow()
    }

    @Test func aFileFromBeforeStartsInTheNewestRecentFolder() {
        let (a, b) = { ($0.addProject(folderA), $0.addProject(folderB)) }(makeWorkspace())
        save { $0.recentFolders = [folderB, folderA] }
        #expect(makeWorkspace().startProject == b.id)
        save { $0.recentFolders = [folderC, folderA] }
        #expect(makeWorkspace().startProject == nil)
        #expect(a != b)
    }

    @Test func theOnlyProjectIsTakenAndNoneIsNot() {
        let workspace = makeWorkspace()
        #expect(workspace.startProject == nil)
        let project = workspace.addProject(folderA)
        #expect(workspace.startProject == project.id)
    }

    @Test func aRemovedLastFolderAsksInsteadOfGuessing() async throws {
        let workspace = makeWorkspace()
        let (a, b, _) = (workspace.addProject(folderA), workspace.addProject(folderB), workspace.addProject(folderC))
        await send(in: a.id, workspace)
        workspace.selection = nil
        workspace.terminateAllNow()

        let relaunched = makeWorkspace()
        try await relaunched.removeProject(a.id)
        #expect(relaunched.startProject == nil)
        let start = try openedStart(relaunched, in: a.id)
        #expect(relaunched.needsFolder(start) && relaunched.isNoFolder(start))
        #expect(try openedStart(relaunched, in: b.id).projectID == b.id)
        relaunched.terminateAllNow()
    }

    // MARK: - Where an unsent message goes back to

    @Test func onlyASessionWithoutAMessageHasAStartPlace() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let unsent = workspace.newSession(in: project.id, engine: .otherFake)
        let sent = await send(in: project.id, workspace)
        let controller = await workspace.controller(for: sent)
        for _ in 0..<1000 where controller.hasNothingSaved { try await Task.sleep(for: .milliseconds(5)) }
        #expect(workspace.startPlace(ofSession: unsent.sessionID)
            == StartPlace(projectID: project.id, engine: .otherFake))
        #expect(workspace.startPlace(ofSession: sent.sessionID) == nil)
        #expect(workspace.startPlace(ofSession: "unknown") == nil)
        workspace.terminateAllNow()
    }

    @Test func aStartOpensAtItsPlaceWithItsAgent() async throws {
        let workspace = makeWorkspace()
        let (a, b) = (workspace.addProject(folderA), workspace.addProject(folderB))
        await send(in: a.id, workspace)
        workspace.openStart(at: StartPlace(projectID: b.id, engine: .otherFake))
        let start = try #require(workspace.selection)
        #expect(start.projectID == b.id && start.engine == .otherFake)
        #expect(workspace.isUnusedStart(start) && !workspace.needsFolder(start))
        workspace.terminateAllNow()
    }

    @Test func aStartWithoutAFolderStaysWithoutOne() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await send(in: project.id, workspace)
        let place = try #require(workspace.startPlace(
            ofSession: workspace.newSession(in: Project.noFolderID, engine: .fake).sessionID))
        workspace.openStart(at: place)
        let start = try #require(workspace.selection)
        #expect(workspace.isNoFolder(start) && !workspace.needsFolder(start))
        workspace.terminateAllNow()
    }

    @Test func aStartThatStillNeededAFolderAsksAgain() throws {
        let workspace = makeWorkspace()
        let place = try #require(workspace.startPlace(ofSession: try openedStart(workspace).sessionID))
        #expect(place.projectID == nil)
        workspace.openStart(at: place)
        #expect(workspace.needsFolder(try #require(workspace.selection)))
        workspace.terminateAllNow()
    }

    @Test func aStartThatStillNeededAFolderAsksEvenWithAProjectToStartIn() async throws {
        let workspace = makeWorkspace()
        let place = try #require(workspace.startPlace(ofSession: try openedStart(workspace).sessionID))
        await send(in: workspace.addProject(folderA).id, workspace)
        #expect(workspace.startProject != nil)
        workspace.openStart(at: place)
        #expect(workspace.needsFolder(try #require(workspace.selection)))
        workspace.terminateAllNow()
    }

    @Test func aSessionWhoseFirstMessageNeverArrivedStillHasAStartPlace() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        engine.failOpens()
        let ref = await send(in: project.id, workspace)
        #expect(await workspace.controller(for: ref).hasUnsentMessages)
        #expect(workspace.startPlace(ofSession: ref.sessionID) == StartPlace(projectID: project.id, engine: .fake))
        workspace.terminateAllNow()
    }

    @Test func aStartWhoseProjectOrAgentIsGoneOpensWhereOneWould() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await send(in: project.id, workspace)
        workspace.openStart(at: StartPlace(projectID: UUID(), engine: EngineID(rawValue: "gone")))
        let start = try #require(workspace.selection)
        #expect(start.projectID == project.id && start.engine == .fake)
        workspace.terminateAllNow()
    }

    // MARK: - Without a folder yet

    @Test func choosingAFolderSettlesIt() throws {
        let workspace = makeWorkspace()
        let start = try openedStart(workspace)
        #expect(workspace.needsFolder(start))
        let moved = try #require(workspace.changeFolder(of: start, to: folderA).ref)
        #expect(!workspace.needsFolder(moved) && !workspace.needsFolder(start))
        #expect(workspace.projects.map(\.id) == [moved.projectID])
        #expect(workspace.isUnusedStart(moved))
        workspace.terminateAllNow()
    }

    @Test func choosingNoFolderSettlesItInPlace() throws {
        let workspace = makeWorkspace()
        let start = try openedStart(workspace)
        #expect(workspace.changeFolder(of: start, to: workspace.noFolder.folder) == .switched(start))
        #expect(!workspace.needsFolder(start))
        #expect(workspace.changeFolder(of: start, to: workspace.noFolder.folder)
            == .refused("This session already has no folder."))
        workspace.terminateAllNow()
    }

    @Test func itStillNeedsOneWithAnotherAgentOrCleared() throws {
        let workspace = makeWorkspace()
        let start = try openedStart(workspace)
        let switched = try #require(workspace.changeEngine(of: start, to: .otherFake, model: "m").ref)
        #expect(workspace.needsFolder(switched) && workspace.isUnusedStart(switched))
        #expect(workspace.needsFolder(workspace.newSession(like: switched)))
        #expect(!workspace.needsFolder(workspace.newSession(in: Project.noFolderID, engine: .fake)))
        workspace.terminateAllNow()
    }

    // MARK: - Leaving it

    @Test func anUnusedStartCanBeDropped() throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let start = try openedStart(workspace)
        #expect(workspace.sessions[project.id]?.map(\.ref) == [start])
        workspace.selection = nil
        workspace.dropStart(start)
        #expect(workspace.sessions[project.id] == [])
        #expect(workspace.hostedController(for: start) == nil)
        workspace.terminateAllNow()
    }

    @Test func aUsedStartAndTheUsersOwnNewSessionStay() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let start = try openedStart(workspace)
        await workspace.controller(for: start).send("hi")
        let own = workspace.newSession(in: project.id, engine: .fake)
        for ref in [start, own] {
            #expect(!workspace.isUnusedStart(ref))
            workspace.dropStart(ref)
            #expect(workspace.hostedController(for: ref) != nil)
        }
        workspace.terminateAllNow()
    }

    @Test func quittingOnItSavesNothingOfIt() async throws {
        let workspace = makeWorkspace()
        _ = workspace.addProject(folderA)
        workspace.isInFront = true
        let start = try openedStart(workspace)
        workspace.threadShown(await workspace.controller(for: start), of: start)
        workspace.isInFront = false
        workspace.terminateAllNow()
        workspace.save()
        let file = try String(contentsOf: WorkspaceStore(storage: storage).file, encoding: .utf8)
        #expect(!file.contains(start.sessionID))
    }

    @Test func anAssignedIDIsSavedWithTheFirstMessage() async throws {
        let assigning = AgentsFakeEngine(id: .fake, assignedIDs: ["agent-1"])
        let workspace = Workspace(engines: [assigning], storage: storage, sleep: { _ in })
        _ = workspace.addProject(folderA)
        let start = try openedStart(workspace)
        let controller = await workspace.controller(for: start)
        await controller.startOrWaitForOpen()
        while workspace.agentSessionID(of: start) != "agent-1" { try await Task.sleep(for: .milliseconds(5)) }
        workspace.save()
        #expect(saved.aliases.isEmpty)

        await controller.send("hi")
        #expect(saved.aliases == [start.sessionID: "agent-1"])
        workspace.terminateAllNow()
    }

    @Test func aCopyStillNeedsAFolder() throws {
        let workspace = makeWorkspace()
        let start = try openedStart(workspace)
        #expect(workspace.needsFolder(workspace.copySession(start, title: "Copy")))
        workspace.terminateAllNow()
    }

    // MARK: - A notification click at launch

    @Test(arguments: [true, false]) func aNotifiedSessionWinsAtLaunch(clickComesFirst: Bool) async throws {
        let project = makeWorkspace().addProject(folderA)
        engine.list("s1", in: folderA)
        let notified = SessionRef(engine: .fake, sessionID: "s1", projectID: project.id)
        let workspace = makeWorkspace()
        if clickComesFirst { workspace.selectNotified(notified) }
        let start = try openedStart(workspace)
        if !clickComesFirst { workspace.selectNotified(notified) }
        #expect(workspace.selection == start)
        await workspace.refresh()
        #expect(workspace.selection == notified)
        workspace.terminateAllNow()
    }
}
