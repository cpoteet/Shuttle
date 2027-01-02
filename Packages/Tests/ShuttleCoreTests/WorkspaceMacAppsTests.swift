import Foundation
import Testing
@testable import ShuttleCore

// See docs/notes/implementation-notes.md#mac-apps-for-claude
@MainActor
final class WorkspaceMacAppsTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleMacAppsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-mac-apps/a", isDirectory: true)
    private let engine = AgentsFakeEngine(id: .fake)
    private let other = AgentsFakeEngine(id: .otherFake)

    deinit { try? FileManager.default.removeItem(at: storage) }

    private func makeWorkspace() -> Workspace { Workspace(engines: [engine, other], storage: storage) }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Open, with a finished reply.
    private func used(_ workspace: Workspace) async throws -> (SessionRef, SessionController) {
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.send("hello")
        let session = try #require(engine.opened.last)
        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(WorkspaceServersTests.usage))
        await waitUntil { !controller.model.turns.isEmpty && !controller.model.isTurnRunning && controller.canSuspend }
        return (ref, controller)
    }

    @Test func oldStateReadsAsOff() throws {
        let old = try JSONDecoder().decode(SessionSettings.self, from: Data(#"{"model":"m"}"#.utf8))
        #expect(!old.usesMacApps)
        #expect(!old.request(folder: folder).usesMacApps)
    }

    @Test func itComesBackWithTheSession() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await used(workspace)
        await workspace.setMacApps(true, in: ref)
        #expect(controller.model.usesMacApps && controller.model.hasMacApps)
        workspace.terminateAllNow()
        let stored = try #require(WorkspaceStore(storage: storage).load().sessionSettings[ref.sessionID])
        #expect(stored.usesMacApps && stored.request(folder: folder).usesMacApps)
    }

    @Test func aQuietSessionRestartsAtOnceAndGoesOn() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await used(workspace)
        #expect(engine.requests.last?.usesMacApps == false)
        await workspace.setMacApps(true, in: ref)
        await waitUntil { self.engine.requests.count == 2 && controller.canSuspend }
        #expect(engine.requests.last?.usesMacApps == true)
        #expect(engine.requests.last?.resumeSessionID == ref.sessionID)
        #expect(!controller.model.waitsToRestart)
        workspace.terminateAllNow()
    }

    @Test func aRunningReplyEndsFirst() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await used(workspace)
        let session = try #require(engine.opened.last)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        await workspace.setMacApps(true, in: ref)
        #expect(controller.model.waitsToRestart && engine.requests.count == 1)
        await controller.send("second")
        #expect(engine.opened.map(\.sent) == [["hello", "second"]])
        session.emit(.turnFinished(WorkspaceServersTests.usage))
        await waitUntil { !controller.model.isTurnRunning }
        #expect(engine.requests.count == 1, "the second message has no answer yet")
        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(WorkspaceServersTests.usage))
        await waitUntil { self.engine.requests.count == 2 && controller.canSuspend }
        #expect(engine.requests.count == 2 && engine.requests.last?.usesMacApps == true)
        #expect(engine.opened.map(\.sent) == [["hello", "second"], []])
        workspace.terminateAllNow()
    }

    @Test func onAndOffAgainRestartsNothing() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await used(workspace)
        let session = try #require(engine.opened.last)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        await workspace.setMacApps(true, in: ref)
        await workspace.setMacApps(false, in: ref)
        #expect(!controller.model.waitsToRestart && !controller.model.usesMacApps)
        session.emit(.turnFinished(WorkspaceServersTests.usage))
        await waitUntil { controller.canSuspend }
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.requests.count == 1)
        workspace.terminateAllNow()
    }

    /// The agent can use them until then, so the label may not go first.
    @Test func turnedOffDuringAReplyItShowsUntilTheRestart() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await used(workspace)
        await workspace.setMacApps(true, in: ref)
        await waitUntil { self.engine.requests.count == 2 && controller.canSuspend }
        let session = try #require(engine.opened.last)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        await workspace.setMacApps(false, in: ref)
        #expect(!controller.model.usesMacApps && controller.model.hasMacApps)
        session.emit(.turnFinished(WorkspaceServersTests.usage))
        await waitUntil { self.engine.requests.count == 3 && controller.canSuspend }
        #expect(!controller.model.hasMacApps && engine.requests.last?.usesMacApps == false)
        workspace.terminateAllNow()
    }

    @Test func nothingInheritsIt() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await used(workspace)
        await workspace.setMacApps(true, in: ref)
        await waitUntil { self.engine.requests.count == 2 && controller.canSuspend }
        let elsewhere = URL(fileURLWithPath: "/tmp/shuttle-mac-apps/b", isDirectory: true)
        let others = [
            workspace.newSession(in: ref.projectID, engine: .fake), workspace.newSession(like: ref),
            workspace.copySession(ref, title: "Copy"), workspace.startSubSession(of: ref, title: "Sub", model: nil),
            try #require(workspace.changeFolder(of: ref, to: elsewhere).ref),
        ]
        for other in others { #expect(await !workspace.controller(for: other).request.usesMacApps) }
        #expect(await workspace.controller(for: ref).request.usesMacApps)
        workspace.terminateAllNow()
    }

    @Test func anUnusedSessionKeepsItInAnotherFolderButNotWithAnotherAgent() async throws {
        let workspace = makeWorkspace()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        await workspace.controller(for: ref).startOrWaitForOpen()
        await workspace.setMacApps(true, in: ref)
        let elsewhere = URL(fileURLWithPath: "/tmp/shuttle-mac-apps/b", isDirectory: true)
        let moved = try #require(workspace.changeFolder(of: ref, to: elsewhere).ref)
        let controller = await workspace.controller(for: moved)
        #expect(controller.request.usesMacApps && controller.model.usesMacApps)
        await controller.startOrWaitForOpen()
        let changed = try #require(workspace.changeEngine(of: moved, to: .otherFake, model: "m").ref)
        #expect(await !workspace.controller(for: changed).request.usesMacApps)
        workspace.terminateAllNow()
    }

    /// The first session stays, so the second is a new one.
    @Test func aSessionWhoseFirstMessageFailedDoesNotPassItOn() async throws {
        let workspace = makeWorkspace()
        engine.failOpens(true)
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await workspace.setMacApps(true, in: ref)
        await controller.send("hello")
        await waitUntil { controller.model.hasItems && !controller.isBusy }
        let elsewhere = URL(fileURLWithPath: "/tmp/shuttle-mac-apps/b", isDirectory: true)
        let moved = try #require(workspace.changeFolder(of: ref, to: elsewhere).ref)
        #expect(workspace.hasSavedHistory(ref))
        #expect(await !workspace.controller(for: moved).request.usesMacApps)
        workspace.terminateAllNow()
    }

    @Test func anotherServersSwitchIsNotThisOnes() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await used(workspace)
        let session = try #require(engine.opened.last)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        await workspace.setToolServer(.fake("account", source: .account, startsOn: false), on: true, in: ref)
        #expect(controller.model.waitsToRestart && !controller.model.macAppsWait)
        await workspace.setMacApps(true, in: ref)
        #expect(controller.model.macAppsWait)
        workspace.terminateAllNow()
    }

    @Test func anAgentWithoutTheChoiceSaysNothing() async {
        #expect(await makeWorkspace().appControlState(of: .fake) == nil)
    }
}
