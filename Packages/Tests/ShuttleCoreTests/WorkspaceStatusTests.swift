import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceStatusTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceStatusTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-status/a", isDirectory: true)
    private let otherFolder = URL(fileURLWithPath: "/tmp/shuttle-status/b", isDirectory: true)
    private let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false)
    private let time = StatusClock()

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace() -> Workspace {
        let time = time
        return Workspace(engines: [engine], storage: storage, now: { time.date }, sleep: { _ in })
    }

    private var saved: WorkspaceState { WorkspaceStore(storage: storage).load() }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    private func ids(_ rows: [StatusRow]) -> [String] { rows.map(\.session.ref.sessionID) }

    private func live(_ workspace: Workspace, in project: Project) async -> (SessionRef, SessionController) {
        let ref = workspace.newSession(in: project.id, engine: .fake)
        return (ref, await workspace.controller(for: ref))
    }

    /// Feeds events through the controller, as its process would.
    private func play(_ events: [EngineEvent], in controller: SessionController) {
        for event in events { controller.receive(event) }
    }

    private func reply(_ outcome: TurnOutcome = .completed) -> [EngineEvent] {
        [.turnStarted(.user), finished(outcome)]
    }

    private func taskEnd(_ id: String) -> EngineEvent {
        .taskFinished(id: id, status: .completed, outputFile: nil, summary: nil)
    }

    private func tool(_ id: String) -> EngineEvent {
        .approvalRequested(ApprovalRequest(id: id, toolCallID: nil, kind: .tool(
            name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil)))
    }

    private func question(_ id: String) -> EngineEvent {
        .approvalRequested(ApprovalRequest(id: id, toolCallID: nil, kind: .questions([
            AgentQuestion(question: "Which?", header: "Pick", options: [], allowsMultiple: false),
        ])))
    }

    // MARK: - Opening at a message

    @Test func openingAtAnItemSetsTheTargetUntilAnythingElseOpens() {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let other = workspace.newSession(in: project.id, engine: .fake)
        let count = workspace.openCount

        workspace.open(ref, at: "assistant-x")
        let first = workspace.threadTarget
        #expect(workspace.selection == ref)
        #expect(workspace.openCount == count + 1)
        #expect(first?.ref == ref && first?.itemID == "assistant-x")

        workspace.open(ref, at: "assistant-x")
        #expect(workspace.threadTarget != first)

        workspace.open(ref)
        #expect(workspace.threadTarget == nil)

        workspace.open(ref, at: "assistant-x")
        workspace.wentTo(ThreadTarget(ref: ref, itemID: "assistant-x", request: 0))
        #expect(workspace.threadTarget != nil, "an earlier one")
        workspace.wentTo(workspace.threadTarget!)
        #expect(workspace.threadTarget == nil)

        workspace.open(ref, at: "assistant-x")
        workspace.selection = other
        #expect(workspace.threadTarget == nil)
    }

    // MARK: - Status and groups

    @Test func statusPrecedence() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let failed = reply(.failed(message: "Overloaded"))
        let cases: [([EngineEvent], SessionStatus)] = [
            ([], .idle),
            ([tool("a"), question("q")], .approval),
            ([question("q")], .question),
            (failed + [tool("a")], .approval),
            (failed + [backgroundTask("t", "Build")], .failed),
            (reply() + [backgroundTask("t", "Build")], .working),
            ([.turnStarted(.user)], .working),
            (reply(), .finished),
        ]
        for (events, expected) in cases {
            let (ref, controller) = await live(workspace, in: project)
            play(events, in: controller)
            #expect(workspace.status(of: ref) == expected)
        }
        workspace.terminateAllNow()
    }

    @Test func groupsAreOrdered() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        func session(at seconds: TimeInterval, _ events: [EngineEvent]) async -> String {
            let (ref, controller) = await live(workspace, in: project)
            time.set(seconds)
            play(events, in: controller)
            return ref.sessionID
        }
        let error = await session(at: 100, reply(.failed(message: "Overloaded")))
        let asks = await session(at: 110, [question("q")])
        let lateApproval = await session(at: 130, [tool("a")])
        let earlyApproval = await session(at: 120, [tool("a")])
        let lateWork = await session(at: 220, [.turnStarted(.user)])
        let earlyWork = await session(at: 210, [.turnStarted(.user)])
        let early = await session(at: 310, reply())
        let late = await session(at: 320, reply())

        let groups = workspace.statusGroups
        #expect(ids(groups.needsYou) == [earlyApproval, lateApproval, asks, error])
        #expect(ids(groups.working) == [earlyWork, lateWork])
        #expect(ids(groups.finished) == [late, early])
        #expect(groups.needsYou.map(\.since) == [120, 130, 110, 100].map(date))
        #expect(groups.finished.first?.folderName == project.name)
        #expect(!groups.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aSessionInTwoProjectsCountsOnce() async throws {
        engine.list("s1", in: folder)
        engine.list("s1", in: otherFolder)
        let workspace = makeWorkspace()
        let first = workspace.addProject(folder)
        let second = workspace.addProject(otherFolder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "s1", projectID: second.id)
        let controller = await workspace.controller(for: ref)
        play(reply(), in: controller)
        #expect(workspace.statusGroups.finished.map(\.session.ref) == [ref])
        play([tool("a")], in: controller)
        #expect(workspace.statusGroups.needsYou.count == 1)
        for id in [first.id, second.id] { #expect(workspace.needsYouCount(in: id) == 1) }
        #expect(workspace.needsYouCount(in: Project.noFolderID) == 0)
        workspace.terminateAllNow()
    }

    @Test func theStepIsTheToolElseTheTask() async {
        let workspace = makeWorkspace()
        let (ref, controller) = await live(workspace, in: workspace.addProject(folder))
        #expect(workspace.currentStep(of: ref) == nil)
        play([.turnStarted(.user), .toolCall(ToolCall(id: "c", name: "Run", kind: .command, summary: "swift test",
                                                      filePath: nil, input: nil))], in: controller)
        #expect(workspace.currentStep(of: ref) == "swift test")
        play([backgroundTask("t", "Build"), finished(.completed)], in: controller)
        #expect(workspace.currentStep(of: ref) == "Build")
        workspace.terminateAllNow()
    }

    // MARK: - Entering and leaving

    @Test func aReplyFinishedElsewhereIsMarkedAndOneInViewIsNot() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (open, openController) = await live(workspace, in: project)
        workspace.selection = open
        workspace.isInFront = true
        let (elsewhere, elsewhereController) = await live(workspace, in: project)
        play(reply(), in: openController)
        play(reply(), in: elsewhereController)
        #expect(workspace.status(of: open) == .idle)
        #expect(workspace.status(of: elsewhere) == .finished)
        play(reply(.failed(message: "Overloaded")), in: openController)
        #expect(workspace.status(of: open) == .idle)
        workspace.terminateAllNow()
    }

    @Test func finishedBehindAnotherAppStaysUntilShuttleIsBack() async {
        let workspace = makeWorkspace()
        let (ref, controller) = await live(workspace, in: workspace.addProject(folder))
        workspace.selection = ref
        play(reply(), in: controller)
        #expect(workspace.status(of: ref) == .finished)
        workspace.isInFront = true
        #expect(workspace.status(of: ref) == .idle)
        workspace.terminateAllNow()
    }

    @Test func openingClearsFinishedAndErrorButNotAnApproval() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        workspace.isInFront = true
        for (events, after) in [(reply(), SessionStatus.idle), (reply(.failed(message: "Overloaded")), .idle),
                                ([tool("a")], .approval)] {
            let (ref, controller) = await live(workspace, in: project)
            play(events, in: controller)
            workspace.open(ref)
            #expect(workspace.selection == ref)
            #expect(workspace.status(of: ref) == after)
        }
        workspace.terminateAllNow()
    }

    @Test func aNewTurnClearsTheMark() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        for outcome in [TurnOutcome.completed, .failed(message: "Overloaded")] {
            let (ref, controller) = await live(workspace, in: project)
            play(reply(outcome), in: controller)
            play([.turnStarted(.user)], in: controller)
            #expect(workspace.status(of: ref) == .working)
            play([finished(.interrupted)], in: controller)
            #expect(workspace.status(of: ref) == .idle)
        }
        workspace.terminateAllNow()
    }

    @Test func aReplyWaitsForItsTaskBeforeItIsFinished() async {
        let workspace = makeWorkspace()
        let (ref, controller) = await live(workspace, in: workspace.addProject(folder))
        time.set(100)
        play([.turnStarted(.user), backgroundTask("t", "Build"), finished(.completed)], in: controller)
        #expect(workspace.status(of: ref) == .working)
        time.set(900)
        play([taskEnd("t")], in: controller)
        #expect(workspace.status(of: ref) == .finished)
        #expect(workspace.statusGroups.finished.first?.since == date(900))
        workspace.terminateAllNow()
    }

    @Test func markedUnreadSurvivesComingBack() async {
        let workspace = makeWorkspace()
        let (ref, _) = await live(workspace, in: workspace.addProject(folder))
        workspace.selection = ref
        workspace.isInFront = true
        workspace.markUnread(ref)
        #expect(workspace.status(of: ref) == .finished)
        workspace.isInFront = false
        workspace.isInFront = true
        #expect(workspace.status(of: ref) == .finished)
        workspace.open(ref)
        #expect(workspace.status(of: ref) == .idle)
        workspace.terminateAllNow()
    }

    @Test func markUnreadIgnoresASessionThatIsBusy() async {
        let workspace = makeWorkspace()
        let (ref, controller) = await live(workspace, in: workspace.addProject(folder))
        play([.turnStarted(.user)], in: controller)
        workspace.markUnread(ref)
        play([finished(.interrupted)], in: controller)
        #expect(workspace.status(of: ref) == .idle)
        workspace.terminateAllNow()
    }

    @Test func markReadClearsFinishedAndError() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        for outcome in [TurnOutcome.completed, .failed(message: "Overloaded")] {
            let (ref, controller) = await live(workspace, in: project)
            play(reply(outcome), in: controller)
            workspace.markRead(ref)
            #expect(workspace.status(of: ref) == .idle)
        }
        workspace.terminateAllNow()
    }

    @Test func clearLeavesASessionThatStillWorks() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (done, doneController) = await live(workspace, in: project)
        let (busy, busyController) = await live(workspace, in: project)
        let (error, errorController) = await live(workspace, in: project)
        play(reply(), in: doneController)
        play(reply() + [backgroundTask("t", "Build")], in: busyController)
        play(reply(.failed(message: "Overloaded")), in: errorController)
        workspace.clearFinished()
        #expect(workspace.status(of: done) == .idle)
        #expect(workspace.status(of: error) == .failed)
        play([taskEnd("t")], in: busyController)
        #expect(workspace.status(of: busy) == .finished)
        workspace.terminateAllNow()
    }

    @Test func openingAnErrorShowsWhatItWas() async {
        for relaunches in [false, true] {
            let id = "crashed-\(relaunches)"
            engine.list(id, in: folder)
            var workspace = makeWorkspace()
            let project = workspace.addProject(folder)
            await workspace.refresh()
            let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
            let controller = await workspace.controller(for: ref)
            await controller.start()
            play([.turnStarted(.user), .ended(exitCode: 9)], in: controller)
            #expect(workspace.status(of: ref) == .failed)
            if relaunches {
                workspace.terminateAllNow()
                workspace = makeWorkspace()
                await workspace.refresh()
            }
            workspace.isInFront = true
            workspace.open(ref)
            let shown = await workspace.controller(for: ref)
            #expect(shown !== controller)
            #expect(shown.model.lastError == "The agent exited with code 9.")
            workspace.selection = nil
            workspace.open(ref)
            #expect(await workspace.controller(for: ref).model.lastError == nil)
            workspace.terminateAllNow()
        }
    }

    @Test func aNewMessageForgetsTheErrorThatWasShown() async {
        let workspace = makeWorkspace()
        let (ref, controller) = await live(workspace, in: workspace.addProject(folder))
        play(reply(.failed(message: "Overloaded")), in: controller)
        workspace.open(ref)
        controller.model.recordUserMessage(UserMessage(id: UUID(), text: "Again"))
        play([.turnStarted(.user), finished(.completed)], in: controller)
        #expect(await workspace.controller(for: ref).model.lastError == nil)
        workspace.terminateAllNow()
    }

    // MARK: - Saving

    @Test func marksSurviveARelaunch() async throws {
        engine.list("done", in: folder)
        engine.list("error", in: folder)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        for (id, seconds, outcome) in [("done", 100.0, TurnOutcome.completed), ("error", 200, .failed(message: "No"))] {
            let controller = await workspace.controller(
                for: SessionRef(engine: .fake, sessionID: id, projectID: project.id))
            time.set(seconds)
            play(reply(outcome), in: controller)
        }
        workspace.terminateAllNow()

        let next = makeWorkspace()
        #expect(next.statusGroups.isEmpty)
        await next.refresh()
        #expect(ids(next.statusGroups.finished) == ["done"])
        #expect(ids(next.statusGroups.needsYou) == ["error"])
        #expect(next.statusGroups.needsYou.first?.since == date(200))
    }

    @Test(arguments: ["", #","marks":3"#, #","marks":{"s1":{"kind":"later"}}"#])
    func olderAndOddFilesLoad(marks: String) throws {
        let project = Project(folder: folder, name: "a")
        let list = String(decoding: try JSONEncoder().encode([project]), as: UTF8.self)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try Data("{\"projects\":\(list)\(marks)}".utf8).write(to: storage.appending(path: "workspace.json"))
        let workspace = makeWorkspace()
        #expect(workspace.projects.map(\.id) == [project.id])
        #expect(workspace.statusGroups.isEmpty)
    }

    @Test func deletingOrRemovingDropsMarks() async throws {
        for id in ["deleted", "removed", "shared"] { engine.list(id, in: folder) }
        engine.list("shared", in: otherFolder)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        _ = workspace.addProject(otherFolder)
        await workspace.refresh()
        func ref(_ id: String) -> SessionRef { SessionRef(engine: .fake, sessionID: id, projectID: project.id) }
        for id in ["deleted", "removed", "shared"] { workspace.markUnread(ref(id)) }
        #expect(Set(saved.marks.keys) == ["deleted", "removed", "shared"])
        try await workspace.delete(ref("deleted"))
        #expect(Set(saved.marks.keys) == ["removed", "shared"])
        try await workspace.removeProject(project.id)
        #expect(Set(saved.marks.keys) == ["shared"])
    }

    @Test func quittingLeavesNoErrorMarks() async {
        let workspace = makeWorkspace()
        let (_, controller) = await live(workspace, in: workspace.addProject(folder))
        play([.turnStarted(.user)], in: controller)
        workspace.terminateAllNow()
        play([.ended(exitCode: 15)], in: controller)
        #expect(controller.model.hasEnded)
        #expect(saved.marks.isEmpty)
    }
}

final class StatusClock: Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 0))

    var date: Date { value.withLock { $0 } }
    func set(_ seconds: TimeInterval) { value.withLock { $0 = Date(timeIntervalSince1970: seconds) } }
}
