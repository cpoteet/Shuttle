import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

final class FamilyClock: Sendable {
    private let seconds = Mutex<TimeInterval>(1_000_000)
    var date: Date { Date(timeIntervalSince1970: seconds.withLock { $0 }) }
    func advance(_ by: TimeInterval) { seconds.withLock { $0 += by } }
}

/// A workspace with one project, and what the tests of families do with it.
@MainActor
final class FamilyBench {
    let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleFamilyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let folder = URL(fileURLWithPath: "/tmp/shuttle-family/a", isDirectory: true)
    let engine: AgentsFakeEngine
    let clock = FamilyClock()
    private(set) var workspace: Workspace
    private(set) var project: Project
    private(set) var notices: [SessionNoticeEvent] = []

    init(assignedIDs: [String] = []) {
        let models = [
            ModelOption(id: "big", displayName: "Big 5", summary: nil, resolvedID: nil, effortLevels: ["low", "high"],
                        supportsFast: true, isRecommended: true),
            ModelOption(id: "small", displayName: "Small 5", summary: nil, resolvedID: nil, effortLevels: ["low"],
                        supportsFast: false, isRecommended: false),
        ]
        engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: !assignedIDs.isEmpty, assignedIDs: assignedIDs,
                                  bundledCatalog: EngineCatalog(current: models, more: [], commands: []),
                                  hasSubSessions: true, modesWithoutAsking: ["bypass"])
        workspace = Workspace(engines: [], storage: storage)
        project = Project(folder: folder, name: "a")
        relaunch()
        project = workspace.addProject(folder)
    }

    deinit { try? FileManager.default.removeItem(at: storage) }

    /// Another workspace over the same storage, as after a quit.
    func relaunch() {
        let clock = clock
        workspace = Workspace(engines: [engine], storage: storage, now: { clock.date },
                              sleep: { _ in try await Task.sleep(for: .milliseconds(1)) })
        workspace.onNotice = { [weak self] in self?.notices.append($0) }
    }

    var saved: WorkspaceState { WorkspaceStore(storage: storage).load() }

    func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
    }

    /// Long enough for anything that is going to happen by itself.
    func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    func session(_ ref: SessionRef) -> AgentsFakeSession? {
        let ids: Set<String> = [ref.sessionID, workspace.agentSessionID(of: ref)]
        let index = engine.requests.lastIndex { request in
            !ids.isDisjoint(with: [request.newSessionID, request.resumeSessionID].compactMap(\.self))
        }
        return index.map { engine.opened[$0] }
    }

    func model(_ ref: SessionRef) -> SessionModel? { workspace.hostedController(for: ref)?.model }

    func play(_ ref: SessionRef, _ events: [EngineEvent]) {
        for event in events { workspace.hostedController(for: ref)?.receive(event) }
    }

    func text(_ text: String) -> EngineEvent { .assistantText(messageID: UUID().uuidString, text: text) }

    func received(from sender: SessionRef, _ text: String = "Go on") -> EngineEvent {
        .sessionLine(SessionLine(id: UUID().uuidString, kind: .received, name: workspace.title(of: sender),
                                 sessionID: workspace.agentSessionID(of: sender), text: text))
    }

    func sent(to other: SessionRef, failure: String? = nil) -> EngineEvent {
        .sessionLine(SessionLine(id: UUID().uuidString, kind: .sent(failure: failure),
                                 name: workspace.title(of: other)))
    }

    /// A named session with a turn behind it, its process up.
    func parent(titled title: String = "Parent") async -> SessionRef {
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.rename(ref, to: title)
        await until { workspace.hostedController(for: ref)?.hasLiveSession == true }
        await until { model(ref)?.isLive == true }
        return ref
    }

    func ask(_ parent: SessionRef, _ id: String = UUID().uuidString, title: String = "Child", brief: String = "Do it",
             model: String? = nil, isAskedFor: Bool = true) -> String {
        play(parent, [.familyRequested(FamilyRequest(id: id, toolCallID: "call", kind: .start(
            title: title, brief: brief, model: model, isAskedFor: isAskedFor)))])
        return id
    }

    func answers(_ ref: SessionRef, _ id: String) -> [FamilyAnswer] {
        (session(ref)?.answers ?? []).filter { $0.id == id }.map(\.answer)
    }

    func child(of parent: SessionRef, titled title: String = "Child") async -> SessionRef {
        let id = ask(parent, title: title)
        await until { !answers(parent, id).isEmpty }
        return workspace.children(of: parent).first { workspace.title(of: $0) == title }
            ?? SessionRef(engine: .fake, sessionID: "none", projectID: project.id)
    }

    /// The reports' texts its agent got, one entry for each message with any.
    func reports(_ ref: SessionRef) -> [[String]] {
        (session(ref)?.messagesSent ?? []).compactMap { message in
            let lines = SessionEnvelope.lines(inReminder: message.text, messageID: "m", at: nil)
            return lines.isEmpty ? nil : lines.map { "\($0.name): \($0.text)" }
        }
    }

    func family(_ ref: SessionRef, wake: String? = nil) async -> FamilyAnswer? {
        let id = UUID().uuidString
        play(ref, [.familyRequested(FamilyRequest(id: id, toolCallID: nil, kind: .family(wake: wake)))])
        await until { !answers(ref, id).isEmpty }
        return answers(ref, id).first
    }

    func finishedNotices(_ ref: SessionRef) -> Int {
        notices.count {
            if case .replyFinished(failed: false, _) = $0.notice { $0.ref == ref } else { false }
        }
    }
}

@MainActor
struct WorkspaceFamilyTests {
    let bench = FamilyBench()
    var workspace: Workspace { bench.workspace }

    // MARK: - Starting

    @Test func aStartTheUserAskedForRunsAtOnce() async throws {
        let parent = await bench.parent()
        workspace.selection = parent
        let id = bench.ask(parent, title: " Read \n the docs ", brief: "Read them all")
        await bench.until { !bench.answers(parent, id).isEmpty }

        let child = try #require(workspace.children(of: parent).first)
        #expect(bench.answers(parent, id).count == 1)
        #expect(bench.answers(parent, id).first?.isError == false)
        #expect(bench.answers(parent, id).first?.text
            .hasPrefix("Started session \"Read the docs\" (session_id: \(child.sessionID))") == true)
        #expect(bench.model(parent)?.pendingApprovals.isEmpty == true)
        #expect(workspace.selection == parent)
        #expect(workspace.title(of: child) == "Read the docs")
        #expect(bench.saved.links[child.sessionID]?.parentID == parent.sessionID)
        #expect(bench.saved.owedReports == [child.sessionID])

        let request = try #require(bench.engine.requests.last)
        #expect(request.familyRole == .child)
        #expect(request.name == "Read the docs")
        #expect(bench.engine.requests.first?.familyRole == .parent)
        let message = try #require(bench.session(child)?.messagesSent.first)
        #expect(!message.isFromUser)
        #expect(message.text.hasSuffix("\n\nRead them all"))
        #expect(SessionEnvelope.parent(inReminder: message.text)?.title == "Parent")
        guard case .session(let line)? = bench.model(child)?.items.first else { return #expect(Bool(false)) }
        #expect(line.kind == .brief && line.text == "Read them all" && line.sessionID == parent.sessionID)
        #expect(bench.session(parent)?.controls.contains(.setName("Parent")) == true)
        workspace.terminateAllNow()
    }

    @Test func aStartOfTheAgentsOwnWaitsForTheCard() async throws {
        let parent = await bench.parent()
        let id = bench.ask(parent, isAskedFor: false)
        let card = try #require(bench.model(parent)?.pendingApprovals.first)
        #expect(card.kind == .subSession(title: "Child", brief: "Do it", model: nil))
        #expect(workspace.status(of: parent) == .approval)
        #expect(workspace.hostedController(for: parent)?.canSuspend == false)
        #expect(bench.notices.map(\.notice) == [.waiting(card)])
        #expect(workspace.children(of: parent).isEmpty)

        await workspace.hostedController(for: parent)?.respond(to: card.id, with: .allow)
        await bench.until { !bench.answers(parent, id).isEmpty }
        #expect(bench.answers(parent, id).map(\.isError) == [false])
        #expect(workspace.children(of: parent).count == 1)
        workspace.terminateAllNow()
    }

    @Test func aStartWithdrawnWhileItsBriefIsOnTheWayLeavesNothing() async {
        let parent = await bench.parent()
        bench.engine.holdSends()
        let id = bench.ask(parent)
        await bench.until { bench.engine.opened.count == 2 && bench.engine.opened[1].sendGate.waiting == 1 }
        bench.play(parent, [.familyRequestWithdrawn(id: id)])
        #expect(workspace.children(of: parent).isEmpty)
        #expect(bench.engine.opened.last?.terminations == 1)
        bench.engine.opened.last?.sendGate.release()
        await bench.settle()
        #expect(workspace.children(of: parent).isEmpty)
        #expect(workspace.owedReports.isEmpty && workspace.links.isEmpty)
        #expect(bench.answers(parent, id).isEmpty)
        workspace.terminateAllNow()
    }

    @Test(arguments: [true, false]) func aSubSessionThatFailsAtOnceIsReported(byDying: Bool) async throws {
        let parent = await bench.parent()
        bench.engine.holdSends()
        let id = bench.ask(parent)
        await bench.until { bench.engine.opened.count == 2 && bench.engine.opened[1].sendGate.waiting == 1 }
        let child = try #require(workspace.children(of: parent).first)
        bench.play(child, [.turnStarted(.agent)] + (byDying ? [.failure(message: "No credit"), .ended(exitCode: 1)]
            : [.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                       durationMs: 1, outcome: .failed(message: "No credit")))]))
        #expect(workspace.waitingReports.isEmpty)
        bench.engine.opened[1].sendGate.release()
        await bench.until { !bench.answers(parent, id).isEmpty && !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: No credit"]])
        #expect(workspace.owedReports.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aStartWithdrawnAfterTheUserWroteThereKeepsTheSession() async throws {
        let parent = await bench.parent()
        bench.engine.holdSends()
        let id = bench.ask(parent)
        await bench.until { bench.engine.opened.count == 2 && bench.engine.opened[1].sendGate.waiting == 1 }
        let child = try #require(workspace.children(of: parent).first)
        let controller = try #require(workspace.hostedController(for: child))
        let sending = Task { await controller.send("Mine") }
        await bench.until { controller.model.items.contains { if case .user = $0 { true } else { false } } }
        bench.play(parent, [.familyRequestWithdrawn(id: id)])
        #expect(workspace.hostedController(for: child) === controller)
        #expect(workspace.owedReports.isEmpty)
        bench.engine.opened[1].sendGate.release()
        await sending.value
        #expect(bench.engine.opened[1].sent.last == "Mine")
        #expect(bench.engine.opened[1].terminations == 0)
        workspace.terminateAllNow()
    }

    @Test func aMessageThatFailedToGoIsNotSentByAWake() async {
        let parent = await bench.parent()
        let child = await bench.child(of: parent)
        bench.play(child, [.turnStarted(.agent), bench.text("Done"), .turnFinished(TurnUsage(
            inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: 1,
            outcome: .completed))])
        let controller = await workspace.controller(for: child)
        await bench.until { controller.canSuspend }
        #expect(await controller.suspend())
        bench.engine.failOpens()
        await controller.send("Old instruction")
        bench.engine.failOpens(false)
        #expect(await bench.family(parent, wake: "Child")?.isError == true)
        #expect(!bench.engine.opened.contains { $0.sent.contains("Old instruction") })
        await controller.send("Go on")
        #expect(bench.session(child)?.sent == ["Old instruction", "Go on"])
        workspace.terminateAllNow()
    }

    @Test func aWokenSessionNobodyCanReachIsAnError() async {
        let parent = await bench.parent()
        let child = await bench.child(of: parent)
        bench.play(child, [.turnStarted(.agent), bench.text("Done"), .turnFinished(TurnUsage(
            inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: 1,
            outcome: .completed))])
        await bench.until { workspace.hostedController(for: child)?.canSuspend == true }
        #expect(await workspace.hostedController(for: child)?.suspend() == true)
        bench.engine.runElsewhere([])
        for _ in 1...2 {
            let answer = await bench.family(parent, wake: "Child")
            #expect(answer?.isError == true, "\(String(describing: answer))")
        }
        bench.engine.runElsewhere([workspace.agentSessionID(of: child)])
        #expect(await bench.family(parent, wake: "Child")?.isError == false)
        workspace.terminateAllNow()
    }

    @Test func aChildWhoseParentIsDeletedMayStartItsOwn() async throws {
        let parent = await bench.parent()
        let child = await bench.child(of: parent)
        #expect(bench.engine.requests.last?.familyRole == .child)
        bench.play(child, [.turnStarted(.agent), bench.text("Done"), .turnFinished(TurnUsage(
            inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: 1,
            outcome: .completed))])
        await bench.until { !bench.reports(parent).isEmpty }
        bench.play(parent, [.turnStarted(.agent), .turnFinished(TurnUsage(
            inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: 1,
            outcome: .completed))])
        await bench.until { workspace.canDelete(parent) }
        try await workspace.delete(parent)
        let controller = await workspace.controller(for: child)
        await bench.until { controller.canSuspend }
        await workspace.suspendOutdatedSessions()
        #expect(controller.isIdle)
        await controller.send("Go on")
        #expect(bench.engine.requests.last?.familyRole == .parent)
        workspace.terminateAllNow()
    }

    @Test func theAgentsWordCountsOnlyInATurnTheUserBegan() async throws {
        let parent = await bench.parent()
        bench.play(parent, [.turnStarted(.agent)])
        _ = bench.ask(parent)
        let card = try #require(bench.model(parent)?.pendingApprovals.first)
        #expect(card.kind == .subSession(title: "Child", brief: "Do it", model: nil))
        #expect(workspace.children(of: parent).isEmpty)
        workspace.terminateAllNow()
    }

    @Test func notNowPassesTheNoteOn() async throws {
        let parent = await bench.parent()
        let id = bench.ask(parent, isAskedFor: false)
        let card = try #require(bench.model(parent)?.pendingApprovals.first)
        await workspace.hostedController(for: parent)?
            .respond(to: card.id, with: .deny(message: "After lunch", interrupt: false))
        await bench.until { !bench.answers(parent, id).isEmpty }
        #expect(bench.answers(parent, id).count == 1)
        #expect(bench.answers(parent, id).first?.text.contains("After lunch") == true)
        #expect(bench.answers(parent, id).first?.text.hasPrefix("Started") == false)
        #expect(bench.answers(parent, id).first?.isError == false)
        #expect(workspace.children(of: parent).isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aModeThatNeverAsksStartsAtOnce() async {
        let parent = await bench.parent()
        await workspace.hostedController(for: parent)?.setPermissionMode("bypass")
        bench.play(parent, [.permissionModeChanged("bypass")])
        let id = bench.ask(parent, isAskedFor: false)
        await bench.until { !bench.answers(parent, id).isEmpty }
        #expect(workspace.children(of: parent).count == 1)
        #expect(bench.engine.requests.last?.permissionMode == "bypass")
        workspace.terminateAllNow()
    }

    @Test func aWithdrawnCardIsGoneAndUnanswered() async throws {
        let parent = await bench.parent()
        let id = bench.ask(parent, isAskedFor: false)
        let card = try #require(bench.model(parent)?.pendingApprovals.first)
        bench.play(parent, [.familyRequestWithdrawn(id: id)])
        #expect(bench.model(parent)?.pendingApprovals.isEmpty == true)
        await workspace.hostedController(for: parent)?.respond(to: card.id, with: .allow)
        await bench.settle()
        #expect(bench.answers(parent, id).isEmpty)
        #expect(workspace.children(of: parent).isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aStartWithdrawnWhileItOpensLeavesNothing() async {
        let parent = await bench.parent()
        bench.engine.openGate.hold()
        let id = bench.ask(parent)
        await bench.until { bench.engine.requests.count == 2 }
        bench.play(parent, [.familyRequestWithdrawn(id: id)])
        bench.engine.openGate.release()
        await bench.until { workspace.children(of: parent).isEmpty }
        #expect(workspace.children(of: parent).isEmpty)
        #expect(bench.engine.opened.last?.sent.isEmpty == true)
        #expect(bench.answers(parent, id).isEmpty)
        #expect(bench.saved.owedReports.isEmpty && bench.saved.links.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aParentThatEndsTakesItsCardAlong() async {
        let parent = await bench.parent()
        bench.play(parent, [.turnStarted(.user)])
        _ = bench.ask(parent, isAskedFor: false)
        bench.play(parent, [.ended(exitCode: 1)])
        #expect(bench.model(parent)?.pendingApprovals.isEmpty == true)
        #expect(workspace.familyWork.requests.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aStartThatFailsLeavesNoRow() async {
        let parent = await bench.parent()
        bench.engine.failOpens()
        let id = bench.ask(parent)
        await bench.until { !bench.answers(parent, id).isEmpty }
        #expect(bench.answers(parent, id).map(\.isError) == [true])
        #expect(bench.answers(parent, id).first?.text.contains("The agent is missing.") == true)
        #expect(workspace.sessions[bench.project.id]?.map(\.ref) == [parent])
        #expect(bench.saved.owedReports.isEmpty && bench.saved.links.isEmpty && bench.saved.marks.isEmpty)
        #expect(bench.saved.titles == [parent.sessionID: "Parent"])
        #expect(bench.notices.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func theSameRequestTwiceStartsOne() async {
        let parent = await bench.parent()
        let id = bench.ask(parent, "same")
        _ = bench.ask(parent, "same")
        await bench.until { !bench.answers(parent, id).isEmpty }
        await bench.settle()
        #expect(bench.answers(parent, id).count == 1)
        #expect(workspace.children(of: parent).count == 1)
        workspace.terminateAllNow()
    }

    @Test func settingsComeFromTheParent() async throws {
        let parent = await bench.parent()
        let controller = try #require(workspace.hostedController(for: parent))
        await controller.setModel("big")
        await controller.setEffort("high")
        await controller.setPermissionMode("plan")
        await controller.setFastMode(true)
        await controller.addExtraFolder(URL(fileURLWithPath: "/tmp/extra", isDirectory: true))
        _ = await bench.child(of: parent, titled: "Same")
        let same = try #require(bench.engine.requests.last)
        #expect(same.model == "big" && same.effort == "high" && same.permissionMode == "plan" && same.fastMode == true)
        #expect(same.extraFolders.map(\.path) == ["/tmp/extra"])

        let id = bench.ask(parent, title: "Other", model: "small 5")
        await bench.until { !bench.answers(parent, id).isEmpty }
        let other = try #require(bench.engine.requests.last)
        #expect(other.model == "small" && other.effort == nil && other.fastMode == nil)
        #expect(other.permissionMode == "plan")
        workspace.terminateAllNow()
    }

    @Test func aTakenTitleGetsANumber() async {
        let parent = await bench.parent(titled: "Child")
        _ = await bench.child(of: parent, titled: "Child 2")
        let id = bench.ask(parent, title: "child")
        await bench.until { !bench.answers(parent, id).isEmpty }
        #expect(Set(workspace.children(of: parent).map(workspace.title(of:))) == ["Child 2", "child 3"])
        workspace.terminateAllNow()
    }

    @Test func onlyFourWorkAtOnce() async throws {
        let parent = await bench.parent()
        let ids = (1...5).map { bench.ask(parent, title: "Child \($0)") }
        await bench.until { ids.allSatisfy { !bench.answers(parent, $0).isEmpty } }
        #expect(ids.flatMap { bench.answers(parent, $0) }.map(\.isError).filter { $0 }.count == 1)
        #expect(workspace.children(of: parent).count == 4)

        let first = try #require(workspace.children(of: parent).first)
        bench.play(first, [.turnStarted(.agent), finished(.completed)])
        let id = bench.ask(parent, title: "One more")
        await bench.until { !bench.answers(parent, id).isEmpty }
        #expect(bench.answers(parent, id).first?.isError == false)
        workspace.terminateAllNow()
    }

    @Test func aSubSessionStartsNone() async {
        let parent = await bench.parent()
        let child = await bench.child(of: parent)
        let id = bench.ask(child)
        await bench.until { !bench.answers(child, id).isEmpty }
        #expect(bench.answers(child, id).map(\.isError) == [true])
        #expect(workspace.children(of: child).isEmpty)
        workspace.terminateAllNow()
    }

    // MARK: - Names

    @Test func aRenameIsPassedOn() async {
        let parent = await bench.parent()
        let child = await bench.child(of: parent)
        workspace.rename(child, to: "Docs")
        await bench.until { bench.session(child)?.controls.contains(.setName("Docs")) == true }
        #expect(bench.session(child)?.controls == [.setName("Docs")])
        workspace.terminateAllNow()
    }

    @Test func aSessionWithoutFamilyKeepsItsName() async {
        let alone = await bench.parent()
        workspace.rename(alone, to: "Other")
        await bench.settle()
        #expect(bench.session(alone)?.controls == [])
        #expect(bench.engine.requests.first?.name == nil)
        workspace.terminateAllNow()
    }

    // MARK: - Waking

    @Test func theFamilyIsListedAndASleeperWoken() async throws {
        let parent = await bench.parent()
        let child = await bench.child(of: parent)
        await bench.until { bench.model(child)?.isLive == true }
        bench.play(child, [.turnStarted(.agent), finished(.completed)])
        await bench.until { !bench.reports(parent).isEmpty }
        bench.play(parent, [.turnStarted(.agent), finished(.completed)])
        #expect(await workspace.hostedController(for: child)?.suspend() == true)

        let list = await bench.family(parent)
        #expect(list?.text.contains("- \"Parent\", this session") == true)
        #expect(list?.text.contains("- \"Child\": not working, asleep") == true)
        let opens = bench.engine.requests.count
        let answer = await bench.family(parent, wake: "child")
        #expect(answer?.isError == false)
        #expect(workspace.hostedController(for: child)?.hasLiveSession == true)
        #expect(bench.engine.requests.count == opens + 1)
        #expect(bench.engine.requests.last?.resumeSessionID == child.sessionID)
        #expect(bench.session(child)?.sent.isEmpty == true)

        #expect(await bench.family(parent, wake: "Nobody")?.isError == true)
        workspace.terminateAllNow()
    }

    @Test func aSessionAnotherAppRunsIsNotOpenedAgain() async {
        let parent = await bench.parent()
        let child = await bench.child(of: parent)
        await bench.until { bench.model(child)?.isLive == true }
        bench.play(child, [.turnStarted(.agent), finished(.completed)])
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(await workspace.hostedController(for: child)?.suspend() == true)
        bench.engine.runElsewhere([child.sessionID])
        let opens = bench.engine.requests.count
        let answer = await bench.family(parent, wake: "Child")
        #expect(answer?.text.contains("another app") == true)
        #expect(bench.engine.requests.count == opens)
        workspace.terminateAllNow()
    }

    @Test func onlyItsOwnFamilyIsWoken() async {
        let parent = await bench.parent()
        _ = await bench.child(of: parent)
        _ = await bench.parent(titled: "Stranger")
        #expect(await bench.family(parent, wake: "Stranger")?.isError == true)
        #expect(await bench.family(parent)?.text.contains("Stranger") == false)
        workspace.terminateAllNow()
    }

    // MARK: - Deleting

    @Test func deletingTheParentDropsItsReports() async throws {
        let parent = await bench.parent()
        let child = await bench.child(of: parent)
        try await workspace.delete(parent)
        #expect(bench.saved.owedReports.isEmpty && bench.saved.links.isEmpty)
        bench.play(child, [.turnStarted(.agent), finished(.completed)])
        await bench.settle()
        #expect(bench.saved.waitingReports.isEmpty)
        #expect(bench.finishedNotices(child) == 1)
        #expect(workspace.sessions[bench.project.id]?.map(\.ref) == [child])
        workspace.terminateAllNow()
    }
}
