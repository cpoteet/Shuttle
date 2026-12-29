import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceServersTests {
    let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleServersTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let folder = URL(fileURLWithPath: "/tmp/shuttle-servers/a", isDirectory: true)
    let otherFolder = URL(fileURLWithPath: "/tmp/shuttle-servers/b", isDirectory: true)
    let engine = AgentsFakeEngine(id: .fake)
    let other = AgentsFakeEngine(id: .otherFake)
    let account = ToolServer.fake("account", source: .account, startsOn: false)
    let own = ToolServer.fake("own")
    static let usage = TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0,
                                 durationMs: 1, outcome: .completed)

    deinit { try? FileManager.default.removeItem(at: storage) }

    func makeWorkspace() -> Workspace { Workspace(engines: [engine, other], storage: storage) }

    func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func choices(on: [ToolServer] = [], off: [ToolServer] = []) -> ToolServerChoices {
        var choices = ToolServerChoices()
        for server in on { choices.set(server, on: true) }
        for server in off { choices.set(server, on: false) }
        return choices
    }

    /// Open, with a finished reply.
    func used(_ ref: SessionRef, in workspace: Workspace, on engine: AgentsFakeEngine? = nil) async throws
        -> SessionController {
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.send("hello")
        let session = try #require((engine ?? self.engine).opened.last)
        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(Self.usage))
        await waitUntil { !controller.model.turns.isEmpty && !controller.model.isTurnRunning && controller.canSuspend }
        return controller
    }

    private func request(of ref: SessionRef, in workspace: Workspace) async -> SessionRequest {
        await workspace.controller(for: ref).request
    }

    // MARK: - What a session starts with

    @Test func aNewSessionCopiesTheDefaults() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        workspace.setServerDefault(account, on: true, for: .fake)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        #expect(await request(of: ref, in: workspace).toolServers == choices(on: [account]))
        workspace.setServerDefault(account, on: false, for: .fake)
        #expect(await request(of: ref, in: workspace).toolServers == choices(on: [account]))
        let next = workspace.newSession(in: project.id, engine: .fake)
        #expect(await request(of: next, in: workspace).toolServers == ToolServerChoices())
        #expect(workspace.serverDefaults(for: .otherFake) == ToolServerChoices())
        workspace.terminateAllNow()
    }

    @Test func clearAndAnotherFolderStartFromTheDefaults() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        workspace.setServerDefault(own, on: false, for: .fake)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let controller = try await used(ref, in: workspace)
        controller.setToolServers(choices(on: [account]))
        let cleared = workspace.newSession(like: ref)
        #expect(await request(of: cleared, in: workspace).toolServers == choices(off: [own]))
        let moved = try #require(workspace.changeFolder(of: ref, to: otherFolder).ref)
        #expect(await request(of: moved, in: workspace).toolServers == choices(off: [own]))
        workspace.terminateAllNow()
    }

    @Test func anUnusedSessionKeepsItsChoicesInAnotherFolder() async throws {
        let workspace = makeWorkspace()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        await workspace.controller(for: ref).setToolServers(choices(on: [account]))
        let moved = try #require(workspace.changeFolder(of: ref, to: otherFolder).ref)
        #expect(await request(of: moved, in: workspace).toolServers == choices(on: [account]))
        workspace.terminateAllNow()
    }

    @Test(arguments: [false, true]) func copiesAndSubSessionsKeepTheChoices(chosen: Bool) async throws {
        let workspace = makeWorkspace()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = try await used(ref, in: workspace)
        let expected = chosen ? choices(on: [account]) : nil
        if chosen { controller.setToolServers(choices(on: [account])) } else { controller.setToolServers(nil) }
        #expect(await request(of: workspace.copySession(ref, title: "Copy"), in: workspace).toolServers == expected)
        let sub = workspace.startSubSession(of: ref, title: "Sub", model: nil)
        #expect(await request(of: sub, in: workspace).toolServers == expected)
        workspace.terminateAllNow()
    }

    @Test func changingTheAgentTakesThatAgentsDefaults() async throws {
        let workspace = makeWorkspace()
        workspace.setServerDefault(own, on: false, for: .otherFake)
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        controller.setToolServers(choices(on: [account]))
        let new = try #require(workspace.changeEngine(of: ref, to: .otherFake, model: "m").ref)
        #expect(await request(of: new, in: workspace).toolServers == choices(off: [own]))
        workspace.terminateAllNow()
    }

    @Test func aModelChangeStoresNothingAboutServers() async throws {
        engine.list("saved", in: folder)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        let controller = await workspace.controller(for: ref)
        await controller.setModel("m2")
        #expect(controller.request.toolServers == nil)
        let stored = WorkspaceStore(storage: storage).load().sessionSettings["saved"]
        #expect(stored?.model == "m2")
        #expect(stored?.toolServers == nil)
        workspace.terminateAllNow()
    }

    @Test func defaultsSurviveARelaunchAndAModelDefault() {
        let workspace = makeWorkspace()
        workspace.setServerDefault(account, on: true, for: .fake)
        workspace.setDefaults(SessionDefaults(model: "m"), for: .fake)
        #expect(workspace.serverDefaults(for: .fake) == choices(on: [account]))
        #expect(makeWorkspace().serverDefaults(for: .fake) == choices(on: [account]))
    }

    // MARK: - The list

    @Test func theListIsNotReadOnItsOwn() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        _ = try await used(workspace.newSession(in: project.id, engine: .fake), in: workspace)
        #expect(engine.serverFolders.isEmpty)
        #expect(workspace.toolServers(of: .fake, in: folder) == nil)
        workspace.terminateAllNow()
    }

    @Test func theListIsKeptPerFolderAndReadAgainAfterTenMinutes() async throws {
        let clock = TestDate()
        engine.setToolServers(.success(ToolServerList(servers: [own])))
        let workspace = Workspace(engines: [engine, other], storage: storage, now: { clock.now })
        await workspace.refreshToolServers(of: .fake, in: folder)
        await workspace.refreshToolServers(of: .fake, in: folder)
        #expect(engine.serverFolders == [folder])
        #expect(workspace.toolServers(of: .fake, in: folder)?.servers == [own])
        #expect(workspace.toolServers(of: .fake, in: otherFolder) == nil)
        #expect(workspace.toolServers(of: .otherFake, in: folder) == nil)
        clock.advance(601)
        engine.setToolServers(.success(ToolServerList(servers: [own, account])))
        await workspace.refreshToolServers(of: .fake, in: folder)
        #expect(workspace.toolServers(of: .fake, in: folder)?.servers == [own, account])
        #expect(makeWorkspace().toolServers(of: .fake, in: folder)?.servers == [own, account], "saved")
    }

    @Test func aListThatCannotBeReadKeepsTheLastOneAndSaysSo() async throws {
        let workspace = makeWorkspace()
        engine.setToolServers(.failure(CatalogRefused()))
        await workspace.refreshToolServers(of: .fake, in: folder)
        #expect(workspace.toolServers(of: .fake, in: folder) == nil)
        #expect(workspace.toolServersAreUnread(of: .fake, in: folder))
        engine.setToolServers(.success(ToolServerList(servers: [own])))
        await workspace.refreshToolServers(of: .fake, in: folder)
        #expect(!workspace.toolServersAreUnread(of: .fake, in: folder))
    }

    @Test func turningAccountServersOnReadsTheListAnew() async throws {
        engine.setToolServers(.success(ToolServerList(servers: [own], accountServersAreOff: true)))
        let workspace = makeWorkspace()
        await workspace.refreshToolServers(of: .fake, in: nil)
        engine.failTurningOn(true)
        #expect(await workspace.turnOnAccountServers(of: .fake) != nil)
        #expect(workspace.toolServers(of: .fake, in: nil)?.accountServersAreOff == true)
        engine.failTurningOn(false)
        engine.setToolServers(.success(ToolServerList(servers: [own, account])))
        #expect(await workspace.turnOnAccountServers(of: .fake) == nil)
        #expect(workspace.toolServers(of: .fake, in: nil) == ToolServerList(servers: [own, account]))
    }

    @Test func turningOnDoesNotTrustAReadingThatWasUnderWay() async throws {
        engine.setToolServers(.success(ToolServerList(servers: [own], accountServersAreOff: true)))
        let workspace = makeWorkspace()
        engine.serversGate.hold()
        let first = Task { await workspace.refreshToolServers(of: .fake, in: nil) }
        await waitUntil { self.engine.serversGate.waiting == 1 }
        engine.setToolServers(.success(ToolServerList(servers: [own, account])))
        let turnOn = Task { await workspace.turnOnAccountServers(of: .fake) }
        try await Task.sleep(for: .milliseconds(50))
        engine.serversGate.release()
        await first.value
        #expect(await turnOn.value == nil)
        #expect(workspace.toolServers(of: .fake, in: nil)?.servers == [own, account])
        engine.failTurningOn(true)
        #expect(await workspace.turnOnAccountServers(of: .fake) == nil, "they are on, so there is no problem to show")
    }

    @Test func theFolderlessPlaceIsMadeBeforeItIsRead() async {
        let workspace = makeWorkspace()
        await workspace.refreshToolServers(of: .fake, in: nil)
        #expect(engine.serverFolders == [workspace.noFolder.folder])
        #expect(engine.missingFolders.isEmpty)
        #expect(FileManager.default.fileExists(atPath: workspace.noFolder.folder.path))
    }

    @Test func whoWaitsForAnOpenGetsTheProcessThatTakesItsPlace() async throws {
        let workspace = makeWorkspace()
        engine.openGate.hold()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        await waitUntil { self.engine.openGate.waiting == 1 }
        let controller = await workspace.controller(for: ref)
        await workspace.setToolServer(account, on: true, in: ref)
        let waiting = Task { @MainActor in
            await controller.startOrWaitForOpen()
            return controller.liveSession != nil
        }
        try await Task.sleep(for: .milliseconds(50))
        engine.openGate.release()
        #expect(await waiting.value)
        #expect(engine.requests.count == 2)
        workspace.terminateAllNow()
    }

    @Test func aModePickedAfterAMessageDoesNotReachIt() async throws {
        let workspace = makeWorkspace()
        engine.openGate.hold()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        await waitUntil { self.engine.openGate.waiting == 1 }
        let controller = await workspace.controller(for: ref)
        await controller.setPermissionMode("plan")
        await controller.send("only a plan")
        await workspace.setToolServer(account, on: true, in: ref)
        await controller.setPermissionMode("everything")
        engine.openGate.release()
        await waitUntil { self.engine.opened.last?.controls.contains(.setPermissionMode("everything")) == true }
        #expect(engine.requests.count == 2)
        #expect(engine.requests.last?.permissionMode == "plan")
        #expect(engine.opened.last?.sent == ["only a plan"])
        #expect(engine.opened.last?.controls == [.setPermissionMode("everything")])
        workspace.terminateAllNow()
    }

    @Test func aForkTheAgentSavesAtOpenKeepsItsChoicesOverARelaunch() async throws {
        let saving = AgentsFakeEngine(id: .fake, savesCopiesAtOpen: true)
        let workspace = Workspace(engines: [saving], storage: storage)
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = try await used(ref, in: workspace, on: saving)
        controller.setToolServers(choices(on: [account]))
        let fork = workspace.copySession(ref, title: "Fork")
        await waitUntil { WorkspaceStore(storage: self.storage).load().sessionSettings[fork.sessionID] != nil }
        #expect(WorkspaceStore(storage: storage).load().sessionSettings[fork.sessionID]?.toolServers
            == choices(on: [account]))
        workspace.terminateAllNow()
    }

    @Test func aSavedListIsShownAndReadAgainInTheNextRun() async {
        engine.setToolServers(.success(ToolServerList(servers: [own])))
        await makeWorkspace().refreshToolServers(of: .fake, in: folder)
        let next = makeWorkspace()
        #expect(next.toolServers(of: .fake, in: folder)?.servers == [own])
        await next.refreshToolServers(of: .fake, in: folder)
        #expect(engine.serverFolders.count == 2, "it has no states and no icons")
    }

    @Test func theFullestEstimateIsKept() async throws {
        func known(_ tokens: Int?, tools: Int = 2) -> ToolServer { .fake("own", toolCount: tools, estimatedTokens: tokens) }
        let clock = TestDate()
        engine.setToolServers(.success(ToolServerList(servers: [known(100)])))
        let workspace = Workspace(engines: [engine, other], storage: storage, now: { clock.now })
        await workspace.refreshToolServers(of: .fake, in: folder)
        let (ref, _) = try await open(workspace)
        engine.opened.last?.setToolServers([known(700)])
        #expect(await workspace.liveToolServers(of: ref) == [known(700)])
        func shown() -> Int? { workspace.toolServers(of: .fake, in: folder)?.servers.first?.estimatedTokens }
        #expect(shown() == 700)
        clock.advance(601)
        await workspace.refreshToolServers(of: .fake, in: folder)
        #expect(shown() == 700, "a list read without a message knows less")
        clock.advance(601)
        engine.setToolServers(.success(ToolServerList(servers: [known(150, tools: 3)])))
        await workspace.refreshToolServers(of: .fake, in: folder)
        #expect(shown() == 150, "another set of tools counts anew")
        workspace.terminateAllNow()
    }

    @Test func aSessionOpensKnowingWhatIsOff() async throws {
        engine.setToolServers(.success(ToolServerList(servers: [own, account])))
        let workspace = makeWorkspace()
        await workspace.refreshToolServers(of: .fake, in: folder)
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        await workspace.controller(for: ref).startOrWaitForOpen()
        #expect(engine.requests.last?.offToolServers == ["account"])
        workspace.terminateAllNow()
    }

    // MARK: - A change in an open session

    private func open(_ workspace: Workspace) async throws -> (SessionRef, SessionController) {
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        return (ref, try await used(ref, in: workspace))
    }

    private var closes: Int { engine.opened.map(\.closeCalls).reduce(0, +) }

    @Test func anIdleSessionOnlyStoresIt() async throws {
        engine.list("saved", in: folder)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        let controller = await workspace.controller(for: ref)
        await workspace.setToolServer(account, on: true, in: ref)
        #expect(engine.requests.isEmpty)
        #expect(!controller.model.waitsToRestart)
        var expected = ToolServerChoices.unchosen
        expected.set(account, on: true)
        #expect(controller.model.toolServerChoices == expected)
        let publishing = ToolServer.fake("publishing", source: .agent, startsOn: false, staysOnUnchosen: true)
        #expect(publishing.isOn(in: expected), "kept, although no list was read")
        await controller.startOrWaitForOpen()
        #expect(engine.requests.last?.toolServers == expected)
        #expect(WorkspaceStore(storage: storage).load().sessionSettings["saved"]?.toolServers == expected)
        workspace.terminateAllNow()
    }

    @Test func aQuietSessionOpensAgainAtOnce() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await open(workspace)
        await workspace.setToolServer(account, on: true, in: ref)
        await waitUntil { self.engine.requests.count == 2 && controller.canSuspend }
        #expect(engine.requests.count == 2)
        #expect(closes == 1)
        #expect(engine.requests.last?.resumeSessionID == ref.sessionID)
        #expect(engine.requests.last?.toolServers == choices(on: [account]))
        #expect(!controller.model.waitsToRestart)
        #expect(controller.model.lastError == nil)
        workspace.terminateAllNow()
    }

    @Test func aNewSessionWithoutAMessageOpensAgainAsNew() async throws {
        let workspace = makeWorkspace()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await workspace.setToolServer(account, on: true, in: ref)
        await waitUntil { self.engine.requests.count == 2 }
        #expect(engine.requests.count == 2)
        #expect(engine.requests.last?.resumeSessionID == nil)
        #expect(engine.requests.last?.newSessionID == ref.sessionID)
        workspace.terminateAllNow()
    }

    @Test func aRunningReplyIsLeftAlone() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await open(workspace)
        let session = try #require(engine.opened.last)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        await workspace.setToolServer(account, on: true, in: ref)
        #expect(controller.model.waitsToRestart)
        #expect(closes == 0)
        session.emit(.turnFinished(Self.usage))
        await waitUntil { self.engine.requests.count == 2 }
        #expect(closes == 1)
        await waitUntil { !controller.model.waitsToRestart }
        #expect(!controller.model.waitsToRestart)
        workspace.terminateAllNow()
    }

    @Test func aBackgroundTaskHoldsItAndSoDoesWhatTheAgentStillOwes() async throws {
        let clock = TestDate()
        let workspace = Workspace(engines: [engine, other], storage: storage, now: { clock.now })
        let (ref, controller) = try await open(workspace)
        let session = try #require(engine.opened.last)
        session.emit(.taskStarted(TaskSnapshot(id: "t", kind: .command, description: "sleep", toolCallID: nil,
                                               startedAt: nil, isBackground: true)))
        await waitUntil { !controller.model.tasks.isEmpty }
        await workspace.setToolServer(account, on: true, in: ref)
        #expect(closes == 0)
        session.emit(.taskFinished(id: "t", status: .completed, outputFile: nil, summary: nil))
        await waitUntil { controller.canSuspend }
        await workspace.suspendOutdatedSessions()
        #expect(closes == 0, "the agent may still answer the task")
        clock.advance(61)
        await workspace.suspendOutdatedSessions()
        await waitUntil { self.engine.requests.count == 2 }
        #expect(closes == 1)
        #expect(engine.requests.count == 2)
        workspace.terminateAllNow()
    }

    @Test func anOpenCardHoldsIt() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await open(workspace)
        try #require(engine.opened.last).emit(.approvalRequested(ApprovalRequest(
            id: "a", toolCallID: nil, kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil,
                                                  switchMode: nil))))
        await waitUntil { !controller.model.pendingApprovals.isEmpty }
        await workspace.setToolServer(account, on: true, in: ref)
        #expect(closes == 0)
        #expect(controller.model.waitsToRestart)
        workspace.terminateAllNow()
    }

    @Test func twoSwitchesMakeOneRestart() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await open(workspace)
        let session = try #require(engine.opened.last)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        await workspace.setToolServer(account, on: true, in: ref)
        await workspace.setToolServer(own, on: false, in: ref)
        session.emit(.turnFinished(Self.usage))
        await waitUntil { self.engine.requests.count == 2 && controller.canSuspend }
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.requests.count == 2)
        #expect(engine.requests.last?.toolServers == choices(on: [account], off: [own]))
        workspace.terminateAllNow()
    }

    @Test(arguments: [false, true]) func aSwitchBackBeforeTheRestartCancelsIt(hadNothingStored: Bool) async throws {
        let publishing = ToolServer.fake("publishing", source: .agent, startsOn: false, staysOnUnchosen: true)
        engine.setToolServers(.success(ToolServerList(servers: [own, account, publishing])))
        engine.list("saved", in: folder)
        let workspace = makeWorkspace()
        await workspace.refreshToolServers(of: .fake, in: folder)
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = hadNothingStored ? SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
            : workspace.newSession(in: project.id, engine: .fake)
        let controller = try await used(ref, in: workspace)
        let session = try #require(engine.opened.last)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        await workspace.setToolServer(account, on: true, in: ref)
        #expect(controller.model.waitsToRestart)
        #expect(publishing.isOn(in: controller.request.toolServers) == hadNothingStored)
        await workspace.setToolServer(account, on: false, in: ref)
        #expect(!controller.model.waitsToRestart)
        #expect(controller.request.toolServers == (hadNothingStored ? nil : ToolServerChoices()))
        session.emit(.turnFinished(Self.usage))
        await waitUntil { controller.canSuspend }
        try await Task.sleep(for: .milliseconds(50))
        #expect(closes == 0)
        workspace.terminateAllNow()
    }

    @Test func aSwitchWhileOpening() async throws {
        let workspace = makeWorkspace()
        engine.openGate.hold()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        await waitUntil { self.engine.openGate.waiting == 1 }
        await workspace.setToolServer(account, on: true, in: ref)
        engine.openGate.release()
        let controller = await workspace.controller(for: ref)
        await waitUntil { self.engine.requests.count == 2 && controller.canSuspend }
        #expect(engine.requests.count == 2)
        #expect(engine.requests.last?.toolServers == choices(on: [account]))
        #expect(!controller.model.waitsToRestart)
        workspace.terminateAllNow()
    }

    @Test func aMessageRightAfterASwitchInANewSessionGetsTheServer() async throws {
        let workspace = makeWorkspace()
        engine.openGate.hold()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        await waitUntil { self.engine.openGate.waiting == 1 }
        let controller = await workspace.controller(for: ref)
        await workspace.setToolServer(account, on: true, in: ref)
        await controller.send("check my blog")
        await controller.setModel("m2")
        engine.openGate.release()
        await waitUntil { self.engine.opened.last?.controls.contains(.setModel("m2")) == true }
        #expect(engine.opened.map(\.sent) == [[], ["check my blog"]])
        #expect(engine.requests.last?.toolServers == choices(on: [account]))
        #expect(engine.requests.last?.newSessionID == ref.sessionID)
        #expect(engine.requests.last?.model != "m2", "it was picked after the message")
        #expect(controller.model.items.count == 1)
        workspace.terminateAllNow()
    }

    @Test func aMessageDuringTheRestartIsSentOnce() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await open(workspace)
        engine.openGate.hold()
        let change = Task { await workspace.setToolServer(account, on: true, in: ref) }
        await waitUntil { self.engine.openGate.waiting == 1 }
        await workspace.setToolServer(own, on: false, in: ref)
        let send = Task { await controller.send("second") }
        await waitUntil { controller.hasUnsentMessages }
        engine.openGate.release()
        await change.value
        await send.value
        await waitUntil { self.engine.opened.contains { $0.sent.contains("second") } }
        #expect(engine.opened.flatMap(\.sent).filter { $0 == "second" }.count == 1)
        #expect(engine.opened.map(\.sent) == [["hello"], [], ["second"]])
        #expect(!controller.model.waitsToRestart)
        #expect(engine.requests.last?.toolServers == choices(on: [account], off: [own]))
        #expect(controller.model.lastError == nil)
        workspace.terminateAllNow()
    }

    @Test func aFailedReopenIsShown() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await open(workspace)
        engine.failOpens()
        await workspace.setToolServer(account, on: true, in: ref)
        await waitUntil { controller.model.lastError != nil }
        #expect(controller.model.lastError == "The agent is missing.")
        #expect(controller.model.canSend)
        engine.failOpens(false)
        await controller.send("again")
        await controller.startOrWaitForOpen()
        await waitUntil { self.engine.opened.last?.sent == ["again"] }
        #expect(engine.opened.last?.sent == ["again"])
        workspace.terminateAllNow()
    }

    @Test func quittingWhileItWaitsKeepsTheChoice() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await open(workspace)
        try #require(engine.opened.last).emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        await workspace.setToolServer(account, on: true, in: ref)
        workspace.terminateAllNow()
        #expect(WorkspaceStore(storage: storage).load().sessionSettings[ref.sessionID]?.toolServers
            == choices(on: [account]))
    }

    // MARK: - Signing in

    @Test func aSignInGoesThroughTheSessionAndReachesTheOthers() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let first = workspace.newSession(in: project.id, engine: .fake)
        let controller = try await used(first, in: workspace)
        let session = try #require(engine.opened.last)
        let otherController = try await used(workspace.newSession(in: project.id, engine: .fake), in: workspace)
        let otherSession = try #require(engine.opened.last)
        #expect(session !== otherSession)
        var pages: [URL] = []
        workspace.signIn(to: "own", of: .fake, from: first) { pages.append($0) }
        await waitUntil { !session.signIns.asked.isEmpty }
        #expect(pages == [SignInScript.page])
        #expect(workspace.signIns(of: .fake) == ["own": .waiting])
        #expect(!controller.canSuspend && otherController.canSuspend)
        for session in [session, otherSession] { session.setToolServers([own]) }
        session.signIns.finish(.success(()))
        await waitUntil { workspace.signIns(of: .fake).isEmpty }
        #expect(workspace.signIns(of: .fake).isEmpty)
        #expect(engine.signIns.asked.isEmpty)
        await waitUntil { otherController.model.connectedServers == ["own"] }
        #expect(controller.model.connectedServers == ["own"] && otherController.model.connectedServers == ["own"])
        #expect(otherSession.reconnected == ["own"])
        workspace.terminateAllNow()
    }

    @Test func aFailedSignInCanBeTriedAgainAndCancelled() async throws {
        let workspace = makeWorkspace()
        workspace.signIn(to: "own", of: .fake, from: nil) { _ in }
        await waitUntil { !engine.signIns.asked.isEmpty }
        engine.signIns.finish(.failure(SignInFailed("denied")))
        await waitUntil { workspace.signIns(of: .fake) == ["own": .failed("denied")] }
        #expect(workspace.signIns(of: .fake) == ["own": .failed("denied")])
        workspace.signIn(to: "own", of: .fake, from: nil) { _ in }
        #expect(workspace.signIns(of: .fake) == ["own": .waiting])
        await waitUntil { engine.signIns.asked.count == 2 }
        workspace.cancelSignIn(to: "own", of: .fake)
        engine.signIns.finish(.failure(CancellationError()))
        try await Task.sleep(for: .milliseconds(50))
        #expect(workspace.signIns(of: .fake).isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aSuspendedSessionOpensToSignIn() async throws {
        let workspace = makeWorkspace()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = try await used(ref, in: workspace)
        #expect(await controller.suspend())
        #expect(!controller.isStarted)
        let before = engine.opened.count
        workspace.signIn(to: "own", of: .fake, from: ref) { _ in }
        await waitUntil { engine.opened.count > before && engine.opened.last?.signIns.asked == ["own"] }
        #expect(engine.opened.count == before + 1)
        #expect(engine.opened.last?.signIns.asked == ["own"])
        #expect(engine.signIns.asked.isEmpty)
        workspace.cancelSignIn(to: "own", of: .fake)
        engine.opened.last?.signIns.finish(.failure(CancellationError()))
        workspace.terminateAllNow()
    }

    @Test func aPageThatComesAfterTheCancelStaysClosed() async throws {
        let workspace = makeWorkspace()
        engine.signIns.holdPage()
        var pages: [URL] = []
        workspace.signIn(to: "own", of: .fake, from: nil) { pages.append($0) }
        await waitUntil { engine.signIns.isHeld }
        workspace.cancelSignIn(to: "own", of: .fake)
        engine.signIns.releasePage()
        try await Task.sleep(for: .milliseconds(100))
        #expect(pages.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aNewNoticeTakesTheConnectionBack() async throws {
        let workspace = makeWorkspace()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = try await used(ref, in: workspace)
        let session = try #require(engine.opened.last)
        session.setToolServers([own])
        _ = await workspace.liveToolServers(of: ref)
        #expect(controller.model.connectedServers == ["own"])
        session.emit(.notice(id: "server-own", kind: .serversNeedSignIn(["own"]), text: "own"))
        await waitUntil { controller.model.connectedServers.isEmpty }
        #expect(controller.model.connectedServers.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func onlyASecurePageIsOpened() async throws {
        let workspace = makeWorkspace()
        engine.signIns.use(try #require(URL(string: "http://example.com/authorize")))
        var pages: [URL] = []
        workspace.signIn(to: "own", of: .fake, from: nil) { pages.append($0) }
        await waitUntil { workspace.signIns(of: .fake)["own"] != .waiting }
        #expect(pages.isEmpty)
        #expect(workspace.signIns(of: .fake)["own"]
            == .failed("Its sign-in page isn’t secure, so Shuttle didn’t open it."))
        workspace.terminateAllNow()
    }
}

private final class TestDate: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}
