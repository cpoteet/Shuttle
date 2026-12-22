import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceUpdatesTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceUpdatesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-updates/a", isDirectory: true)
    private let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false)
    private let other = AgentsFakeEngine(id: .otherFake, assignsSessionIDs: false)
    private let start = Date(timeIntervalSince1970: 10_000)
    private let clock: Clock
    private let sleeps = Gate()
    private let site = FakeHomebrewSite()

    private final class Clock: Sendable {
        private let value: Mutex<Date>

        init(_ start: Date) { value = Mutex(start) }

        var now: Date { value.withLock { $0 } }
        func set(_ date: Date) { value.withLock { $0 = date } }
    }

    init() {
        clock = Clock(start)
        sleeps.hold()
        engine.setInstallation(Self.installation("1.0.0"))
        other.setInstallation(Self.installation("7.0.0"))
        engine.setCatalog(.success(Self.catalog("old")))
        other.setCatalog(.success(Self.catalog("other")))
    }

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace() -> Workspace {
        let (clock, sleeps) = (clock, sleeps)
        return Workspace(engines: [engine, other], storage: storage, now: { clock.now },
                         sleep: { _ in await sleeps.pass() }, releases: site.releases)
    }

    private func launchedWorkspace() async -> Workspace {
        let workspace = makeWorkspace()
        await workspace.refreshCatalogs()
        return workspace
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Long enough for anything already started to show.
    private func settle() async { try? await Task.sleep(for: .milliseconds(50)) }

    private nonisolated static func installation(_ version: String?) -> EngineInstallation {
        EngineInstallation(productName: "Agent", executable: URL(fileURLWithPath: "/opt/agent"), versionOutput: version,
                           testedVersion: nil, homebrewPrefixes: [])
    }

    /// Agent One is the cask `one@latest`, Agent Two the formula `two`.
    private func installFromHomebrew(_ one: String?, _ two: String? = "7.0.0") {
        let prefix = "/opt/shuttle-fake-brew"
        engine.setInstallation(EngineInstallation(
            productName: "Agent One", executable: URL(fileURLWithPath: "\(prefix)/Caskroom/one@latest/1/agent"),
            versionOutput: one, testedVersion: nil, homebrewPrefixes: [prefix]))
        other.setInstallation(EngineInstallation(
            productName: "Agent Two", executable: URL(fileURLWithPath: "\(prefix)/Cellar/two/1/bin/agent"),
            versionOutput: two, testedVersion: nil, homebrewPrefixes: [prefix]))
    }

    private func releaseTwo(_ version: String) {
        site.answer("two", with: #"{"versions": {"stable": "\#(version)"}}"#)
    }

    private static func catalog(_ model: String, commands: [String] = [], modes: [String] = []) -> EngineCatalog {
        EngineCatalog(current: [ModelOption(id: model, displayName: model, summary: nil, resolvedID: nil,
                                            effortLevels: [], supportsFast: false, isRecommended: true)],
                      more: [],
                      commands: commands.map {
                          SlashCommand(name: $0, summary: "", argumentHint: nil, aliases: [], isAvailable: true)
                      },
                      permissionModes: modes.map { PermissionModeOption(id: $0, name: $0, summary: "") })
    }

    private func update(to version: String = "1.1.0", model: String = "new") {
        engine.setInstallation(Self.installation(version))
        engine.setCatalog(.success(Self.catalog(model)))
    }

    /// An open session that has answered one message.
    private func answeredSession(in workspace: Workspace) async throws
        -> (ref: SessionRef, controller: SessionController, live: AgentsFakeSession) {
        let project = workspace.addProject(folder)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.send("hi")
        await waitUntil { engine.opened.last?.sent == ["hi"] }
        let live = try #require(engine.opened.last)
        live.emit(.turnStarted(.user))
        live.emit(Self.turnFinished)
        await waitUntil { controller.canSuspend }
        #expect(controller.canSuspend)
        return (ref, controller, live)
    }

    private static let turnFinished = EngineEvent.turnFinished(
        TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: nil,
                  outcome: .completed))

    private static let backgroundTask = EngineEvent.taskStarted(
        TaskSnapshot(id: "t1", kind: .command, description: "Build", toolCallID: nil, startedAt: nil))

    private static let taskFinished = EngineEvent.taskFinished(id: "t1", status: .completed, outputFile: nil,
                                                               summary: nil)

    private static let approval = EngineEvent.approvalRequested(
        ApprovalRequest(id: "r1", toolCallID: nil,
                        kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil)))

    // MARK: - When catalogs are read

    @Test func theFirstReadingIsNotAChange() async {
        let launched = makeWorkspace()
        async let launch: Void = launched.refreshCatalogs()
        async let activation: Void = launched.appBecameActive()
        _ = await (launch, activation)
        #expect(engine.catalogFolders.count == 1)
        #expect(other.catalogFolders.count == 1)

        let activatedFirst = makeWorkspace()
        await activatedFirst.appBecameActive()
        await activatedFirst.refreshCatalogs()
        #expect(engine.catalogFolders.count == 2)
        #expect(other.catalogFolders.count == 2)
        #expect(engine.cliChanges == 0)
    }

    @Test func aNewVersionRereadsThatEngineOnly() async {
        let workspace = await launchedWorkspace()
        update()
        await workspace.appBecameActive()
        #expect(engine.catalogFolders.count == 2)
        #expect(engine.cliChanges == 1)
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["new"])
        #expect(other.catalogFolders.count == 1)
        #expect(other.cliChanges == 0)

        await workspace.appBecameActive()
        #expect(engine.catalogFolders.count == 2)

        update(to: "1.2.0", model: "newest")
        await workspace.refreshInstallations()
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["newest"])
    }

    @Test func aCLIThatAppearsCountsAsAChange() async {
        engine.setInstallation(nil)
        engine.setCatalog(.failure(CatalogRefused()))
        let workspace = await launchedWorkspace()
        #expect(workspace.catalogs[.fake]?.current.isEmpty == true)
        update(to: "1.0.0")
        await workspace.appBecameActive()
        #expect(engine.cliChanges == 1)
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["new"])
    }

    @Test(arguments: [nil, installation(nil)] as [EngineInstallation?])
    func aCLIThatCannotBeReadIsNoChange(_ unread: EngineInstallation?) async {
        let workspace = await launchedWorkspace()
        engine.setInstallation(unread)
        await workspace.appBecameActive()
        engine.setInstallation(Self.installation("1.0.0"))
        await workspace.appBecameActive()
        #expect(engine.cliChanges == 0)
        #expect(engine.catalogFolders.count == 1)
    }

    @Test func returningAfterAnHourRereads() async {
        let workspace = await launchedWorkspace()
        clock.set(start.addingTimeInterval(59 * 60))
        await workspace.appBecameActive()
        #expect(engine.catalogFolders.count == 1)
        #expect(other.catalogFolders.count == 1)

        clock.set(start.addingTimeInterval(60 * 60))
        await workspace.appBecameActive()
        #expect(engine.catalogFolders.count == 2)
        #expect(other.catalogFolders.count == 2)
        #expect(engine.cliChanges == 0)

        await workspace.appBecameActive()
        #expect(engine.catalogFolders.count == 2)
    }

    // MARK: - Overlapping readings

    @Test func anOlderCatalogNeverReplacesANewerOne() async {
        let workspace = makeWorkspace()
        engine.catalogGate.hold()
        let older = Task { await workspace.refreshCatalogs(of: [.fake]) }
        await waitUntil { engine.catalogGate.waiting == 1 }
        engine.setCatalog(.success(Self.catalog("new")))
        let newer = Task { await workspace.refreshCatalogs(of: [.fake]) }
        await waitUntil { engine.catalogGate.waiting == 2 }
        engine.catalogGate.releaseNewest()
        await waitUntil { workspace.catalogs[.fake]?.current.map(\.id) == ["new"] }
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["new"])
        #expect(engine.catalogGate.waiting == 1)
        engine.catalogGate.release()
        _ = await (older.value, newer.value)
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["new"])
        #expect(other.catalogFolders.isEmpty)
    }

    @Test func anOlderVersionReadingIsDropped() async {
        let workspace = await launchedWorkspace()
        engine.installationGate.hold()
        let older = Task { await workspace.refreshInstallations() }
        await waitUntil { engine.installationGate.waiting == 1 }
        update()
        let newer = Task { await workspace.refreshInstallations() }
        await waitUntil { engine.installationGate.waiting == 2 }
        engine.installationGate.releaseNewest()
        await waitUntil { engine.cliChanges == 1 }
        engine.installationGate.release()
        _ = await (older.value, newer.value)
        #expect(engine.cliChanges == 1)
        #expect(workspace.installations[.fake] == Self.installation("1.1.0"))
    }

    @Test func aCancelledCallerLosesNoChange() async {
        let workspace = await launchedWorkspace()
        engine.installationGate.hold()
        engine.setInstallation(Self.installation(nil))
        let unread = Task { await workspace.refreshInstallations() }
        await waitUntil { engine.installationGate.waiting == 1 }
        unread.cancel()
        engine.installationGate.release()
        await unread.value
        #expect(workspace.installations[.fake] == Self.installation("1.0.0"))

        update()
        engine.cliChangeGate.hold()
        let caller = Task { await workspace.refreshInstallations() }
        await waitUntil { engine.cliChangeGate.waiting == 1 }
        caller.cancel()
        engine.cliChangeGate.release()
        await waitUntil { workspace.catalogs[.fake]?.current.map(\.id) == ["new"] }
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["new"])
    }

    @Test func theEngineHearsOfTheChangeBeforeItsCatalogIsRead() async {
        let workspace = await launchedWorkspace()
        update()
        engine.cliChangeGate.hold()
        let activation = Task { await workspace.appBecameActive() }
        await waitUntil { engine.cliChangeGate.waiting == 1 }
        await settle()
        #expect(engine.cliChanges == 1)
        #expect(engine.catalogFolders.count == 1)
        engine.cliChangeGate.release()
        await activation.value
        #expect(engine.catalogFolders.count == 2)
    }

    // MARK: - Open sessions

    @Test func idleSessionsCloseAfterAnUpdate() async throws {
        let workspace = await launchedWorkspace()
        let (ref, controller, live) = try await answeredSession(in: workspace)
        await workspace.appBecameActive()
        #expect(live.closeCalls == 0)

        update()
        await workspace.appBecameActive()
        #expect(live.closeCalls == 1)
        #expect(controller.isIdle)
        #expect(controller.model.items.count == 1)
        #expect(controller.model.lastError == nil)

        await controller.send("again")
        #expect(engine.opened.count == 2)
        #expect(engine.requests.last?.resumeSessionID == ref.sessionID)
        #expect(engine.opened.last?.sent == ["again"])
        workspace.terminateAllNow()
    }

    @Test func workingSessionsFinishFirst() async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        live.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        update()
        await workspace.appBecameActive()
        await settle()
        #expect(live.closeCalls == 0)
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["new"])

        live.emit(Self.turnFinished)
        await waitUntil { controller.isIdle }
        #expect(controller.isIdle)
        #expect(live.closeCalls == 1)
        workspace.terminateAllNow()
    }

    @Test func aSessionWaitingForAnAnswerIsLeftAlone() async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        live.emit(Self.approval)
        await waitUntil { !controller.model.pendingApprovals.isEmpty }
        update()
        await workspace.appBecameActive()
        workspace.startIdleShutdown(after: .seconds(1200), checkEvery: .seconds(60))
        await waitUntil { sleeps.waiting == 1 }
        sleeps.releaseNewest()
        await waitUntil { sleeps.waiting == 1 }
        #expect(live.closeCalls == 0)
        #expect(controller.model.pendingApprovals.count == 1)

        await controller.respond(to: "r1", with: .allow)
        sleeps.releaseNewest()
        await waitUntil { controller.isIdle }
        #expect(live.closeCalls == 1)
        workspace.terminateAllNow()
    }

    /// `untilTurnEnd`: how long the turn goes on after the task ended in it.
    @Test(arguments: [0, 61] as [TimeInterval])
    func aFinishedTaskGetsItsFollowUpFirst(untilTurnEnd: TimeInterval) async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        live.emit(.turnStarted(.user))
        live.emit(Self.backgroundTask)
        await waitUntil { controller.model.tasks.count == 1 }
        update()
        await workspace.appBecameActive()
        live.emit(Self.taskFinished)
        await waitUntil { controller.model.runningTasks.isEmpty }
        let turnEnd = start.addingTimeInterval(untilTurnEnd)
        clock.set(turnEnd)
        live.emit(Self.turnFinished)
        await waitUntil { controller.canSuspend }
        #expect(controller.canSuspend)
        await settle()
        #expect(live.closeCalls == 0)

        workspace.startIdleShutdown(after: .seconds(1200), checkEvery: .seconds(60))
        await waitUntil { sleeps.waiting == 1 }
        clock.set(turnEnd.addingTimeInterval(59))
        sleeps.releaseNewest()
        await waitUntil { sleeps.waiting == 1 }
        #expect(live.closeCalls == 0)

        clock.set(turnEnd.addingTimeInterval(60))
        sleeps.releaseNewest()
        await waitUntil { controller.isIdle }
        #expect(live.closeCalls == 1)
        workspace.terminateAllNow()
    }

    @Test func aFollowUpLeavesRoomForTheNextOne() async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        live.emit(.turnStarted(.user))
        live.emit(Self.backgroundTask)
        await waitUntil { controller.model.tasks.count == 1 }
        update()
        await workspace.appBecameActive()
        live.emit(Self.taskFinished)
        live.emit(Self.turnFinished)
        await waitUntil { controller.canSuspend }
        clock.set(start.addingTimeInterval(10))
        live.emit(.turnStarted(.agent))
        await waitUntil { controller.model.isTurnRunning }
        clock.set(start.addingTimeInterval(200))
        live.emit(Self.turnFinished)
        await waitUntil { controller.canSuspend }
        await settle()
        #expect(live.closeCalls == 0)

        clock.set(start.addingTimeInterval(400))
        live.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        live.emit(Self.turnFinished)
        await waitUntil { controller.isIdle }
        #expect(live.closeCalls == 1)
        workspace.terminateAllNow()
    }

    @Test func aTaskThatEndedJustBeforeTheTurnCountsToo() async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        live.emit(Self.backgroundTask)
        await waitUntil { controller.model.tasks.count == 1 }
        update()
        await workspace.appBecameActive()
        live.emit(Self.taskFinished)
        await waitUntil { controller.model.runningTasks.isEmpty }
        clock.set(start.addingTimeInterval(10))
        live.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        live.emit(Self.turnFinished)
        await waitUntil { !controller.model.isTurnRunning }
        await settle()
        #expect(live.closeCalls == 0)
        workspace.terminateAllNow()
    }

    @Test func aSessionWithAQueuedMessageAnswersItFirst() async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        live.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        await controller.send("next")
        guard case .user(let next) = controller.model.items.last else {
            Issue.record("no message was recorded")
            return
        }
        live.emit(.userMessage(id: next.id, delivery: .queued))
        await waitUntil { controller.model.queuedMessageIDs == [next.id] }
        update()
        await workspace.appBecameActive()
        live.emit(Self.turnFinished)
        await waitUntil { !controller.model.isTurnRunning }
        await settle()
        #expect(live.closeCalls == 0)

        live.emit(.turnStarted(.user))
        live.emit(.userMessage(id: next.id, delivery: .started))
        await waitUntil { controller.model.queuedMessageIDs.isEmpty }
        live.emit(Self.turnFinished)
        await waitUntil { controller.isIdle }
        #expect(live.closeCalls == 1)
        #expect(live.sent == ["hi", "next"])
        workspace.terminateAllNow()
    }

    @Test func aSessionOpeningDuringTheUpdateMovesAfterItsReply() async throws {
        let workspace = await launchedWorkspace()
        engine.openGate.hold()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await waitUntil { engine.openGate.waiting == 1 }
        let sending = Task { await controller.send("hi") }
        await waitUntil { controller.hasUnsentMessages }
        update()
        await workspace.appBecameActive()
        engine.openGate.release()
        await sending.value
        let live = try #require(engine.opened.last)
        await waitUntil { live.sent == ["hi"] }
        #expect(live.sent == ["hi"])
        #expect(live.closeCalls == 0)

        live.emit(.turnStarted(.user))
        live.emit(Self.turnFinished)
        await waitUntil { controller.isIdle }
        #expect(live.closeCalls == 1)
        #expect(engine.opened.count == 1)
        workspace.terminateAllNow()
    }

    @Test func aSessionDeletedWhileItWaitsStaysGone() async throws {
        let workspace = await launchedWorkspace()
        let (ref, controller, live) = try await answeredSession(in: workspace)
        live.emit(.turnStarted(.user))
        live.emit(Self.backgroundTask)
        await waitUntil { controller.model.tasks.count == 1 }
        update()
        await workspace.appBecameActive()
        live.emit(Self.taskFinished)
        live.emit(Self.turnFinished)
        await waitUntil { controller.canSuspend }
        await settle()
        #expect(live.closeCalls == 0)

        try await workspace.delete(ref)
        clock.set(start.addingTimeInterval(60))
        await workspace.suspendOutdatedSessions()
        #expect(live.closeCalls == 1)
        #expect(engine.opened.count == 1)
        #expect(workspace.sessions[ref.projectID] == [])
        workspace.terminateAllNow()
    }

    @Test func aSessionReopenedMeanwhileIsNotClosedAgain() async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        live.emit(Self.approval)
        await waitUntil { !controller.model.pendingApprovals.isEmpty }
        update()
        await workspace.appBecameActive()
        await controller.respond(to: "r1", with: .allow)
        #expect(await controller.suspend())

        await controller.send("again")
        let reopened = try #require(engine.opened.last)
        reopened.emit(.turnStarted(.user))
        reopened.emit(Self.turnFinished)
        await waitUntil { controller.canSuspend }
        await settle()
        #expect(reopened !== live)
        #expect(reopened.closeCalls == 0)
        workspace.terminateAllNow()
    }

    @Test func openSessionsGetNewModelsAndKeepTheirCommands() async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        live.emit(.turnStarted(.user))
        live.emit(.catalog(Self.catalog("old", commands: ["mine"], modes: ["own"])))
        await waitUntil { controller.model.catalog?.commands.map(\.name) == ["mine"] }
        let idle = workspace.newSession(in: try #require(workspace.projects.first).id, engine: .fake)
        await workspace.controller(for: idle).startOrWaitForOpen()
        #expect(await workspace.controller(for: idle).suspend())

        engine.setCatalog(.success(Self.catalog("new", commands: ["listed"], modes: ["general"])))
        await workspace.refreshCatalogs(of: [.fake])
        #expect(controller.model.catalog == Self.catalog("new", commands: ["mine"], modes: ["own"]))
        #expect(await workspace.controller(for: idle).model.catalog
            == Self.catalog("new", commands: ["listed"], modes: ["general"]))
        workspace.terminateAllNow()
    }

    @Test func aSessionRepeatingItsModelsBringsNoOldOnesBack() async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        live.emit(.turnStarted(.user))
        live.emit(.catalog(Self.catalog("old", commands: ["one"])))
        await waitUntil { controller.model.catalog?.commands.map(\.name) == ["one"] }
        engine.setCatalog(.success(Self.catalog("new")))
        await workspace.refreshCatalogs(of: [.fake])

        live.emit(.catalog(Self.catalog("old", commands: ["one", "two"])))
        await waitUntil { controller.model.catalog?.commands.count == 2 }
        #expect(controller.model.catalog == Self.catalog("new", commands: ["one", "two"]))
        #expect(workspace.catalog(for: .fake, folder: folder) == Self.catalog("new", commands: ["one", "two"]))

        live.emit(.catalog(Self.catalog("newest", commands: ["one", "two"])))
        await waitUntil { workspace.catalogs[.fake]?.current.map(\.id) == ["newest"] }
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["newest"])
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func rereadingNeverHoldsUpAMessage() async throws {
        let workspace = await launchedWorkspace()
        let (_, controller, live) = try await answeredSession(in: workspace)
        engine.setInstallation(Self.installation("1.1.0"))
        engine.setCatalog(.failure(CatalogRefused()))
        engine.catalogGate.hold()
        let activation = Task { await workspace.appBecameActive() }
        await waitUntil { engine.catalogGate.waiting == 1 }
        #expect(live.closeCalls == 1)

        let sending = Task { await controller.send("while reading") }
        await waitUntil { engine.opened.last?.sent == ["while reading"] }
        let sentWhileReading = engine.opened.last?.sent
        let stillReading = engine.catalogGate.waiting

        engine.catalogGate.release()
        _ = await (sending.value, activation.value)
        #expect(sentWhileReading == ["while reading"])
        #expect(stillReading == 1)
        #expect(controller.model.lastError == nil)
        #expect(controller.model.items.count == 2)
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["old"])
        workspace.terminateAllNow()
    }

    // MARK: - Update notice

    @Test func aNewerVersionIsOffered() async {
        installFromHomebrew("1.9.0")
        site.release("one@latest", "1.10.0")
        releaseTwo("8.0.0")
        let workspace = makeWorkspace()
        #expect(workspace.updates.isEmpty)
        await workspace.appBecameActive()
        #expect(workspace.updates.map(\.id) == [.fake, .otherFake])
        #expect(workspace.updates.map(\.text) == ["Agent One 1.10.0 is available", "Agent Two 8.0.0 is available"])
        #expect(workspace.updates.map(\.command) == ["brew upgrade --cask one@latest", "brew upgrade two"])
    }

    @Test(arguments: ["1.9.0", "1.8.9"])
    func theSameOrOlderIsNot(_ latest: String) async {
        installFromHomebrew("1.9.0")
        site.release("one@latest", latest)
        releaseTwo("7.0.0")
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        #expect(Set(site.asked) == ["one@latest", "two"])
        #expect(workspace.updates.isEmpty)
    }

    @Test func aVersionThatCannotBeReadOffersNothing() async {
        installFromHomebrew(nil)
        site.release("one@latest", "1.1.0")
        releaseTwo("7.0.0")
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        #expect(workspace.updates.isEmpty)
    }

    @Test func theNoticeGoesOnceUpgraded() async {
        installFromHomebrew("1.0.0")
        site.release("one@latest", "1.1.0")
        releaseTwo("7.0.0")
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        #expect(workspace.updates.map(\.id) == [.fake])

        installFromHomebrew("1.1.0")
        await workspace.refreshInstallations()
        #expect(workspace.updates.isEmpty)
        #expect(site.requests.count == 2)
    }

    @Test func asksAtMostEverySixHours() async {
        installFromHomebrew("1.0.0")
        site.release("one@latest", "1.1.0")
        releaseTwo("7.0.0")
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        #expect(site.requests.count == 2)
        site.release("one@latest", "1.2.0")

        clock.set(start.addingTimeInterval(6 * 3600 - 1))
        await workspace.appBecameActive()
        #expect(site.requests.count == 2)
        _ = workspace.addProject(folder)

        let relaunched = makeWorkspace()
        await relaunched.appBecameActive()
        #expect(site.requests.count == 2)
        #expect(relaunched.updates.map(\.text) == ["Agent One 1.1.0 is available"])

        clock.set(start.addingTimeInterval(6 * 3600))
        await relaunched.appBecameActive()
        #expect(site.requests.count == 4)
        #expect(relaunched.updates.map(\.text) == ["Agent One 1.2.0 is available"])
    }

    @Test func aClockSetBackAsksAgain() async {
        installFromHomebrew("1.0.0")
        site.release("one@latest", "1.1.0")
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        clock.set(start.addingTimeInterval(-3600))
        await workspace.appBecameActive()
        #expect(site.requests.count == 4)
    }

    @Test func anUnreachableSiteIsAskedAgain() async {
        installFromHomebrew("1.0.0")
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        #expect(site.requests.count == 2)
        #expect(workspace.updates.isEmpty)

        site.release("one@latest", "1.1.0")
        await workspace.appBecameActive()
        #expect(site.requests.count == 4)
        #expect(workspace.updates.map(\.id) == [.fake])

        await workspace.appBecameActive()
        #expect(site.requests.count == 4)
    }

    @Test(arguments: [(503, 4), (404, 2)])
    func onlyAnOutageIsAskedAgainAtOnce(status: Int, requests: Int) async {
        installFromHomebrew("1.0.0")
        site.answer("one@latest", with: "<html>")
        site.answer("two", with: "<html>")
        site.setStatus(status)
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        await workspace.appBecameActive()
        #expect(site.requests.count == requests)
    }

    @Test(arguments: [nil, "{}"])
    func aFailedCheckKeepsTheVersionLastRead(_ body: String?) async {
        installFromHomebrew("1.0.0")
        site.release("one@latest", "1.1.0")
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        site.disconnect()
        if let body { site.answer("one@latest", with: body) }
        clock.set(start.addingTimeInterval(6 * 3600))
        await workspace.appBecameActive()
        #expect(site.requests.count == 4)
        #expect(workspace.updates.map(\.text) == ["Agent One 1.1.0 is available"])
    }

    @Test func aCLIOutsideHomebrewIsNeverAskedAbout() async {
        let workspace = await launchedWorkspace()
        await workspace.appBecameActive()
        #expect(workspace.installations.count == 2)
        #expect(site.requests.isEmpty)
        #expect(workspace.updates.isEmpty)
    }

    @Test func theInstallationsAreReadBeforeTheCheck() async {
        site.release("one@latest", "1.1.0")
        let workspace = await launchedWorkspace()
        installFromHomebrew("1.0.0")
        await workspace.appBecameActive()
        #expect(site.asked.contains("one@latest"))
        #expect(workspace.updates.map(\.id) == [.fake])
    }

    @Test func returningDuringACheckAsksOnce() async {
        installFromHomebrew("1.0.0")
        site.release("one@latest", "1.1.0")
        site.gate.hold()
        let workspace = makeWorkspace()
        let first = Task { await workspace.appBecameActive() }
        await waitUntil { site.gate.waiting == 2 }
        let second = Task { await workspace.appBecameActive() }
        await settle()
        #expect(site.requests.count == 2)
        site.gate.release()
        _ = await (first.value, second.value)
        #expect(site.requests.count == 2)
        #expect(workspace.updates.map(\.id) == [.fake])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowSiteHoldsUpNothing() async throws {
        installFromHomebrew("1.0.0")
        site.release("one@latest", "1.1.0")
        site.gate.hold()
        let workspace = await launchedWorkspace()
        let (_, controller, _) = try await answeredSession(in: workspace)
        engine.setCatalog(.success(Self.catalog("new")))
        clock.set(start.addingTimeInterval(3600))
        let activation = Task { await workspace.appBecameActive() }
        await waitUntil { site.gate.waiting == 2 }
        await waitUntil { workspace.catalogs[.fake]?.current.map(\.id) == ["new"] }
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["new"])

        let sending = Task { await controller.send("while asking") }
        await waitUntil { engine.opened.last?.sent.last == "while asking" }
        #expect(engine.opened.last?.sent.last == "while asking")
        #expect(site.gate.waiting == 2)
        #expect(workspace.updates.isEmpty)

        site.gate.release()
        _ = await (sending.value, activation.value)
        #expect(workspace.updates.map(\.id) == [.fake])
        workspace.terminateAllNow()
    }

    @Test func withoutReleasesNothingIsAsked() async {
        installFromHomebrew("1.0.0")
        let workspace = Workspace(engines: [engine, other], storage: storage)
        await workspace.appBecameActive()
        #expect(workspace.updates.isEmpty)
        #expect(WorkspaceStore(storage: storage).load().updatesCheckedAt == nil)
    }

    @Test(arguments: ["", #", "latestVersions": 3, "updatesCheckedAt": "soon""#])
    func stateWithoutUpdateKeysLoads(_ keys: String) throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try Data(#"{"titles": {"s1": "Kept"}\#(keys)}"#.utf8).write(to: storage.appending(path: "workspace.json"))
        let state = WorkspaceStore(storage: storage).load()
        #expect(state.titles == ["s1": "Kept"])
        #expect(state.latestVersions.isEmpty)
        #expect(state.updatesCheckedAt == nil)
    }
}
