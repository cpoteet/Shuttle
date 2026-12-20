import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

private final class WorkspaceLiveSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let inputs = Mutex<[String]>([])
    private let terminations = Mutex(0)
    private let closes = Mutex(0)
    private let holdsClose: Bool
    private let canUndo: Bool
    private let heldClose = Mutex<CheckedContinuation<Void, Never>?>(nil)

    /// `holdsClose`: `close()` waits until `terminateNow()`.
    init(holdsClose: Bool = false, canUndo: Bool = false) {
        (events, continuation) = AsyncStream.makeStream()
        self.holdsClose = holdsClose
        self.canUndo = canUndo
    }

    var sent: [String] { inputs.withLock { $0 } }
    var terminateNowCalls: Int { terminations.withLock { $0 } }
    var closeCalls: Int { closes.withLock { $0 } }
    var isHoldingClose: Bool { heldClose.withLock { $0 != nil } }

    func emit(_ event: EngineEvent) { continuation.yield(event) }

    func send(_ input: UserInput) async throws { inputs.withLock { $0.append(input.text) } }
    func perform(_ control: SessionControl) async throws {}
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: canUndo, files: [], error: nil)
    }
    func close() async {
        closes.withLock { $0 += 1 }
        if holdsClose {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                heldClose.withLock { $0 = waiter }
            }
        }
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }
    func terminateNow() {
        terminations.withLock { $0 += 1 }
        heldClose.withLock { held in
            held?.resume()
            held = nil
        }
    }
}

private struct Deletion: Equatable {
    let sessionID: String
    let folder: URL
}

private struct DeleteFailure: Error, Equatable {
    let message: String
}

private struct OpenRefused: LocalizedError {
    var errorDescription: String? { "The agent could not start." }
}

private final class WorkspaceEngine: AgentEngine {
    private struct State {
        var sessions: [String: [SessionSummary]] = [:]
        var history: [String: [HistoryEntry]] = [:]
        var requests: [SessionRequest] = []
        var opened: [WorkspaceLiveSession] = []
        var deletions: [Deletion] = []
        var unclosedAtDelete: [Int] = []
        var holdsCloses = false
        var failsOpens = false
        var deleteFailure: DeleteFailure?
        var holdsDeletes = false
        var heldDelete: CheckedContinuation<Void, Never>?
        var holdsNextListing = false
        var heldListing: CheckedContinuation<Void, Never>?
    }

    let descriptor: EngineDescriptor
    private let state = Mutex(State())

    init(canUndoFiles: Bool = false) {
        descriptor = EngineDescriptor(
            id: .claude, displayName: "Fake", cliName: "fake",
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             canUndoFiles: canUndoFiles, permissionModes: []))
    }

    var requests: [SessionRequest] { state.withLock { $0.requests } }
    var opened: [WorkspaceLiveSession] { state.withLock { $0.opened } }
    var deletions: [Deletion] { state.withLock { $0.deletions } }
    /// For each `deleteSession`, how many opened sessions had not been closed yet.
    var unclosedAtDelete: [Int] { state.withLock { $0.unclosedAtDelete } }

    /// Sessions opened from now on hold their `close()` until `terminateNow()`.
    func holdCloses() { state.withLock { $0.holdsCloses = true } }

    func failOpens(_ fails: Bool) { state.withLock { $0.failsOpens = fails } }

    func list(_ id: String, title: String, updatedAt: Date = Date(timeIntervalSince1970: 1000), in folder: URL) {
        let summary = SessionSummary(id: id, engine: .claude, folder: folder, title: title, updatedAt: updatedAt)
        state.withLock { $0.sessions[folder.path, default: []].append(summary) }
    }

    func setHistory(_ entries: [HistoryEntry], of id: String) {
        state.withLock { $0.history[id] = entries }
    }

    func failDeletes(_ failure: DeleteFailure) {
        state.withLock { $0.deleteFailure = failure }
    }

    func unlist(_ id: String) {
        state.withLock { state in
            for key in state.sessions.keys { state.sessions[key]?.removeAll { $0.id == id } }
        }
    }

    /// Each `deleteSession` waits for `releaseDelete()`.
    func holdDeletes() { state.withLock { $0.holdsDeletes = true } }
    var isHoldingDelete: Bool { state.withLock { $0.heldDelete != nil } }
    func releaseDelete() {
        state.withLock { state in
            state.holdsDeletes = false
            state.heldDelete?.resume()
            state.heldDelete = nil
        }
    }

    /// The next `sessions(in:)` reads the list, then waits for `releaseListing()` before returning it.
    func holdNextListing() { state.withLock { $0.holdsNextListing = true } }
    var isHoldingListing: Bool { state.withLock { $0.heldListing != nil } }
    func releaseListing() {
        state.withLock { state in
            state.heldListing?.resume()
            state.heldListing = nil
        }
    }

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        if state.withLock({ $0.failsOpens }) { throw OpenRefused() }
        let session = WorkspaceLiveSession(holdsClose: state.withLock { $0.holdsCloses },
                                           canUndo: descriptor.capabilities.canUndoFiles)
        state.withLock {
            $0.requests.append(request)
            $0.opened.append(session)
        }
        return session
    }

    func sessions(in folder: URL) async -> [SessionSummary] {
        let (listed, holds) = state.withLock { state in
            defer { state.holdsNextListing = false }
            return (state.sessions[folder.path] ?? [], state.holdsNextListing)
        }
        if holds {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                state.withLock { $0.heldListing = waiter }
            }
        }
        return listed
    }

    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        state.withLock { $0.history[sessionID] ?? [] }
    }

    func deleteSession(_ sessionID: String, in folder: URL) async throws {
        if state.withLock({ $0.holdsDeletes }) {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                state.withLock { $0.heldDelete = waiter }
            }
        }
        try state.withLock { state in
            state.unclosedAtDelete.append(state.opened.filter { $0.closeCalls == 0 }.count)
            state.deletions.append(Deletion(sessionID: sessionID, folder: folder))
            if let failure = state.deleteFailure { throw failure }
            guard state.sessions[folder.path]?.contains(where: { $0.id == sessionID }) == true else {
                throw DeleteFailure(message: "not found")
            }
            for key in state.sessions.keys {
                state.sessions[key]?.removeAll { $0.id == sessionID }
            }
        }
    }
}

@MainActor
final class WorkspaceTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let engine = WorkspaceEngine()
    private let folderA = URL(fileURLWithPath: "/tmp/shuttle-workspace/a b", isDirectory: true)
    private let folderB = URL(fileURLWithPath: "/tmp/shuttle-workspace/b", isDirectory: true)
    private let createdAt = Date(timeIntervalSince1970: 5000)

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace() -> Workspace {
        let createdAt = createdAt
        return Workspace(engines: [engine], storage: storage, now: { createdAt })
    }

    private func newID() -> String { UUID().uuidString.lowercased() }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func titles(_ workspace: Workspace, _ project: Project) -> [String] {
        workspace.sessions[project.id]?.map(\.title) ?? []
    }

    private var usage: TurnUsage {
        TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: nil,
                  outcome: .completed)
    }

    @Test func projectsPersist() {
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let b = workspace.addProject(folderB)
        #expect(workspace.addProject(folderA) == a)
        #expect(workspace.addProject(URL(fileURLWithPath: "/tmp/shuttle-workspace/a b/")) == a)
        #expect(a.name == "a b")
        #expect(workspace.projects == [a, b])
        #expect(makeWorkspace().projects == [a, b])
    }

    @Test func selectionPersists() {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = SessionRef(engine: .claude, sessionID: newID(), projectID: project.id)
        workspace.selection = ref
        #expect(makeWorkspace().selection == ref)
    }

    @Test func selectionOfAGoneProjectIsCleared() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        workspace.selection = SessionRef(engine: .claude, sessionID: newID(), projectID: project.id)
        try await workspace.removeProject(project.id)
        #expect(workspace.selection == nil)
        #expect(workspace.projects.isEmpty)
        #expect(workspace.sessions[project.id] == nil)
        let reloaded = makeWorkspace()
        #expect(reloaded.projects.isEmpty)
        #expect(reloaded.selection == nil)
    }

    @Test func overrideWinsAndClears() async {
        let id = newID()
        engine.list(id, title: "Fix bug", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        #expect(titles(workspace, project) == ["Fix bug"])
        let ref = SessionRef(engine: .claude, sessionID: id, projectID: project.id)
        workspace.rename(ref, to: "Release notes")
        #expect(titles(workspace, project) == ["Release notes"])
        let reloaded = makeWorkspace()
        await reloaded.refresh()
        #expect(titles(reloaded, project) == ["Release notes"])
        reloaded.rename(ref, to: "")
        #expect(titles(reloaded, project) == ["Fix bug"])
    }

    @Test func newSessionListedBeforeSaved() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        #expect(ref.sessionID == ref.sessionID.lowercased())
        #expect(UUID(uuidString: ref.sessionID) != nil)
        #expect(ref.projectID == project.id)
        let placeholder = SidebarSession(ref: ref, title: "New session", updatedAt: createdAt)
        #expect(workspace.sessions[project.id] == [placeholder])
        await waitUntil { !engine.requests.isEmpty }
        let request = try #require(engine.requests.first)
        #expect(request.newSessionID == ref.sessionID)
        #expect(request.resumeSessionID == nil)
        #expect(request.folder == project.folder)

        workspace.rename(ref, to: "Draft")
        #expect(titles(workspace, project) == ["Draft"])
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        workspace.rename(ref, to: "")
        await workspace.refresh()
        #expect(titles(workspace, project) == ["Saved"])
        let controller = await workspace.controller(for: ref)
        #expect(controller.request.newSessionID == ref.sessionID)
        workspace.terminateAllNow()
    }

    @Test func sessionsAreNewestFirst() async {
        let (old, new) = (newID(), newID())
        engine.list(old, title: "Old", updatedAt: Date(timeIntervalSince1970: 100), in: folderA)
        engine.list(new, title: "New", updatedAt: Date(timeIntervalSince1970: 200), in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        #expect(titles(workspace, project) == ["New", "Old"])
        _ = workspace.newSession(in: project.id, engine: .claude)
        #expect(titles(workspace, project) == ["New session", "New", "Old"])
        workspace.terminateAllNow()
    }

    @Test func historyControllerDoesNotStart() async throws {
        let id = newID()
        let messageID = UUID()
        engine.list(id, title: "Earlier", in: folderA)
        engine.setHistory([
            .userMessage(id: messageID, text: "earlier"),
            .event(.turnStarted(.user)),
            .event(.assistantText(messageID: "m1", text: "reply")),
            .event(.turnFinished(usage)),
        ], of: id)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = try #require(workspace.sessions[project.id]?.first?.ref)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        #expect(controller.model.items == [.user(id: messageID, text: "earlier"), .assistant(id: "m1", text: "reply")])
        #expect(controller.model.sessionID == id)
        #expect(controller.canSend)
        #expect(engine.requests.isEmpty)
        #expect(await workspace.controller(for: ref) === controller)

        await controller.send("hi")
        #expect(engine.requests == [SessionRequest(folder: project.folder, resumeSessionID: id)])
        let session = try #require(engine.opened.first)
        #expect(session.sent == ["hi"])
        session.emit(.sessionStarted(id: id, model: nil))
        await waitUntil { controller.model.isLive }
        #expect(controller.model.items.first == .user(id: messageID, text: "earlier"))
        #expect(controller.model.items.count == 3)
        workspace.terminateAllNow()
    }

    @Test func deselectingDropsOnlyAnUnstartedController() async throws {
        let (first, second) = (newID(), newID())
        engine.list(first, title: "First", in: folderA)
        engine.list(second, title: "Second", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let refFirst = SessionRef(engine: .claude, sessionID: first, projectID: project.id)
        let refSecond = SessionRef(engine: .claude, sessionID: second, projectID: project.id)

        workspace.selection = refFirst
        let idle = await workspace.controller(for: refFirst)
        workspace.selection = refSecond
        #expect(!idle.canSend)
        let reloaded = await workspace.controller(for: refFirst)
        #expect(reloaded !== idle)

        workspace.selection = refFirst
        await reloaded.send("go")
        workspace.selection = refSecond
        #expect(await workspace.controller(for: refFirst) === reloaded)
        workspace.terminateAllNow()
        let session = try #require(engine.opened.first)
        #expect(session.terminateNowCalls == 1)
    }

    @Test func runningDotFollowsWork() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        #expect(!workspace.isRunning(ref))

        session.emit(.sessionStarted(id: ref.sessionID, model: nil))
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        #expect(workspace.isRunning(ref))

        let task = TaskSnapshot(id: "t1", kind: .command, description: "build", toolCallID: nil, startedAt: nil)
        session.emit(.taskStarted(task))
        session.emit(.turnFinished(usage))
        await waitUntil { !controller.model.isTurnRunning }
        #expect(workspace.isRunning(ref))

        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        await waitUntil { controller.model.tasks.first?.status == .completed }
        #expect(!workspace.isRunning(ref))
        #expect(!workspace.isRunning(SessionRef(engine: .claude, sessionID: newID(), projectID: project.id)))
        workspace.terminateAllNow()
    }

    @Test func deleteRefusesLiveSession() async throws {
        let id = newID()
        engine.list(id, title: "Shared", in: folderA)
        engine.list(id, title: "Shared", in: folderB)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let b = workspace.addProject(folderB)
        await workspace.refresh()
        let refA = SessionRef(engine: .claude, sessionID: id, projectID: a.id)
        let refB = SessionRef(engine: .claude, sessionID: id, projectID: b.id)
        workspace.selection = refA
        let controller = await workspace.controller(for: refA)
        await controller.send("hi")
        let session = try #require(engine.opened.first)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        #expect(!workspace.canDelete(refA))
        #expect(!workspace.canDelete(refB))
        await #expect(throws: SessionIsRunning.self) { try await workspace.delete(refA) }
        await #expect(throws: SessionIsRunning.self) { try await workspace.delete(refB) }
        #expect(engine.deletions.isEmpty)
        #expect(session.closeCalls == 0)
        #expect(controller.canSend)
        #expect(workspace.selection == refA)
        workspace.terminateAllNow()
    }

    @Test func deleteRefusesWhileAnApprovalWaits() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.approvalRequested(ApprovalRequest(
            id: "a1", toolCallID: nil, kind: .tool(name: "Tool", summary: "rm", detail: nil, canAllowForSession: false))))
        await waitUntil { !controller.model.pendingApprovals.isEmpty }
        #expect(!workspace.isRunning(ref))
        #expect(!workspace.canDelete(ref))
        await #expect(throws: SessionIsRunning.self) { try await workspace.delete(ref) }
        #expect(session.closeCalls == 0)
        #expect(controller.canSend)
        workspace.terminateAllNow()
    }

    @Test func deleteClosesAnIdleStartedSessionFirst() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(usage))
        await waitUntil { controller.model.turns.count == 1 && !controller.model.isTurnRunning }
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        await workspace.refresh()
        workspace.selection = ref
        #expect(workspace.canDelete(ref))

        try await workspace.delete(ref)
        #expect(session.closeCalls == 1)
        #expect(engine.unclosedAtDelete == [0])
        #expect(engine.deletions == [Deletion(sessionID: ref.sessionID, folder: project.folder)])
        #expect(!controller.canSend)
        #expect(workspace.sessions[project.id] == [])
        #expect(workspace.selection == nil)
    }

    @Test func quitReachesASessionStillClosingForADelete() async throws {
        engine.holdCloses()
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        _ = await workspace.controller(for: ref)
        let deleting = Task { try await workspace.delete(ref) }
        await waitUntil { session.isHoldingClose }

        workspace.terminateAllNow()
        #expect(session.terminateNowCalls == 1)
        try await deleting.value
        #expect(workspace.sessions[project.id] == [])
    }

    @Test func removingAProjectClosesItsIdleStartedSession() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        workspace.selection = ref
        #expect(workspace.canRemoveProject(project.id))

        try await workspace.removeProject(project.id)
        #expect(session.closeCalls == 1)
        #expect(!controller.canSend)
        #expect(workspace.projects.isEmpty)
        #expect(workspace.selection == nil)
        workspace.terminateAllNow()
        #expect(session.terminateNowCalls == 0)
    }

    @Test func removingAProjectRefusesWhileASessionRuns() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        #expect(!workspace.canRemoveProject(project.id))

        await #expect(throws: SessionIsRunning.self) { try await workspace.removeProject(project.id) }
        #expect(workspace.projects == [project])
        #expect(session.closeCalls == 0)
        #expect(controller.canSend)
        workspace.terminateAllNow()
    }

    @Test func aSentMessageCountsUntilTheAgentTakesItUp() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.send("hi")
        await waitUntil { session.sent == ["hi"] }
        #expect(!workspace.canDelete(ref))
        #expect(!workspace.canRemoveProject(project.id))
        await #expect(throws: SessionIsRunning.self) { try await workspace.delete(ref) }
        await #expect(throws: SessionIsRunning.self) { try await workspace.removeProject(project.id) }
        #expect(session.closeCalls == 0)

        guard case .user(let messageID, _) = try #require(controller.model.items.last) else {
            Issue.record("no user message")
            return
        }
        session.emit(.userMessage(id: messageID, delivery: .started))
        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(usage))
        await waitUntil { controller.model.turns.count == 1 && !controller.model.isTurnRunning }
        #expect(workspace.canDelete(ref))
        #expect(workspace.canRemoveProject(project.id))
        workspace.terminateAllNow()
    }

    @Test func aMessageThatOpenedTheSessionCountsAfterTheOpen() async throws {
        let id = newID()
        engine.list(id, title: "Saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .claude, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.send("hi")
        let session = try #require(engine.opened.first)
        await waitUntil { session.sent == ["hi"] }
        #expect(!workspace.canDelete(ref))

        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(usage))
        await waitUntil { controller.model.turns.count == 1 && !controller.model.isTurnRunning }
        #expect(workspace.canDelete(ref))
        workspace.terminateAllNow()
    }

    @Test func aSessionEndingClearsItsUnansweredMessages() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.send("hi")
        #expect(!workspace.canDelete(ref))
        session.emit(.ended(exitCode: 1))
        await waitUntil { controller.model.hasEnded }
        #expect(workspace.canDelete(ref))
    }

    @Test func aDeleteInProgressIsReported() async throws {
        let id = newID()
        engine.list(id, title: "Doomed", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .claude, sessionID: id, projectID: project.id)
        #expect(!workspace.isDeleting(ref))
        engine.holdDeletes()
        let deleting = Task { try await workspace.delete(ref) }
        await waitUntil { engine.isHoldingDelete }
        #expect(workspace.isDeleting(ref))
        #expect(!workspace.canDelete(ref))
        engine.releaseDelete()
        try await deleting.value
        #expect(!workspace.isDeleting(ref))
    }

    @Test func newSessionPassesThePermissionMode() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        _ = workspace.newSession(in: project.id, engine: .claude, permissionMode: "auto")
        await waitUntil { !engine.requests.isEmpty }
        #expect(engine.requests.first?.permissionMode == "auto")
        workspace.terminateAllNow()
    }

    @Test func deleteRemovesEverything() async throws {
        let (id, other) = (newID(), newID())
        engine.list(id, title: "Doomed", in: folderA)
        engine.list(other, title: "Kept", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .claude, sessionID: id, projectID: project.id)
        workspace.rename(ref, to: "Renamed")
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)

        try await workspace.delete(ref)
        #expect(engine.deletions == [Deletion(sessionID: id, folder: project.folder)])
        #expect(workspace.selection == nil)
        #expect(titles(workspace, project) == ["Kept"])
        #expect(!controller.canSend)
        #expect(engine.requests.isEmpty)

        engine.list(id, title: "Doomed", in: folderA)
        let reloaded = makeWorkspace()
        await reloaded.refresh()
        #expect(Set(titles(reloaded, project)) == ["Doomed", "Kept"])
        #expect(reloaded.selection == nil)
    }

    @Test func deleteAllowsASessionWhoseProcessEnded() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.ended(exitCode: 1))
        await waitUntil { controller.model.hasEnded }
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        try await workspace.delete(ref)
        #expect(engine.deletions == [Deletion(sessionID: ref.sessionID, folder: project.folder)])
        #expect(workspace.sessions[project.id] == [])
    }

    @Test func aSessionBeingDeletedCannotBeStarted() async throws {
        let id = newID()
        engine.list(id, title: "Doomed", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .claude, sessionID: id, projectID: project.id)
        workspace.selection = ref
        engine.holdDeletes()
        let deleting = Task { try await workspace.delete(ref) }
        await waitUntil { engine.isHoldingDelete }

        let controller = await workspace.controller(for: ref)
        await controller.send("hi")
        #expect(engine.requests.isEmpty)
        #expect(!controller.canSend)

        engine.releaseDelete()
        try await deleting.value
        #expect(engine.deletions == [Deletion(sessionID: id, folder: project.folder)])
        #expect(engine.requests.isEmpty)
        #expect(titles(workspace, project).isEmpty)
    }

    @Test func anOlderRefreshNeverOverwritesANewerOne() async {
        let (old, fresh) = (newID(), newID())
        engine.list(old, title: "Old", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        engine.holdNextListing()
        let stale = Task { await workspace.refresh() }
        await waitUntil { engine.isHoldingListing }

        engine.unlist(old)
        engine.list(fresh, title: "Fresh", in: folderA)
        await workspace.refresh()
        #expect(titles(workspace, project) == ["Fresh"])
        engine.releaseListing()
        await stale.value
        #expect(titles(workspace, project) == ["Fresh"])
    }

    @Test func deletingAnUnsavedSessionOnlyForgetsIt() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        workspace.rename(ref, to: "Draft")
        workspace.selection = ref
        session.emit(.ended(exitCode: 0))
        await waitUntil { controller.model.hasEnded }
        try await workspace.delete(ref)
        #expect(engine.deletions.isEmpty)
        #expect(workspace.sessions[project.id] == [])
        #expect(workspace.selection == nil)
    }

    @Test func savedHistoryIsKnownPerSession() async throws {
        let listed = newID()
        engine.list(listed, title: "Saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        #expect(workspace.hasSavedHistory(SessionRef(engine: .claude, sessionID: listed, projectID: project.id)))

        let fresh = workspace.newSession(in: project.id, engine: .claude)
        #expect(!workspace.hasSavedHistory(fresh))
        let controller = await workspace.controller(for: fresh)
        await controller.send("hi")
        #expect(workspace.hasSavedHistory(fresh))
        workspace.terminateAllNow()
    }

    @Test func rowIDsAreUniqueAcrossProjectsAndPlaceholders() async throws {
        let shared = newID()
        engine.list(shared, title: "Shared", in: folderA)
        engine.list(shared, title: "Shared", in: folderB)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let b = workspace.addProject(folderB)
        await workspace.refresh()
        let fresh = workspace.newSession(in: a.id, engine: .claude)
        var rows = workspace.projects.flatMap { workspace.sessions[$0.id] ?? [] }
        #expect(rows.count == 3)
        #expect(Set(rows.map(\.id)).count == rows.count)

        engine.list(fresh.sessionID, title: "Now saved", in: folderA)
        await workspace.refresh()
        rows = workspace.projects.flatMap { workspace.sessions[$0.id] ?? [] }
        #expect(rows.filter { $0.ref == fresh }.map(\.title) == ["Now saved"])
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(workspace.sessions[b.id]?.map(\.ref.sessionID) == [shared])
        workspace.terminateAllNow()
    }

    @Test func undoneRepliesSurviveAReloadUntilDeleted() async throws {
        let undoEngine = WorkspaceEngine(canUndoFiles: true)
        let (id, first, second, untouched) = (newID(), UUID(), UUID(), UUID())
        undoEngine.list(id, title: "Edits", in: folderA)
        undoEngine.setHistory(Self.editTurn(first, "/p/a") + Self.editTurn(second, "/p/b")
                                  + Self.editTurn(untouched, nil), of: id)
        let reload = { Workspace(engines: [undoEngine], storage: self.storage) }
        let workspace = reload()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .claude, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(await controller.undo(plan) == .restored)
        #expect(controller.model.turns.map(\.isUndone) == [true, true, false])
        workspace.terminateAllNow()

        let reloaded = reload()
        await reloaded.refresh()
        let fromHistory = await reloaded.controller(for: ref)
        #expect(fromHistory.model.turns.map(\.isUndone) == [true, true, false])
        #expect(fromHistory.undoAvailability(turnID: "turn-1") == .undone)

        try await reloaded.delete(ref)
        undoEngine.list(id, title: "Edits", in: folderA)
        let afterDelete = reload()
        await afterDelete.refresh()
        #expect(await afterDelete.controller(for: ref).model.turns.map(\.isUndone) == [false, false, false])
    }

    private static func editTurn(_ messageID: UUID, _ path: String?) -> [HistoryEntry] {
        var events: [EngineEvent] = [.turnStarted(.user), .userMessage(id: messageID, delivery: .started)]
        if let path {
            let call = ToolCall(id: "edit-\(messageID)", name: "Edit", kind: .edit, summary: path, filePath: path)
            let change = FileChange(path: path, isNewFile: false, hunks: [])
            events += [.toolCall(call), .toolResult(ToolResult(toolCallID: call.id, isError: false, fileChange: change))]
        }
        return [.userMessage(id: messageID, text: "edit")] + events.map(HistoryEntry.event)
    }

    @Test func failedDeleteKeepsTheSession() async throws {
        let id = newID()
        engine.list(id, title: "Kept", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .claude, sessionID: id, projectID: project.id)
        workspace.rename(ref, to: "Renamed")
        workspace.selection = ref
        _ = await workspace.controller(for: ref)
        engine.failDeletes(DeleteFailure(message: "Trash refused"))
        await #expect(throws: DeleteFailure(message: "Trash refused")) { try await workspace.delete(ref) }
        #expect(titles(workspace, project) == ["Renamed"])
        #expect(workspace.selection == ref)
        let reloaded = await workspace.controller(for: ref)
        #expect(reloaded.canSend)
    }

    @Test func anEndedSessionIsReopenedFromHistory() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .claude)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let ended = await workspace.controller(for: ref)
        session.emit(.ended(exitCode: 1))
        await waitUntil { ended.model.hasEnded }
        #expect(await workspace.controller(for: ref) === ended)

        let messageID = UUID()
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        engine.setHistory([.userMessage(id: messageID, text: "saved")], of: ref.sessionID)
        await workspace.refresh()
        let resumed = await workspace.controller(for: ref)
        #expect(resumed !== ended)
        #expect(resumed.canSend)
        #expect(resumed.model.items == [.user(id: messageID, text: "saved")])
        #expect(resumed.request.resumeSessionID == ref.sessionID)
        #expect(engine.requests.count == 1)
        #expect(titles(workspace, project) == ["Saved"])
    }

    @Test func aSharedSessionRunsInTheSelectedProjectsFolder() async throws {
        let (shared, earlier) = (newID(), UUID())
        engine.list(shared, title: "Shared", in: folderA)
        engine.list(shared, title: "Shared", in: folderB)
        engine.setHistory([.userMessage(id: earlier, text: "earlier")], of: shared)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let b = workspace.addProject(folderB)
        await workspace.refresh()
        let refA = SessionRef(engine: .claude, sessionID: shared, projectID: a.id)
        let refB = SessionRef(engine: .claude, sessionID: shared, projectID: b.id)
        workspace.selection = refA
        #expect(await workspace.controller(for: refA).request.folder == a.folder)
        workspace.selection = refB
        let underB = await workspace.controller(for: refB)
        #expect(underB.request.folder == b.folder)

        await underB.send("hi")
        #expect(engine.requests.map(\.folder) == [b.folder])
        workspace.selection = refA
        let underA = await workspace.controller(for: refA)
        #expect(underA.request.folder == a.folder)
        #expect(!underA.canSend)
        #expect(underA.model.lastError == "This session is open in b. Continue it there.")
        #expect(underA.model.items.first == .user(id: earlier, text: "earlier"))
        await underA.send("elsewhere")
        #expect(engine.requests.count == 1)
        #expect(await workspace.controller(for: refB) === underB)
        workspace.terminateAllNow()
    }

    @Test func unsentMessagesSurviveSwitchingSessions() async throws {
        let (first, second) = (newID(), newID())
        engine.list(first, title: "First", in: folderA)
        engine.list(second, title: "Second", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let refFirst = SessionRef(engine: .claude, sessionID: first, projectID: project.id)
        let refSecond = SessionRef(engine: .claude, sessionID: second, projectID: project.id)
        workspace.selection = refFirst
        let controller = await workspace.controller(for: refFirst)
        engine.failOpens(true)
        await controller.send("hi")
        #expect(controller.model.lastError == "The agent could not start.")

        workspace.selection = refSecond
        workspace.selection = refFirst
        let again = await workspace.controller(for: refFirst)
        #expect(again === controller)
        #expect(again.canSend)
        #expect(again.model.lastError == "The agent could not start.")
        engine.failOpens(false)
        await again.send("retry")
        let session = try #require(engine.opened.first)
        await waitUntil { session.sent.count == 2 }
        #expect(session.sent == ["hi", "retry"])
        workspace.terminateAllNow()
    }

    @Test func aRestoredSelectionWithoutASessionIsCleared() async throws {
        let kept = newID()
        engine.list(kept, title: "Kept", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let unsaved = workspace.newSession(in: project.id, engine: .claude)
        workspace.selection = unsaved
        workspace.terminateAllNow()

        let relaunched = makeWorkspace()
        #expect(relaunched.selection == unsaved)
        _ = await relaunched.controller(for: unsaved)
        await relaunched.refresh()
        #expect(relaunched.selection == nil)

        let listed = SessionRef(engine: .claude, sessionID: kept, projectID: project.id)
        relaunched.selection = listed
        let again = makeWorkspace()
        await again.refresh()
        #expect(again.selection == listed)
        let fresh = again.newSession(in: project.id, engine: .claude)
        again.selection = fresh
        await again.refresh()
        #expect(again.selection == fresh)
        again.terminateAllNow()
    }

    @Test func aSessionFinishingInTheBackgroundRefreshesTheList() async throws {
        let other = newID()
        engine.list(other, title: "Other", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = workspace.newSession(in: project.id, engine: .claude)
        workspace.selection = ref
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.sessionStarted(id: ref.sessionID, model: nil))
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }

        workspace.selection = SessionRef(engine: .claude, sessionID: other, projectID: project.id)
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        session.emit(.turnFinished(usage))
        await waitUntil { titles(workspace, project).contains("Saved") }
        #expect(titles(workspace, project).sorted() == ["Other", "Saved"])
        workspace.terminateAllNow()
    }

    @Test func searchNeedsEveryTerm() async {
        engine.list(newID(), title: "Fix sidebar bug", in: folderA)
        engine.list(newID(), title: "Sidebar search", in: folderA)
        engine.list(newID(), title: "Other", in: folderB)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        _ = workspace.addProject(folderB)
        await workspace.refresh()
        let found = workspace.filtered("side bug")
        #expect(found.keys.sorted() == [a.id])
        #expect(found[a.id]?.map(\.title) == ["Fix sidebar bug"])
        #expect(workspace.filtered("SIDEBAR")[a.id]?.count == 2)
        #expect(workspace.filtered("") == workspace.sessions)
        #expect(workspace.filtered("  ") == workspace.sessions)
        #expect(workspace.filtered("nothing").isEmpty)
    }

    @Test func unreadableStoreStartsEmpty() throws {
        let file = storage.appending(path: "workspace.json")
        let setAside = storage.appending(path: "workspace.json.unreadable")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        try Data("older".utf8).write(to: setAside)

        let workspace = makeWorkspace()
        #expect(workspace.projects.isEmpty)
        #expect(workspace.selection == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: setAside) == Data("not json".utf8))

        let project = workspace.addProject(folderA)
        #expect(makeWorkspace().projects == [project])
        #expect(try Data(contentsOf: setAside) == Data("not json".utf8))
    }

    @Test func missingStoreIsNotSetAside() {
        let workspace = makeWorkspace()
        #expect(workspace.projects.isEmpty)
        let setAside = storage.appending(path: "workspace.json.unreadable")
        #expect(!FileManager.default.fileExists(atPath: setAside.path))
    }
}
