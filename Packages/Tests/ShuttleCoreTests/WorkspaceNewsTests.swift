import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceNewsTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceNewsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-news/a", isDirectory: true)
    private let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false)
    private let time = NewsClock()

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    /// First run at 100.
    private func makeWorkspace() -> Workspace {
        let time = time
        return Workspace(engines: [engine], storage: storage, now: { time.date }, sleep: { _ in })
    }

    private var saved: WorkspaceState { WorkspaceStore(storage: storage).load() }

    private func line(_ id: String, _ kind: SessionLine.Kind = .received, at seconds: TimeInterval?) -> SessionLine {
        SessionLine(id: id, kind: kind, name: "Other", text: "Hi", at: seconds.map(date))
    }

    private func setHistory(_ lines: [SessionLine], of id: String) {
        engine.setHistory([.userMessage(UserMessage(id: UUID(), text: "Go"))]
            + lines.map { .event(.sessionLine($0)) }, of: id)
    }

    /// As the window does it.
    @discardableResult
    private func show(_ ref: SessionRef, in workspace: Workspace) async -> SessionController {
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        workspace.threadShown(controller, of: ref)
        return controller
    }

    private func listed(_ ids: [String], in workspace: Workspace) async -> [SessionRef] {
        let project = workspace.addProject(folder)
        for id in ids { engine.list(id, title: id, in: folder) }
        await workspace.refresh()
        await workspace.companionRecordsRead()
        return ids.map { SessionRef(engine: .fake, sessionID: $0, projectID: project.id) }
    }

    // MARK: - What is new

    @Test func theFirstLineSinceTheLastLookIsNew() async {
        let workspace = makeWorkspace()
        workspace.isInFront = true
        let refs = await listed(["a", "b"], in: workspace)
        time.set(110)
        await show(refs[0], in: workspace)
        time.set(120)
        await show(refs[1], in: workspace)
        setHistory([line("1", at: 105), line("2", .sent(failure: nil), at: 130), line("3", at: 131),
                    line("4", at: 132)], of: "a")
        time.set(140)
        let a = await show(refs[0], in: workspace)
        #expect(a.model.newItemID == "session-3")
    }

    @Test func everythingBeforeTheFirstRunCountsAsSeen() async {
        let workspace = makeWorkspace()
        workspace.isInFront = true
        let refs = await listed(["a", "b"], in: workspace)
        setHistory([line("1", at: 50), line("undated", at: nil)], of: "a")
        setHistory([line("1", at: 50), line("2", .brief, at: 105)], of: "b")
        time.set(110)
        #expect(await show(refs[0], in: workspace).model.newItemID == nil)
        #expect(await show(refs[1], in: workspace).model.newItemID == "session-2")
        #expect(saved.newSince == date(100))
        time.set(500)
        _ = makeWorkspace()
        #expect(saved.newSince == date(100))
    }

    @Test func aLaunchWithASessionOpenSavesWhenThisBegan() {
        var state = WorkspaceState()
        let project = Project(folder: folder, name: "a", thread: .teal)
        state.projects = [project]
        state.selection = SessionRef(engine: .fake, sessionID: "a", projectID: project.id)
        WorkspaceStore(storage: storage).save(state)
        _ = makeWorkspace()
        #expect(saved.newSince == date(100))
        time.set(500)
        _ = makeWorkspace()
        #expect(saved.newSince == date(100))
    }

    @Test func aRelaunchKeepsWhatWasSeen() async {
        let first = makeWorkspace()
        first.isInFront = true
        let refs = await listed(["a"], in: first)
        time.set(110)
        await show(refs[0], in: first)
        time.set(120)
        first.terminateAllNow()
        #expect(saved.seenAt == ["a": date(120)])

        setHistory([line("1", at: 115), line("2", .finished, at: 125)], of: "a")
        time.set(130)
        let second = makeWorkspace()
        #expect(second.selection == refs[0])
        let a = await second.controller(for: refs[0])
        second.threadShown(a, of: refs[0])
        #expect(a.model.newItemID == nil)
        second.isInFront = true
        #expect(a.model.newItemID == "session-2")
    }

    @Test func theFirstLaunchIsRememberedAtOnce() {
        _ = makeWorkspace()
        #expect(saved.newSince == date(100))
    }

    @Test func aSessionLeftBeforeItsThreadShowedIsNotSeen() async {
        let workspace = makeWorkspace()
        workspace.isInFront = true
        let refs = await listed(["a", "b"], in: workspace)
        setHistory([line("1", at: 110)], of: "a")
        time.set(130)
        workspace.selection = refs[0]
        time.set(140)
        workspace.selection = refs[1]
        time.set(150)
        #expect(await show(refs[0], in: workspace).model.newItemID == "session-1")
    }

    @Test func theLaterOfBothAppsTimesCounts() async {
        let workspace = makeWorkspace()
        workspace.isInFront = true
        let refs = await listed(["a", "b"], in: workspace)
        for id in ["a", "b"] { setHistory([line("1", at: 110), line("2", at: 120)], of: id) }
        workspace.records[.fake] = CompanionRecords(seenAt: ["a": date(115), "b": date(90)])
        time.set(130)
        #expect(await show(refs[0], in: workspace).model.newItemID == "session-2")
        #expect(await show(refs[1], in: workspace).model.newItemID == "session-1")
    }

    @Test func recordsThatArriveLateCorrectTheMark() async {
        let workspace = makeWorkspace()
        workspace.isInFront = true
        let refs = await listed(["a"], in: workspace)
        setHistory([line("1", at: 110), line("2", at: 120)], of: "a")
        time.set(130)
        let a = await show(refs[0], in: workspace)
        #expect(a.model.newItemID == "session-1")
        workspace.records[.fake] = CompanionRecords(seenAt: ["a": date(115)])
        #expect(a.model.newItemID == "session-2")
        workspace.records[.fake] = CompanionRecords(seenAt: ["a": date(140)])
        #expect(a.model.newItemID == "session-2")
        workspace.records[.fake] = CompanionRecords(seenAt: ["a": date(125)])
        #expect(a.model.newItemID == nil)
    }

    // MARK: - Live

    @Test func aLineInFrontOfTheUserIsNotNew() async {
        let workspace = makeWorkspace()
        workspace.isInFront = true
        let project = workspace.addProject(folder)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let other = workspace.newSession(in: project.id, engine: .fake)
        time.set(110)
        let controller = await show(ref, in: workspace)
        controller.receive(.sessionLine(line("1", at: nil)))
        #expect(controller.model.newItemID == nil)
        time.set(120)
        await show(other, in: workspace)
        time.set(130)
        await show(ref, in: workspace)
        #expect(controller.model.newItemID == nil)
        await show(other, in: workspace)
        time.set(140)
        controller.receive(.sessionLine(line("2", at: nil)))
        time.set(150)
        await show(ref, in: workspace)
        #expect(controller.model.newItemID == "session-2")
        workspace.terminateAllNow()
    }

    @Test func aLineBehindAnotherAppIsNewOnComingBack() async {
        let workspace = makeWorkspace()
        workspace.isInFront = true
        let project = workspace.addProject(folder)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let controller = await show(ref, in: workspace)
        time.set(110)
        workspace.isInFront = false
        #expect(saved.seenAt[ref.sessionID] == date(110))
        time.set(120)
        controller.receive(.sessionLine(line("1", at: nil)))
        #expect(controller.model.newItemID == nil)
        time.set(130)
        workspace.isInFront = true
        #expect(controller.model.newItemID == "session-1")

        time.set(140)
        workspace.isInFront = false
        time.set(150)
        controller.receive(.sessionLine(line("2", at: nil)))
        time.set(160)
        workspace.isInFront = true
        #expect(controller.model.newItemID == "session-1")
        workspace.terminateAllNow()
    }

    @Test func itGoesWhenTheUserSendsOrLeaves() async {
        let workspace = makeWorkspace()
        workspace.isInFront = true
        let project = workspace.addProject(folder)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let other = workspace.newSession(in: project.id, engine: .fake)
        func comeBackToALine(_ id: String, at seconds: TimeInterval) async -> SessionController {
            await show(other, in: workspace)
            time.set(seconds)
            let controller = await workspace.controller(for: ref)
            controller.receive(.sessionLine(line(id, at: nil)))
            time.set(seconds + 5)
            return await show(ref, in: workspace)
        }
        await show(ref, in: workspace)
        let controller = await comeBackToALine("1", at: 110)
        #expect(controller.model.newItemID == "session-1")
        await controller.deliver(brief: "Go", from: "p", titled: "Parent")
        #expect(controller.model.newItemID == "session-1")
        await controller.send("Thanks")
        #expect(controller.model.newItemID == nil)
        workspace.threadShown(controller, of: ref)
        #expect(controller.model.newItemID == nil)

        #expect(await comeBackToALine("2", at: 120).model.newItemID == "session-2")
        time.set(130)
        await show(other, in: workspace)
        time.set(140)
        #expect(await show(ref, in: workspace).model.newItemID == nil)
        workspace.terminateAllNow()
    }

    @Test func aDeletedSessionIsForgotten() async throws {
        let workspace = makeWorkspace()
        workspace.isInFront = true
        let refs = await listed(["a"], in: workspace)
        await show(refs[0], in: workspace)
        try await workspace.delete(refs[0])
        #expect(saved.seenAt.isEmpty)
    }

    // MARK: - Whose name it is

    @Test func aLineFindsItsSessionByTheAgentsID() async {
        engine.assignIDs(["agent-1"])
        let workspace = makeWorkspace()
        let refs = await listed(["b"], in: workspace)
        let own = workspace.newSession(in: refs[0].projectID, engine: .fake)
        let controller = await workspace.controller(for: own)
        controller.receive(.sessionStarted(id: "agent-1", model: nil))
        func found(_ id: String, near ref: SessionRef) -> SessionRef? {
            workspace.session(for: SessionLine(id: "l", kind: .received, name: "Nobody", sessionID: id), near: ref)
        }
        #expect(found("agent-1", near: refs[0]) == own)
        #expect(found("b", near: own) == refs[0])
        #expect(found("b", near: refs[0]) == nil)
        #expect(found("gone", near: own) == nil)
        let named = SessionLine(id: "l", kind: .started, name: workspace.title(of: refs[0]), sessionID: "gone")
        #expect(workspace.session(for: named, near: own) == nil)
        workspace.terminateAllNow()
    }

    @Test func aNameCountsWithinTheFamilyAndOnlyOnce() {
        let project = UUID()
        func ref(_ id: String) -> SessionRef { SessionRef(engine: .fake, sessionID: id, projectID: project) }
        func session(_ id: String, _ title: String, under parent: String? = nil) -> SidebarSession {
            SidebarSession(ref: ref(id), title: title, updatedAt: date(0), parent: parent.map(ref))
        }
        let listed = [session("p", "Parent"), session("a", "Reader", under: "p"), session("b", "Writer", under: "p"),
                      session("c", "Twin", under: "p"), session("d", "Twin", under: "p"), session("x", "Stranger")]
        func found(_ title: String, near id: String) -> SessionRef? {
            Workspace.session(titled: title, inFamilyOf: ref(id), among: listed)
        }
        #expect(found("Writer", near: "p") == ref("b"))
        #expect(found("Writer", near: "a") == ref("b"))
        #expect(found("Parent", near: "a") == ref("p"))
        #expect(found("Reader", near: "a") == nil)
        #expect(found("Twin", near: "p") == nil)
        #expect(found("Stranger", near: "p") == nil)
        #expect(found("Parent", near: "x") == nil)
    }
}

private final class NewsClock: Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 100))

    var date: Date { value.withLock { $0 } }
    func set(_ seconds: TimeInterval) { value.withLock { $0 = Date(timeIntervalSince1970: seconds) } }
}
