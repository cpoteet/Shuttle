import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceListingTests {
    private let root = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceListingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folderA = URL(fileURLWithPath: "/tmp/shuttle-listing/a", isDirectory: true)
    private let folderB = URL(fileURLWithPath: "/tmp/shuttle-listing/b", isDirectory: true)
    private let first = AgentsFakeEngine(id: .fake, displayName: "A")
    private let second = AgentsFakeEngine(id: .otherFake, displayName: "B")

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWorkspace() -> Workspace {
        Workspace(engines: [first, second], storage: root.appending(path: "storage"), sleep: { _ in })
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func ids(_ workspace: Workspace, _ project: Project) -> Set<String> {
        Set(workspace.sessions[project.id]?.map(\.ref.sessionID) ?? [])
    }

    private func ref(_ id: String, _ engine: AgentsFakeEngine, _ project: Project) -> SessionRef {
        SessionRef(engine: engine.descriptor.id, sessionID: id, projectID: project.id)
    }

    // MARK: - Listing

    @Test func eachEngineIsAskedOnceForAllProjects() async {
        first.list("a1", in: folderA)
        first.list("a2", in: folderB)
        second.list("b1", in: folderB)
        let workspace = makeWorkspace()
        let (a, b) = (workspace.addProject(folderA), workspace.addProject(folderB))
        await workspace.refresh()
        #expect(first.listingCalls == [[workspace.noFolder.folder, a.folder, b.folder]])
        #expect(second.listingCalls == [[workspace.noFolder.folder, a.folder, b.folder]])
        #expect(workspace.sessions[a.id]?.map(\.ref) == [ref("a1", first, a)])
        #expect(Set(workspace.sessions[b.id]?.map(\.ref) ?? []) == [ref("a2", first, b), ref("b1", second, b)])
    }

    @Test func failedListingKeepsRows() async {
        first.list("a1", in: folderA)
        second.list("b1", title: "Kept", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let kept = ref("b1", second, project)
        workspace.selection = kept
        workspace.rename(kept, to: "Mine")

        second.failListings(true)
        first.list("a2", in: folderA)
        await workspace.refresh()
        #expect(ids(workspace, project) == ["a1", "a2", "b1"])
        #expect(workspace.sessions[project.id]?.first { $0.ref == kept }?.title == "Mine")
        #expect(workspace.selection == kept)
        #expect(workspace.hasSavedHistory(kept))
    }

    @Test func slowEngineDoesNotHoldTheOther() async {
        first.list("a1", in: folderA)
        second.list("b1", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()

        first.list("a2", in: folderA)
        second.list("b2", in: folderA)
        second.holdListings()
        var hasReturned = false
        let refreshing = Task {
            await workspace.refresh()
            hasReturned = true
        }
        await waitUntil { second.heldListings == 1 && ids(workspace, project).count == 3 }
        #expect(ids(workspace, project) == ["a1", "a2", "b1"])
        #expect(!hasReturned)

        second.releaseListings()
        await refreshing.value
        #expect(ids(workspace, project) == ["a1", "a2", "b1", "b2"])
    }

    @Test func aStaleListingIsDroppedPerEngine() async throws {
        first.list("a1", in: folderA)
        second.list("b1", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        first.holdListings()
        let all = Task { await workspace.refresh() }
        await waitUntil { first.heldListings == 1 && ids(workspace, project) == ["b1"] }

        await workspace.refresh(projects: [project.id], engines: [.otherFake])
        first.releaseListings()
        await all.value
        #expect(ids(workspace, project) == ["a1", "b1"])
    }

    @Test func rowsMatchATrailingSlashFolder() async {
        first.list("a1", in: folderA)
        let slashed = Project(folder: URL(fileURLWithPath: "/tmp/shuttle-listing/a/", isDirectory: true), name: "a")
        let bare = URL(filePath: "/tmp/shuttle-listing/a", directoryHint: .notDirectory)
        first.answer(for: slashed.folder, with: bare)
        var state = WorkspaceState()
        state.projects = [slashed]
        WorkspaceStore(storage: root.appending(path: "storage")).save(state)
        let workspace = makeWorkspace()
        await workspace.refresh()
        #expect(ids(workspace, slashed) == ["a1"])
    }

    @Test func rowsMatchASymlinkedFolder() async throws {
        let real = root.appending(path: "real", directoryHint: .isDirectory)
        let link = root.appending(path: "link", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: real)
        first.list("a1", in: real)
        let workspace = makeWorkspace()
        let project = workspace.addProject(link)
        await workspace.refresh()
        #expect(first.listingCalls == [[workspace.noFolder.folder, project.folder]])
        #expect(project.folder.lastPathComponent == "link")
        #expect(ids(workspace, project) == ["a1"])
    }

    // MARK: - Selection

    @Test func restoredSelectionWaitsForItsOwnEngine() async {
        second.list("b1", in: folderA)
        let earlier = makeWorkspace()
        let project = earlier.addProject(folderA)
        let restored = ref("b1", second, project)
        earlier.selection = restored

        let workspace = makeWorkspace()
        second.failListings(true)
        await workspace.refresh()
        #expect(workspace.selection == restored)

        second.failListings(false)
        second.holdListings()
        let refreshing = Task { await workspace.refresh() }
        await waitUntil { second.heldListings == 1 && first.listingCalls.count == 2 }
        #expect(workspace.selection == restored)
        second.releaseListings()
        await refreshing.value
        #expect(workspace.selection == restored)
    }

    @Test func selectionGoneInItsOwnEngineIsCleared() async {
        let earlier = makeWorkspace()
        let project = earlier.addProject(folderA)
        earlier.selection = ref("b1", second, project)

        let workspace = makeWorkspace()
        first.holdListings()
        first.list("b1", in: folderA)
        let refreshing = Task { await workspace.refresh() }
        await waitUntil { workspace.selection == nil }
        #expect(workspace.selection == nil)
        first.releaseListings()
        await refreshing.value
        #expect(workspace.selection == nil)
    }

    @Test func notifiedSessionWaitsForItsOwnEngine() async {
        second.list("b1", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        second.failListings(true)
        await workspace.refresh()
        let notified = ref("b1", second, project)
        workspace.selectNotified(notified)
        #expect(workspace.selection == nil)

        second.failListings(false)
        await workspace.refresh()
        #expect(workspace.selection == notified)
    }

    // MARK: - Delete

    @Test func deleteDuringFailedListingThrows() async throws {
        second.list("b1", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let doomed = ref("b1", second, project)
        workspace.selection = doomed
        workspace.rename(doomed, to: "Mine")
        await workspace.controller(for: doomed).setPermissionMode("ro")

        second.failListings(true)
        await #expect(throws: ListingRefused.self) { try await workspace.delete(doomed) }
        #expect(second.deletions.isEmpty)
        #expect(workspace.selection == doomed)
        #expect(workspace.canDelete(doomed))
        #expect(workspace.sessions[project.id]?.map(\.title) == ["Mine"])
        let reloaded = makeWorkspace()
        #expect(await reloaded.controller(for: doomed).request.permissionMode == "ro")
    }

    /// Ends the turn of a message sent before, and waits for the refresh that follows.
    private func finishTurn(_ engine: AgentsFakeEngine, _ controller: SessionController) async throws {
        let session = try #require(engine.opened.first)
        let listings = engine.listingCalls.count
        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
                                             cacheReadTokens: 0, durationMs: nil, outcome: .completed)))
        await waitUntil { !controller.isBusy && engine.listingCalls.count > listings }
        try #require(!controller.isBusy)
    }

    @Test func anUnusedSessionIsDeletedWithoutAskingItsAgent() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        second.failListings(true)
        let unused = workspace.newSession(in: project.id, engine: .otherFake)
        workspace.selection = unused
        workspace.rename(unused, to: "Draft")
        await waitUntil { second.opened.count == 1 }

        try await workspace.delete(unused)
        #expect(workspace.sessions[project.id] == [])
        #expect(workspace.selection == nil)
        #expect(second.opened.first?.closeCalls == 1)
        #expect(second.deletions.isEmpty)
        #expect(second.listingCalls.allSatisfy { $0 == [workspace.noFolder.folder, project.folder] })
    }

    @Test func aSessionOnceListedIsNotDeletedWithoutAskingItsAgent() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let empty = workspace.newSession(in: project.id, engine: .otherFake)
        second.list(empty.sessionID, in: folderA)
        await workspace.refresh()
        second.unlistAll()
        await workspace.refresh()
        second.failListings(true)
        await #expect(throws: ListingRefused.self) { try await workspace.delete(empty) }
        #expect(workspace.sessions[project.id]?.map(\.ref) == [empty])
        workspace.terminateAllNow()
    }

    @Test func aRestoredSessionWithoutHistoryStillAsksItsAgent() async throws {
        let earlier = makeWorkspace()
        let project = earlier.addProject(folderA)
        earlier.selection = ref("b1", second, project)
        let workspace = makeWorkspace()
        second.failListings(true)
        _ = await workspace.controller(for: ref("b1", second, project))
        await #expect(throws: ListingRefused.self) { try await workspace.delete(ref("b1", second, project)) }
        #expect(workspace.selection == ref("b1", second, project))
    }

    @Test func aFailedDeleteKeepsASessionNotYetListed() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        second.failListings(true)
        let live = workspace.newSession(in: project.id, engine: .otherFake)
        workspace.selection = live
        let controller = await workspace.controller(for: live)
        await controller.startOrWaitForOpen()
        await controller.send("first")
        try await finishTurn(second, controller)

        await #expect(throws: ListingRefused.self) { try await workspace.delete(live) }
        #expect(workspace.sessions[project.id]?.map(\.ref) == [live])
        #expect(await workspace.controller(for: live) === controller)
        #expect(controller.canSend)
        #expect(second.opened.first?.closeCalls == 0)
        workspace.terminateAllNow()
    }

    @Test func aMessageSentWhileADeleteListsStopsTheDelete() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let live = workspace.newSession(in: project.id, engine: .otherFake)
        let controller = await workspace.controller(for: live)
        await controller.startOrWaitForOpen()
        await controller.send("first")
        try await finishTurn(second, controller)
        second.holdListings()
        let deleting = Task { try await workspace.delete(live) }
        await waitUntil { second.heldListings >= 1 }
        await controller.send("hi")
        second.releaseListings()
        await #expect(throws: SessionIsRunning.self) { try await deleting.value }
        #expect(second.opened.first?.closeCalls == 0)
        #expect(workspace.sessions[project.id]?.map(\.ref) == [live])
        workspace.terminateAllNow()
    }

    @Test func aReplyFinishedWhileADeleteListsStopsTheDelete() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let live = workspace.newSession(in: project.id, engine: .otherFake)
        workspace.rename(live, to: "Mine")
        let controller = await workspace.controller(for: live)
        await controller.startOrWaitForOpen()
        await controller.send("first")
        try await finishTurn(second, controller)
        second.holdListings()
        let deleting = Task { try await workspace.delete(live) }
        await waitUntil { second.heldListings >= 1 }
        await controller.send("hi")
        try await finishTurn(second, controller)
        second.releaseListings()
        await #expect(throws: SessionIsRunning.self) { try await deleting.value }
        #expect(workspace.sessions[project.id]?.map(\.title) == ["Mine"])
        workspace.terminateAllNow()
    }

    @Test func aDeletedRowStaysGoneWhenTheNextListingFails() async throws {
        first.list("a1", in: folderA)
        second.list("b1", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        second.failListingsAfterDelete()
        try await workspace.delete(ref("b1", second, project))
        #expect(second.deletions == ["b1"])
        #expect(ids(workspace, project) == ["a1"])
    }

    @Test func deletingForARemovedProjectForgetsNothing() async throws {
        second.list("b1", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let gone = ref("b1", second, project)
        await workspace.controller(for: gone).setPermissionMode("ro")
        try await workspace.removeProject(project.id)
        await #expect(throws: (any Error).self) { try await workspace.delete(gone) }

        let again = workspace.addProject(folderA)
        #expect(await workspace.controller(for: ref("b1", second, again)).request.permissionMode == "ro")
    }

    // MARK: - History watching

    @Test func historyChangeAsksOnlyThatEngine() async {
        let shared = root.appending(path: "history", directoryHint: .isDirectory)
        second.setHistoryDirectories([shared])
        first.setHistoryDirectories([root.appending(path: "elsewhere", directoryHint: .isDirectory)])
        let workspace = makeWorkspace()
        let (a, b) = (workspace.addProject(folderA), workspace.addProject(folderB))
        workspace.startWatchingHistory(streamingEvents: false)
        await workspace.historyDirectoriesResolved()

        second.list("b1", in: folderB)
        let changed = HistoryWatcher.canonicalPath(shared.appending(path: "x.jsonl"))
        await workspace.historyChanged(paths: [changed])
        let pending = workspace.pendingHistoryRefreshes
        #expect(pending.count == 1)
        for refresh in pending { await refresh.value }
        #expect(second.listingCalls == [[workspace.noFolder.folder, a.folder, b.folder]])
        #expect(first.listingCalls.isEmpty)
        #expect(ids(workspace, b) == ["b1"])
    }
}
