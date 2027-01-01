import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

// See docs/notes/implementation-notes.md#agent-states-and-setup
@MainActor
final class WorkspaceAgentStatesTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleAgentStatesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-states/a", isDirectory: true)
    private let one = AgentsFakeEngine(id: .fake, displayName: "One", assignsSessionIDs: false)
    private let two = AgentsFakeEngine(id: .otherFake, displayName: "Two", assignsSessionIDs: false)
    private let sleeps = Sleeps()
    private let clock = Clock()

    private final class Clock: Sendable {
        private let value = Mutex(Date(timeIntervalSince1970: 10_000))
        var now: Date { value.withLock { $0 } }
        func pass(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
    }

    /// Every wait holds until the test lets those of its length go.
    private final class Sleeps: Sendable {
        private let gates = Mutex<[Duration: Gate]>([:])

        private func gate(_ length: Duration) -> Gate {
            gates.withLock { gates in
                if let gate = gates[length] { return gate }
                let gate = Gate()
                gate.hold()
                gates[length] = gate
                return gate
            }
        }

        func wait(_ length: Duration) async { await gate(length).pass() }
        func waiting(_ length: Duration) -> Int { gate(length).waiting }
        /// Lets those that wait now go; later ones wait again.
        func pass(_ length: Duration) {
            let gate = gate(length)
            gate.release()
            gate.hold()
        }
    }

    deinit { try? FileManager.default.removeItem(at: storage) }

    private func makeWorkspace(_ engines: [AgentsFakeEngine]? = nil) -> Workspace {
        let (sleeps, clock) = (sleeps, clock)
        return Workspace(engines: engines ?? [one, two], storage: storage, now: { clock.now },
                         sleep: { await sleeps.wait($0) })
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Long enough for anything already started to show.
    private func settle() async { try? await Task.sleep(for: .milliseconds(50)) }

    private func set(_ first: AgentState, _ second: AgentState) {
        one.setState(first)
        two.setState(second)
    }

    private func launched(_ first: AgentState, _ second: AgentState) async -> Workspace {
        set(first, second)
        let workspace = makeWorkspace()
        await workspace.refreshCatalogs()
        return workspace
    }

    private func save(_ states: [EngineID: AgentState]) {
        var state = WorkspaceStore(storage: storage).load()
        state.agentStates = Dictionary(uniqueKeysWithValues: states.map { ($0.key.rawValue, $0.value) })
        WorkspaceStore(storage: storage).save(state)
    }

    // MARK: - Launch

    @Test func anAgentThatWasReadyShowsAtOnce() async {
        save([.fake: .ready, .otherFake: .signedOut])
        one.stateGate.hold()
        two.stateGate.hold()
        let workspace = makeWorkspace()
        workspace.beginLaunch()
        #expect(workspace.setupStage == .done)
        #expect(workspace.shownEngines.map(\.id) == [.fake])
        let ref = workspace.newSession(in: Project.noFolderID, engine: .fake)
        await waitUntil { one.requests.count == 1 }
        #expect(one.requests.map(\.newSessionID) == [ref.sessionID])
        one.stateGate.release()
        two.stateGate.release()
        workspace.terminateAllNow()
    }

    @Test(arguments: [false, true])
    func withNothingThatWorkedTheLaunchWaitsForTheAnswer(savesHidden: Bool) async {
        if savesHidden { save([.fake: .signedOut, .otherFake: .notInstalled]) }
        set(.signedOut, .notInstalled)
        one.stateGate.hold()
        let workspace = makeWorkspace()
        #expect(workspace.setupStage != .checking)
        workspace.beginLaunch()
        #expect(workspace.setupStage == .checking)
        await settle()
        #expect(workspace.setupStage == .checking)
        one.stateGate.release()
        await waitUntil { workspace.setupStage == .needed }
        #expect(workspace.setupStage == .needed)
        #expect(workspace.shownEngines.isEmpty)
        #expect(workspace.isSettingUp, "nothing else was on the page yet, so a saved draft doesn't hold the checklist back")
    }

    @Test func afterASecondTheLaunchGoesOnAsUnknown() async {
        save([.fake: .signedOut])
        set(.signedOut, .signedOut)
        one.stateGate.hold()
        two.stateGate.hold()
        let workspace = makeWorkspace()
        workspace.beginLaunch()
        await waitUntil { sleeps.waiting(.seconds(1)) == 1 }
        sleeps.pass(.seconds(1))
        await waitUntil { workspace.setupStage == .done }
        #expect(workspace.setupStage == .done)
        #expect(workspace.agentStates == [.fake: .unknown, .otherFake: .unknown])
        #expect(workspace.shownEngines.count == 2)
        one.stateGate.release()
        two.stateGate.release()
        await waitUntil { workspace.setupStage == .needed }
        #expect(workspace.setupStage == .needed)
    }

    /// A missing agent's open fails, and the start would stay dead.
    @Test func nothingOpensWhileTheLaunchWaits() async throws {
        set(.signedOut, .notInstalled)
        one.stateGate.hold()
        let workspace = makeWorkspace()
        workspace.beginLaunch()
        workspace.openStart()
        let start = try #require(workspace.selection)
        await settle()
        #expect(one.requests.isEmpty)
        one.stateGate.release()
        await waitUntil { workspace.setupStage == .needed }
        await settle()
        #expect(one.requests.isEmpty)

        one.setState(.ready)
        await workspace.checkAgents()
        await waitUntil { one.requests.count == 1 }
        #expect(one.requests.map(\.newSessionID) == [start.sessionID])
        #expect(workspace.selection == start)
        let controller = await workspace.controller(for: start)
        #expect(controller.canSend && controller.model.lastError == nil)
        await controller.send("hi")
        await waitUntil { one.opened.last?.sent == ["hi"] }
        #expect(one.opened.last?.sent == ["hi"])
        workspace.terminateAllNow()
    }

    @Test func theStartMovesToTheAgentThatTurnsOutToWork() async throws {
        set(.notInstalled, .ready)
        one.stateGate.hold()
        let workspace = makeWorkspace()
        workspace.beginLaunch()
        workspace.openStart()
        #expect(workspace.selection?.engine == .fake)
        one.stateGate.release()
        await waitUntil { workspace.selection?.engine == .otherFake }
        let start = try #require(workspace.selection)
        #expect(start.engine == .otherFake && workspace.needsFolder(start) && workspace.isUnusedStart(start))
        await waitUntil { two.requests.count == 1 }
        #expect(one.requests.isEmpty)
        #expect(workspace.sessions.values.joined().map(\.ref) == [start])
        workspace.terminateAllNow()
    }

    @Test func theCatalogsWaitForTheFirstAnswer() async {
        _ = await launched(.ready, .signedOut)
        #expect(one.catalogFolders.count == 1)
        #expect(two.catalogFolders.isEmpty)
    }

    /// The saved "signed out" of the other is as old as the one that just turned out wrong.
    @Test(arguments: [false, true])
    func theOthersSavedStateBringsNoChecklist(itAnswersInTime: Bool) async throws {
        save([.fake: .ready, .otherFake: .signedOut])
        set(.signedOut, .ready)
        two.stateGate.hold()
        let workspace = makeWorkspace()
        workspace.beginLaunch()
        workspace.openStart()
        #expect(workspace.setupStage == .done)
        await waitUntil { workspace.agentStates[.fake] == .signedOut }
        #expect(workspace.setupStage == .checking)
        if itAnswersInTime {
            two.stateGate.release()
        } else {
            await waitUntil { sleeps.waiting(.seconds(1)) == 1 }
            sleeps.pass(.seconds(1))
        }
        await waitUntil { workspace.setupStage == .done }
        #expect(workspace.setupStage == .done && !workspace.isSettingUp)
        #expect(workspace.agentStates[.otherFake] == (itAnswersInTime ? .ready : .unknown))
        #expect(workspace.selection?.engine == .otherFake)
        two.stateGate.release()
        workspace.terminateAllNow()
    }

    // MARK: - What is needed

    @Test func setupIsNeededOnlyWithoutAnyAgent() async {
        #expect(await launched(.signedOut, .notInstalled).setupStage == .needed)
        #expect(await launched(.signedOut, .unknown).setupStage == .done)
        let none = makeWorkspace([])
        await none.refreshCatalogs()
        #expect(none.setupStage == .done)
    }

    // MARK: - New sessions

    @Test func aNewSessionTakesAnAgentThatWorks() async {
        let workspace = await launched(.unknown, .ready)
        #expect(workspace.newSessionEngine == .otherFake)
        let ref = workspace.newSession(in: Project.noFolderID, engine: .fake)
        await workspace.controller(for: ref).send("hi")
        #expect(workspace.newSessionEngine == .fake)
        one.setState(.signedOut)
        await workspace.checkAgents()
        #expect(workspace.newSessionEngine == .otherFake)
        two.setState(.unknown)
        await workspace.checkAgents()
        #expect(workspace.newSessionEngine == .otherFake)
        two.setState(.signedOut)
        await workspace.checkAgents()
        #expect(workspace.newSessionEngine == .fake)
        workspace.terminateAllNow()
    }

    @Test func aDraftOfAHiddenAgentStartsWithAnother() async {
        let workspace = await launched(.ready, .signedOut)
        workspace.openStart(at: StartPlace(projectID: nil, engine: .otherFake))
        #expect(workspace.selection?.engine == .fake)
        workspace.terminateAllNow()
    }

    // MARK: - No process for a hidden agent

    @Test func aHiddenAgentGetsNoProcessUntilItWorks() async {
        let workspace = await launched(.signedOut, .notInstalled)
        let ref = workspace.newSession(in: Project.noFolderID, engine: .fake)
        await workspace.refreshDefaultsInEffect()
        await workspace.refresh()
        await settle()
        #expect(one.requests.isEmpty && one.catalogFolders.isEmpty && one.inEffectModels.isEmpty)
        #expect(!one.listingCalls.isEmpty)

        one.setState(.ready)
        await workspace.checkAgents()
        await waitUntil { one.requests.count == 1 && !one.inEffectModels.isEmpty && !one.serverFolders.isEmpty }
        #expect(one.requests.map(\.newSessionID) == [ref.sessionID])
        #expect(one.catalogFolders.count == 1 && !one.inEffectModels.isEmpty && one.cliChanges == 1)
        #expect(!one.serverFolders.isEmpty)
        #expect(two.requests.isEmpty && two.catalogFolders.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aStartWhoseOpenFailedIsUsableAfterwards() async throws {
        let workspace = await launched(.ready, .signedOut)
        one.failOpens()
        workspace.openStart()
        let start = try #require(workspace.selection)
        let controller = await workspace.controller(for: start)
        await waitUntil { controller.model.lastError != nil }
        one.setState(.signedOut)
        await workspace.checkAgents()
        one.failOpens(false)
        one.setState(.ready)
        await workspace.checkAgents()
        await waitUntil { controller.model.lastError == nil }
        #expect(controller.model.lastError == nil && controller.canSend)
        #expect(workspace.selection == start)
        workspace.terminateAllNow()
    }

    @Test func aStartWhoseProcessEndedIsReplaced() async throws {
        let workspace = await launched(.ready, .signedOut)
        workspace.openStart()
        let start = try #require(workspace.selection)
        let controller = await workspace.controller(for: start)
        await waitUntil { one.opened.count == 1 }
        one.setState(.signedOut)
        await workspace.checkAgents()
        one.opened[0].emit(.ended(exitCode: 1))
        await waitUntil { !controller.canSend }
        var moves: [(SessionRef, SessionRef)] = []
        workspace.onMoved = { moves.append(($0, $1)) }
        one.setState(.ready)
        await workspace.checkAgents()
        let fresh = try #require(workspace.selection)
        #expect(fresh != start && fresh.engine == .fake && moves.map(\.1) == [fresh])
        #expect(await workspace.controller(for: fresh).canSend)
        workspace.terminateAllNow()
    }

    @Test func aSavedThreadWithAProcessCanStillSend() async {
        let workspace = await launched(.ready, .signedOut)
        let written = workspace.newSession(in: Project.noFolderID, engine: .fake)
        await workspace.controller(for: written).send("hi")
        let blank = workspace.newSession(in: Project.noFolderID, engine: .fake)
        #expect(!workspace.waitsForSetup(blank))
        one.setState(.signedOut)
        await workspace.checkAgents()
        #expect(workspace.waitsForSetup(blank))
        #expect(!workspace.waitsForSetup(written), "the checklist has no place there, so Send would do nothing")
        workspace.terminateAllNow()
    }

    // MARK: - Copies

    private let messages = (1...2).map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }

    private func savedThread(in workspace: Workspace) async throws -> SessionRef {
        one.setHistory(messages.flatMap { id -> [HistoryEntry] in
            [.userMessage(UserMessage(id: id, text: "say")), .event(.turnStarted(.user)),
             .event(.userMessage(id: id, delivery: .started)), .event(.assistantText(messageID: "r\(id)", text: "said"))]
        }, of: "s1")
        one.list("s1", in: folder)
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = try #require(workspace.sessions[project.id]?.first?.ref)
        _ = await workspace.controller(for: ref)
        return ref
    }

    @Test func aCopyThatStillLoadsKeepsItsConversation() async throws {
        let workspace = await launched(.ready, .ready)
        let ref = try await savedThread(in: workspace)
        one.historyGate.hold()
        let fork = workspace.fork(ref).ref
        one.setState(.signedOut)
        await workspace.checkAgents()
        one.historyGate.release()
        let controller = await workspace.controller(for: fork)
        #expect(workspace.selection == fork && workspace.hostedRefs.contains(fork))
        #expect(controller.model.hasItems && workspace.origin(ofFork: fork) != nil)
        workspace.terminateAllNow()
    }

    @Test func anEmptyCopyGoesToAnAgentThatWorks() async throws {
        let workspace = await launched(.signedOut, .ready)
        let ref = try await savedThread(in: workspace)
        let fork = workspace.fork(ref, before: messages[0]).ref
        await waitUntil { workspace.selection != fork }
        #expect(workspace.selection?.engine == .otherFake)
        #expect(!workspace.hostedRefs.contains(fork) && one.requests.isEmpty)
        workspace.terminateAllNow()
    }

    // MARK: - Moving

    @Test func sessionsWithoutAMessageMoveToTheAgentThatWorks() async throws {
        let workspace = await launched(.ready, .ready)
        let project = workspace.addProject(folder)
        let extra = folder.appending(path: "extra", directoryHint: .isDirectory)
        let written = workspace.newSession(in: project.id, engine: .fake)
        await workspace.controller(for: written).send("hi")
        await waitUntil { one.opened.first?.sent == ["hi"] }
        let made = workspace.newSession(in: project.id, engine: .fake)
        await workspace.controller(for: made).addExtraFolder(extra)
        let other = workspace.newSession(in: project.id, engine: .otherFake)
        workspace.openStart(at: StartPlace(projectID: nil, engine: .fake))
        let start = try #require(workspace.selection)
        #expect(start.engine == .fake && workspace.needsFolder(start))
        var moves: [SessionRef: SessionRef] = [:]
        var count = 0
        workspace.onMoved = { moves[$0] = $1; count += 1 }

        one.setState(.signedOut)
        await workspace.checkAgents()

        #expect(count == 2 && Set(moves.keys) == [made, start])
        let (movedMade, movedStart) = (try #require(moves[made]), try #require(moves[start]))
        #expect(movedMade.engine == .otherFake && movedMade.projectID == project.id)
        #expect(movedStart.engine == .otherFake && workspace.needsFolder(movedStart))
        #expect(workspace.isUnusedStart(movedStart) && !workspace.isUnusedStart(movedMade))
        #expect(workspace.selection == movedStart)
        #expect(await workspace.controller(for: movedMade).request.extraFolders == [extra])
        #expect(Set(workspace.sessions.values.joined().map(\.ref)) == [written, other, movedMade, movedStart])
        workspace.terminateAllNow()
    }

    @Test func theSelectionStaysWhereItWas() async {
        let workspace = await launched(.ready, .ready)
        let made = workspace.newSession(in: Project.noFolderID, engine: .fake)
        let other = workspace.newSession(in: Project.noFolderID, engine: .otherFake)
        workspace.selection = other
        one.setState(.signedOut)
        await workspace.checkAgents()
        #expect(workspace.selection == other)
        #expect(!workspace.hostedRefs.contains(made))
        workspace.terminateAllNow()
    }

    // MARK: - A missing copy

    @Test func aMissingCopyIsLookedForAgain() async {
        let workspace = await launched(.ready, .signedOut)
        one.setState(.notInstalled)
        await workspace.checkAgents()
        await workspace.checkAgents()
        await waitUntil { sleeps.waiting(.seconds(60)) == 1 }
        #expect(workspace.agentStates[.fake] == .ready && sleeps.waiting(.seconds(60)) == 1)
        sleeps.pass(.seconds(60))
        await waitUntil { workspace.agentStates[.fake] == .notInstalled }
        #expect(workspace.agentStates[.fake] == .notInstalled)
    }

    @Test func aCopyThatIsBackChangedNothing() async {
        let workspace = await launched(.ready, .signedOut)
        let catalogs = one.catalogFolders.count
        let ref = workspace.newSession(in: Project.noFolderID, engine: .fake)
        one.setState(.notInstalled)
        await workspace.checkAgents()
        await waitUntil { sleeps.waiting(.seconds(60)) == 1 }
        one.setState(.ready)
        sleeps.pass(.seconds(60))
        await settle()
        #expect(workspace.agentStates[.fake] == .ready)
        #expect(one.cliChanges == 0 && one.catalogFolders.count == catalogs)
        #expect(workspace.hostedRefs.contains(ref))
        workspace.terminateAllNow()
    }

    @Test func aHiddenAgentNeedsNoSecondLook() async {
        let workspace = await launched(.signedOut, .ready)
        one.setState(.notInstalled)
        one.setCopyElsewhere(true)
        await workspace.checkAgents()
        #expect(workspace.agentStates[.fake] == .notInstalled)
        #expect(workspace.copiesElsewhere == [.fake])
        #expect(two.copyChecks == 0)
        one.setState(.signedOut)
        await workspace.checkAgents()
        #expect(workspace.copiesElsewhere.isEmpty)
    }

    // MARK: - Becoming ready

    @Test func anAgentThatComesBackIsReadAgainAndItsIdleProcessesGo() async throws {
        let workspace = await launched(.ready, .signedOut)
        let ref = workspace.newSession(in: Project.noFolderID, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.send("hi")
        await waitUntil { one.opened.last?.sent == ["hi"] }
        let live = try #require(one.opened.last)
        live.emit(.turnStarted(.user))
        live.emit(.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                          durationMs: nil, outcome: .completed)))
        await waitUntil { controller.canSuspend }
        one.setState(.signedOut)
        await workspace.checkAgents()
        #expect(live.closeCalls == 0 && workspace.hostedRefs.contains(ref) && controller.model.hasProcess)
        let (catalogs, inEffect) = (one.catalogFolders.count, one.inEffectModels.count)

        one.setState(.ready)
        await workspace.checkAgents()
        await waitUntil { live.closeCalls == 1 && one.inEffectModels.count > inEffect && one.catalogFolders.count > catalogs }
        #expect(one.cliChanges == 1 && live.closeCalls == 1)
        await waitUntil { !controller.model.hasProcess }
        #expect(!controller.model.hasProcess && !controller.isStarted)
        #expect(one.catalogFolders.count == catalogs + 1 && one.inEffectModels.count > inEffect)
        workspace.terminateAllNow()
    }

    @Test func aCLIThatIsInstalledListsItsSessions() async {
        let workspace = await launched(.ready, .notInstalled)
        let before = two.listingCalls.count
        two.setState(.signedOut)
        await workspace.checkAgents()
        await waitUntil { two.listingCalls.count == before + 1 }
        #expect(two.listingCalls.count == before + 1)
        await workspace.checkAgents()
        await settle()
        #expect(two.listingCalls.count == before + 1)
    }

    /// Such as a gateway without a token, whose user then signs in.
    @Test func anAgentThatCouldNotSayIsReadAgainOnceItIsReady() async {
        let workspace = await launched(.ready, .unknown)
        two.setState(.ready)
        await workspace.checkAgents()
        await waitUntil { two.cliChanges == 1 }
        #expect(two.cliChanges == 1 && one.cliChanges == 0)
    }

    @Test func aSlowFirstAnswerIsNoChange() async {
        set(.ready, .ready)
        one.stateGate.hold()
        let workspace = makeWorkspace()
        workspace.beginLaunch()
        await waitUntil { sleeps.waiting(.seconds(1)) == 1 }
        sleeps.pass(.seconds(1))
        await waitUntil { workspace.setupStage == .done }
        one.stateGate.release()
        await waitUntil { workspace.agentStates[.fake] == .ready }
        await settle()
        #expect(workspace.agentStates[.fake] == .ready && one.cliChanges == 0)
    }

    @Test func anOlderAnswerNeverReplacesANewerOne() async {
        let workspace = await launched(.ready, .ready)
        one.setState(.signedOut)
        one.stateGate.hold()
        let older = Task { await workspace.checkAgents([.fake]) }
        await waitUntil { one.stateGate.waiting == 1 }
        one.setState(.ready)
        let newer = Task { await workspace.checkAgents([.fake]) }
        await waitUntil { one.stateGate.waiting == 2 }
        one.stateGate.releaseNewest()
        await newer.value
        one.stateGate.release()
        await older.value
        #expect(workspace.agentStates[.fake] == .ready)
    }

    // MARK: - When

    private func installation() -> EngineInstallation {
        EngineInstallation(productName: "One", executable: URL(fileURLWithPath: "/opt/one"), versionOutput: "1.0.0",
                           testedVersion: nil, homebrewPrefixes: [])
    }

    @Test func comingBackChecksOnlyWhatIsNotReady() async {
        one.setInstallation(installation())
        let workspace = await launched(.ready, .signedOut)
        let (first, second) = (one.stateChecks, two.stateChecks)
        await workspace.appBecameActive()
        #expect(one.stateChecks == first && two.stateChecks == second + 1)
        clock.pass(3601)
        await workspace.appBecameActive()
        #expect(one.stateChecks == first + 1 && two.stateChecks == second + 2)
    }

    @Test func comingBackNoticesAMissingCopy() async {
        one.setInstallation(installation())
        let workspace = await launched(.ready, .signedOut)
        one.setInstallation(nil)
        one.setState(.notInstalled)
        await workspace.appBecameActive()
        await waitUntil { sleeps.waiting(.seconds(60)) == 1 }
        #expect(workspace.agentStates[.fake] == .ready)
        sleeps.pass(.seconds(60))
        await waitUntil { workspace.agentStates[.fake] == .notInstalled }
        #expect(workspace.agentStates[.fake] == .notInstalled)
    }

    @Test func whileItIsWatchedItIsCheckedEveryThreeSecondsInFront() async {
        let workspace = await launched(.signedOut, .notInstalled)
        let before = one.stateChecks
        let watch = Task { await workspace.watchAgents() }
        await waitUntil { sleeps.waiting(.seconds(3)) == 1 }
        sleeps.pass(.seconds(3))
        await waitUntil { sleeps.waiting(.seconds(3)) == 1 }
        #expect(one.stateChecks == before)
        workspace.isInFront = true
        sleeps.pass(.seconds(3))
        await waitUntil { one.stateChecks == before + 1 && sleeps.waiting(.seconds(3)) == 1 }
        #expect(one.stateChecks == before + 1)
        watch.cancel()
        sleeps.pass(.seconds(3))
        await watch.value
        #expect(one.stateChecks == before + 1)
    }

    @Test func aHiddenAgentHasNoUpdateNotice() async {
        let prefix = "/opt/shuttle-fake-brew"
        var state = WorkspaceStore(storage: storage).load()
        state.latestVersions = ["agent": "2.0.0"]
        WorkspaceStore(storage: storage).save(state)
        one.setInstallation(EngineInstallation(
            productName: "One", executable: URL(fileURLWithPath: "\(prefix)/Caskroom/agent/1/agent"),
            versionOutput: "1.0.0", testedVersion: nil, homebrewPrefixes: [prefix]))
        let workspace = await launched(.ready, .ready)
        #expect(workspace.updates.map(\.id) == [.fake])
        one.setState(.signedOut)
        await workspace.checkAgents()
        #expect(workspace.updates.isEmpty)
    }

    // MARK: - Use it anyway

    @Test func usedAnywayItShowsUntilItSaysItIsReadyOrIsGone() async {
        let workspace = await launched(.signedOut, .notInstalled)
        workspace.useAnyway(.fake)
        #expect(workspace.agentStates[.fake] == .unknown && workspace.setupStage == .done)
        await workspace.checkAgents()
        #expect(workspace.agentStates[.fake] == .unknown)

        let relaunched = makeWorkspace()
        relaunched.beginLaunch()
        #expect(relaunched.setupStage == .done)
        await relaunched.checkAgents()
        #expect(relaunched.agentStates[.fake] == .unknown)
        one.setState(.ready)
        await relaunched.checkAgents()
        #expect(relaunched.agentStates[.fake] == .ready)
        one.setState(.signedOut)
        await relaunched.checkAgents()
        #expect(relaunched.agentStates[.fake] == .signedOut)
    }

    /// What runs for the agent doesn't notice the sign-in by itself.
    @Test func usedAnywayItIsReadAgainOnceItIsReady() async throws {
        let workspace = await launched(.signedOut, .notInstalled)
        workspace.useAnyway(.fake)
        await waitUntil { one.cliChanges == 1 }
        let ref = workspace.newSession(in: Project.noFolderID, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await waitUntil { controller.canSuspend && one.opened.count == 1 }
        one.setState(.ready)
        await workspace.checkAgents()
        await waitUntil { one.cliChanges == 2 && one.opened[0].closeCalls == 1 }
        #expect(one.cliChanges == 2 && one.opened[0].closeCalls == 1)
        await workspace.checkAgents()
        #expect(one.cliChanges == 2)
        workspace.terminateAllNow()
    }

    @Test func usedAnywayEndsWhenTheCopyIsGone() async {
        let workspace = await launched(.signedOut, .notInstalled)
        workspace.useAnyway(.fake)
        one.setState(.notInstalled)
        await workspace.checkAgents()
        await waitUntil { sleeps.waiting(.seconds(60)) == 1 }
        sleeps.pass(.seconds(60))
        await waitUntil { workspace.agentStates[.fake] == .notInstalled }
        one.setState(.signedOut)
        await workspace.checkAgents()
        #expect(workspace.agentStates[.fake] == .signedOut)
    }

    // MARK: - The checklist

    @Test func theChecklistStaysUntilItIsFinished() async throws {
        let workspace = await launched(.ready, .signedOut)
        one.setState(.signedOut)
        await workspace.checkAgents()
        #expect(workspace.setupStage == .needed && !workspace.isSettingUp, "a late no doesn't begin it")
        workspace.openStart()
        let made = workspace.newSession(in: Project.noFolderID, engine: .fake)
        workspace.beginSetup()
        #expect(workspace.isSettingUp)
        workspace.finishSetup()
        #expect(workspace.isSettingUp && workspace.setupsFinished == 0)
        two.setState(.ready)
        await workspace.checkAgents()
        #expect(workspace.isSettingUp && workspace.setupStage == .done)
        workspace.finishSetup()
        workspace.finishSetup()
        #expect(!workspace.isSettingUp && workspace.setupsFinished == 1)
        #expect(!workspace.hostedRefs.contains(made))
        #expect(workspace.hostedRefs.count == 2 && workspace.hostedRefs.allSatisfy { $0.engine == .otherFake })
        workspace.terminateAllNow()
    }

    @Test func someoneWhoIsReadyNeverBeginsIt() async {
        let workspace = await launched(.ready, .signedOut)
        workspace.beginSetup()
        #expect(!workspace.isSettingUp)
    }

    // MARK: - Saved

    @Test func aFileFromBeforeLoads() throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let file = storage.appending(path: "workspace.json")
        try Data(#"{"projects":[],"lastUsedEngine":"fake"}"#.utf8).write(to: file)
        let old = WorkspaceStore(storage: storage).load()
        #expect(old.lastUsedEngine == .fake && old.agentStates.isEmpty && old.agentsUsedAnyway.isEmpty)
        try Data(#"{"lastUsedEngine":"fake","agentStates":{"fake":"later"}}"#.utf8).write(to: file)
        #expect(WorkspaceStore(storage: storage).load().lastUsedEngine == .fake)
    }
}
